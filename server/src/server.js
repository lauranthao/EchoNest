import http from "node:http";
import { randomUUID } from "node:crypto";
import { pathToFileURL } from "node:url";

const MAX_BODY_BYTES = 16 * 1024;
const ALLOWED_EVENTS = new Set(["resolve_started", "resolve_failed", "first_audio", "playback_failed"]);
const ALLOWED_TELEMETRY_FIELDS = new Set(["type", "durationMs"]);

// Known paths and the methods each one actually supports. Anything else on a
// known path is a 405 with this Allow list; unknown paths are always 404.
const ROUTES = new Map([
  ["/healthz", ["GET", "HEAD"]],
  ["/v1/config", ["GET", "HEAD"]],
  ["/v1/telemetry/playback", ["POST"]]
]);

// Source adapters the app really ships, all direct-client: the device talks
// straight to the user's own server/cloud, this API never proxies media.
const SOURCE_ADAPTERS = [
  { id: "subsonic", mode: "direct-client", requiresUserServer: true },
  { id: "jellyfin", mode: "direct-client", requiresUserServer: true },
  { id: "webdav", mode: "direct-client", requiresUserServer: true },
  { id: "cloud", mode: "direct-client", requiresUserServer: true },
  { id: "local", mode: "on-device", requiresUserServer: false }
];

function sendJSON(req, res, status, payload, extraHeaders = {}) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": Buffer.byteLength(body),
    "cache-control": "no-store",
    "x-content-type-options": "nosniff",
    "referrer-policy": "no-referrer",
    ...extraHeaders
  });
  // HEAD reuses the GET handler: same headers (incl. content-length), no body.
  res.end(req.method === "HEAD" ? undefined : body);
}

async function readJSON(req) {
  let size = 0;
  const chunks = [];
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_BODY_BYTES) {
      const error = new Error("Request body too large");
      error.statusCode = 413;
      throw error;
    }
    chunks.push(chunk);
  }
  if (size === 0) return {};
  try { return JSON.parse(Buffer.concat(chunks).toString("utf8")); }
  catch {
    const error = new Error("Malformed JSON");
    error.statusCode = 400;
    throw error;
  }
}

// Fixed-window per-IP limiter. Keyed on the socket address only: forwarded
// headers are client-spoofable, so a deployment behind a proxy shares one
// bucket unless the proxy itself rate-limits per client.
export function createRateLimiter({ max = 120, windowMs = 60_000, maxTrackedIPs = 10_000 } = {}) {
  const buckets = new Map();
  return function check(ip, now = Date.now()) {
    // Prune expired buckets first; if all buckets are still active, evict the
    // ones closest to expiring so a flood of distinct IPs cannot grow the map
    // without bound.
    if (buckets.size >= maxTrackedIPs) {
      for (const [key, bucket] of buckets) {
        if (bucket.resetAt <= now) buckets.delete(key);
      }
      while (buckets.size >= maxTrackedIPs) {
        let oldestKey = null;
        let oldestResetAt = Infinity;
        for (const [key, bucket] of buckets) {
          if (bucket.resetAt < oldestResetAt) {
            oldestKey = key;
            oldestResetAt = bucket.resetAt;
          }
        }
        if (oldestKey === null) break;
        buckets.delete(oldestKey);
      }
    }
    let bucket = buckets.get(ip);
    if (!bucket || bucket.resetAt <= now) {
      bucket = { count: 0, resetAt: now + windowMs };
      buckets.set(ip, bucket);
    }
    bucket.count += 1;
    return {
      allowed: bucket.count <= max,
      retryAfterSeconds: Math.max(1, Math.ceil((bucket.resetAt - now) / 1000))
    };
  };
}

export function parsePort(value) {
  if (value === undefined || value === "") return 8787;
  // Accept only plain decimal digits: Number("0x10") is 16 and Number("1e3")
  // is 1000, which would silently start the server on an unintended port.
  const text = typeof value === "string" ? value.trim() : String(value);
  if (!/^\d+$/.test(text)) {
    throw new Error(`Invalid PORT "${value}": expected an integer between 1 and 65535.`);
  }
  const port = Number(text);
  if (!Number.isSafeInteger(port) || port < 1 || port > 65535) {
    throw new Error(`Invalid PORT "${value}": expected an integer between 1 and 65535.`);
  }
  return port;
}

