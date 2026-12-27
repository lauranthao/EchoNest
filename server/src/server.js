import http from "node:http";
import { randomUUID } from "node:crypto";

const MAX_BODY_BYTES = 16 * 1024;
const ALLOWED_EVENTS = new Set(["resolve_started", "resolve_failed", "first_audio", "playback_failed"]);

function sendJSON(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": Buffer.byteLength(body),
    "cache-control": "no-store",
    "x-content-type-options": "nosniff",
    "referrer-policy": "no-referrer"
  });
  res.end(body);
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

export function createServer({ configRevision = "dev" } = {}) {
  return http.createServer(async (req, res) => {
    const requestId = randomUUID();
    try {
      const url = new URL(req.url ?? "/", "http://localhost");
      if (req.method === "GET" && url.pathname === "/healthz") {
        return sendJSON(res, 200, { status: "ok", requestId });
      }
      if (req.method === "GET" && url.pathname === "/v1/config") {
        return sendJSON(res, 200, {
          apiVersion: "1",
          revision: configRevision,
          playback: { automaticRetry: true, maxResolveAttempts: 2 },
          sourceAdapters: [{ id: "subsonic", mode: "direct-client", requiresUserServer: true }],
          features: { cloudLibrarySync: false, subscriptions: false }
        });
      }
      if (req.method === "POST" && url.pathname === "/v1/telemetry/playback") {
        const mediaType = req.headers["content-type"]?.split(";", 1)[0].trim().toLowerCase();
        if (mediaType !== "application/json") {
          return sendJSON(res, 415, { error: "content_type_must_be_json", requestId });
        }
        const event = await readJSON(req);
        if (event === null || typeof event !== "object" || Array.isArray(event)) {
          return sendJSON(res, 400, { error: "invalid_payload_shape", requestId });
        }
        if (typeof event.type !== "string" || !ALLOWED_EVENTS.has(event.type)) {
          return sendJSON(res, 422, { error: "unsupported_event_type", requestId });
        }
        if (event.durationMs !== undefined &&
            (!Number.isInteger(event.durationMs) || event.durationMs < 0 || event.durationMs > 600000)) {
          return sendJSON(res, 422, { error: "invalid_duration", requestId });
        }
        return sendJSON(res, 202, { accepted: true, requestId });
      }
      if (req.method !== "GET" && req.method !== "POST") {
        res.setHeader("allow", "GET, POST");
        return sendJSON(res, 405, { error: "method_not_allowed", requestId });
      }
      return sendJSON(res, 404, { error: "not_found", requestId });
    } catch (error) {
      return sendJSON(res, error.statusCode ?? 500, {
        error: error.statusCode === 413 ? "payload_too_large" :
          error.statusCode === 400 ? "malformed_json" : "internal_error",
        requestId
      });
    }
  });
}

if (process.argv[1] && import.meta.url === new URL(process.argv[1], "file:").href) {
  const port = Number(process.env.PORT ?? 8787);
  const host = process.env.HOST ?? "127.0.0.1";
  createServer({ configRevision: process.env.CONFIG_REVISION ?? "local" })
    .listen(port, host, () => process.stdout.write(`Soda Commercial API listening on ${host}:${port}\n`));
}