export function createServer({
  configRevision = "dev",
  logger = (line) => process.stdout.write(`${line}\n`),
  rateLimit = {}
} = {}) {
  const checkRateLimit = createRateLimiter(rateLimit);
  return http.createServer(async (req, res) => {
    const requestId = randomUUID();
    const startedAt = performance.now();
    let pathname = "/";
    let eventType;
    let eventDurationMs;
    res.on("finish", () => {
      const entry = {
        ts: new Date().toISOString(),
        level: res.statusCode >= 500 ? "error" : "info",
        requestId,
        method: req.method,
        path: pathname,
        status: res.statusCode,
        durationMs: Math.round(performance.now() - startedAt)
      };
      if (eventType !== undefined) entry.type = eventType;
      if (eventDurationMs !== undefined) entry.eventDurationMs = eventDurationMs;
      logger(JSON.stringify(entry));
    });
    try {
      const url = new URL(req.url ?? "/", "http://localhost");
      pathname = url.pathname;
      const allowedMethods = ROUTES.get(pathname);
      if (!allowedMethods) {
        return sendJSON(req, res, 404, { error: "not_found", requestId });
      }
      if (!allowedMethods.includes(req.method)) {
        return sendJSON(req, res, 405, { error: "method_not_allowed", requestId },
          { allow: allowedMethods.join(", ") });
      }
      // Liveness stays unlimited so container health checks never trip this.
      if (pathname !== "/healthz") {
        const { allowed, retryAfterSeconds } =
          checkRateLimit(req.socket.remoteAddress ?? "unknown");
        if (!allowed) {
          return sendJSON(req, res, 429, { error: "rate_limited", requestId },
            { "retry-after": String(retryAfterSeconds) });
        }
      }
      if (pathname === "/healthz") {
        return sendJSON(req, res, 200, { status: "ok", requestId });
      }
      if (pathname === "/v1/config") {
        return sendJSON(req, res, 200, {
          apiVersion: "1",
          revision: configRevision,
          sourceAdapters: SOURCE_ADAPTERS,
          features: {
            cloudLibrarySync: false,
            subscriptions: false,
            accountManagement: false,
            telemetryPersistence: false
          }
        });
      }
      // POST /v1/telemetry/playback
      const mediaType = req.headers["content-type"]?.split(";", 1)[0].trim().toLowerCase();
      if (mediaType !== "application/json") {
        return sendJSON(req, res, 415, { error: "content_type_must_be_json", requestId });
      }
      const event = await readJSON(req);
      if (event === null || typeof event !== "object" || Array.isArray(event)) {
        return sendJSON(req, res, 400, { error: "invalid_payload_shape", requestId });
      }
      const unknownFields = Object.keys(event)
        .filter((field) => !ALLOWED_TELEMETRY_FIELDS.has(field));
      if (unknownFields.length > 0) {
        return sendJSON(req, res, 422, {
          error: "unknown_field",
          unknownFields: unknownFields.slice(0, 10).map((field) => field.slice(0, 64)),
          requestId
        });
      }
      if (typeof event.type !== "string" || !ALLOWED_EVENTS.has(event.type)) {
        return sendJSON(req, res, 422, { error: "unsupported_event_type", requestId });
      }
      if (event.durationMs !== undefined &&
          (!Number.isInteger(event.durationMs) || event.durationMs < 0 || event.durationMs > 600000)) {
        return sendJSON(req, res, 422, { error: "invalid_duration", requestId });
      }
      eventType = event.type;
      eventDurationMs = event.durationMs;
      return sendJSON(req, res, 202, { accepted: true, requestId });
    } catch (error) {
      return sendJSON(req, res, error.statusCode ?? 500, {
        error: error.statusCode === 413 ? "payload_too_large" :
          error.statusCode === 400 ? "malformed_json" : "internal_error",
        requestId
      });
    }
  });
}

// Stop accepting connections, let in-flight requests finish, then force-close
// whatever is left after the grace period so SIGTERM never hangs a deploy.
export function shutdownServer(server, { graceMs = 10_000 } = {}) {
  return new Promise((resolve) => {
    const force = setTimeout(() => server.closeAllConnections?.(), graceMs);
    force.unref?.();
    server.close(() => {
      clearTimeout(force);
      resolve();
    });
    server.closeIdleConnections?.();
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  let port;
  try {
    port = parsePort(process.env.PORT);
  } catch (error) {
    process.stderr.write(`${error.message}\n`);
    process.exit(1);
  }
  const host = process.env.HOST ?? "127.0.0.1";
  const server = createServer({ configRevision: process.env.CONFIG_REVISION ?? "local" });
  server.on("error", (error) => {
    process.stderr.write(`EchoNest API failed to listen on ${host}:${port}: ${error.message}\n`);
    process.exit(1);
  });
  server.listen(port, host, () =>
    process.stdout.write(`EchoNest API listening on ${host}:${port}\n`));
  let shuttingDown = false;
  for (const signal of ["SIGTERM", "SIGINT"]) {
    process.on(signal, async () => {
      if (shuttingDown) return;
      shuttingDown = true;
      process.stdout.write(`Received ${signal}, shutting down gracefully\n`);
      await shutdownServer(server);
      process.exit(0);
    });
  }
}
