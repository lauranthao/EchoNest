import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { createRateLimiter, createServer, parsePort, shutdownServer } from "../src/server.js";

async function withServer(run, options = {}) {
  const server = createServer({ configRevision: "test-revision", logger: () => {}, ...options });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  try {
    await run(`http://127.0.0.1:${server.address().port}`);
  } finally {
    await new Promise((resolve, reject) => server.close(error => error ? reject(error) : resolve()));
  }
}

const json = (value) => ({ method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(value) });

test("health endpoint returns request id", async () => withServer(async base => {
  const response = await fetch(`${base}/healthz`);
  const body = await response.json();
  assert.equal(response.status, 200);
  assert.equal(body.status, "ok");
  assert.ok(body.requestId);
}));

test("config declares the real adapters and honest features", async () => withServer(async base => {
  const body = await (await fetch(`${base}/v1/config`)).json();
  assert.equal(body.apiVersion, "1");
  assert.equal(body.revision, "test-revision");
  assert.deepEqual(body.sourceAdapters.map(a => a.id),
    ["subsonic", "jellyfin", "webdav", "cloud", "local"]);
  for (const adapter of body.sourceAdapters.slice(0, 4)) {
    assert.equal(adapter.mode, "direct-client", adapter.id);
    assert.equal(adapter.requiresUserServer, true, adapter.id);
  }
  assert.deepEqual(body.features, {
    cloudLibrarySync: false, subscriptions: false,
    accountManagement: false, telemetryPersistence: false
  });
  assert.equal("playback" in body, false);
}));

test("telemetry accepts a clean allowlisted event", async () => withServer(async base => {
  const response = await fetch(`${base}/v1/telemetry/playback`, json({
    type: "first_audio", durationMs: 1200
  }));
  const body = await response.json();
  assert.equal(response.status, 202);
  assert.equal(body.accepted, true);
}));

test("telemetry rejects unknown fields without echoing their values", async () => withServer(async base => {
  const response = await fetch(`${base}/v1/telemetry/playback`, json({
    type: "first_audio", durationMs: 1200, streamURL: "must-not-be-echoed", token: "secret"
  }));
  const body = await response.json();
  assert.equal(response.status, 422);
  assert.equal(body.error, "unknown_field");
  assert.deepEqual(body.unknownFields, ["streamURL", "token"]);
  assert.equal(JSON.stringify(body).includes("secret"), false);
  assert.equal(JSON.stringify(body).includes("must-not-be-echoed"), false);
}));

test("telemetry rejects non-object JSON payloads without a server error", async () => withServer(async base => {
  for (const body of ["null", "[]", '"text"', "42"]) {
    const response = await fetch(`${base}/v1/telemetry/playback`, {
      method: "POST", headers: { "content-type": "application/json" }, body
    });
    const payload = await response.json();
    assert.equal(response.status, 400, body);
    assert.equal(payload.error, "invalid_payload_shape", body);
  }
}));

test("telemetry rejects unknown events and malformed durations", async () => withServer(async base => {
  const unknown = await fetch(`${base}/v1/telemetry/playback`, json({ type: "account_dump" }));
  const invalid = await fetch(`${base}/v1/telemetry/playback`, json({ type: "first_audio", durationMs: -1 }));
  assert.equal(unknown.status, 422);
  assert.equal(invalid.status, 422);
}));

test("telemetry requires JSON content type", async () => withServer(async base => {
  const response = await fetch(`${base}/v1/telemetry/playback`, {
    method: "POST", headers: { "content-type": "text/plain" }, body: "{}"
  });
  assert.equal(response.status, 415);
}));

test("telemetry rejects JSON-like but invalid media types", async () => withServer(async base => {
  const response = await fetch(`${base}/v1/telemetry/playback`, {
    method: "POST", headers: { "content-type": "application/jsonp" }, body: "{}"
  });
  assert.equal(response.status, 415);
}));

test("malformed JSON is rejected", async () => withServer(async base => {
  const response = await fetch(`${base}/v1/telemetry/playback`, {
    method: "POST", headers: { "content-type": "application/json" }, body: "{"
  });
  assert.equal(response.status, 400);
}));

test("oversized JSON is rejected", async () => withServer(async base => {
  const response = await fetch(`${base}/v1/telemetry/playback`, json({
    type: "first_audio", padding: "x".repeat(17000)
  }));
  assert.equal(response.status, 413);
}));

test("unknown routes and unsupported methods return explicit errors", async () => withServer(async base => {
  assert.equal((await fetch(`${base}/unknown`)).status, 404);
  assert.equal((await fetch(`${base}/healthz`, { method: "PUT" })).status, 405);
}));

test("telemetry accepts JSON with charset parameters and duration upper boundary", async () => withServer(async base => {
  const response = await fetch(`${base}/v1/telemetry/playback`, {
    method: "POST",
    headers: { "content-type": "application/json; charset=UTF-8" },
    body: JSON.stringify({ type: "first_audio", durationMs: 600000 })
  });
  assert.equal(response.status, 202);
}));

test("telemetry rejects duration above the documented upper boundary", async () => withServer(async base => {
  const response = await fetch(`${base}/v1/telemetry/playback`, json({
    type: "first_audio", durationMs: 600001
  }));
  const payload = await response.json();
  assert.equal(response.status, 422);
  assert.equal(payload.error, "invalid_duration");
}));

test("HEAD reuses GET headers with an empty body", async () => withServer(async base => {
  for (const path of ["/healthz", "/v1/config"]) {
    const get = await fetch(`${base}${path}`);
    const head = await fetch(`${base}${path}`, { method: "HEAD" });
    assert.equal(head.status, 200, path);
    assert.equal(await head.text(), "", path);
    assert.ok(Number(head.headers.get("content-length")) > 0, path);
    assert.equal(head.headers.get("content-type"), get.headers.get("content-type"), path);
  }
}));

test("405 is per-path with an exact Allow header; unknown paths stay 404", async () => withServer(async base => {
  const cases = [
    ["/healthz", "PUT", "GET, HEAD"],
    ["/healthz", "POST", "GET, HEAD"],
    ["/v1/config", "DELETE", "GET, HEAD"],
    ["/v1/telemetry/playback", "GET", "POST"],
    ["/v1/telemetry/playback", "HEAD", "POST"]
  ];
  for (const [path, method, allow] of cases) {
    const response = await fetch(`${base}${path}`, { method });
    assert.equal(response.status, 405, `${method} ${path}`);
    assert.equal(response.headers.get("allow"), allow, `${method} ${path}`);
  }
  for (const method of ["GET", "POST", "DELETE", "HEAD"]) {
    assert.equal((await fetch(`${base}/unknown`, { method })).status, 404, method);
  }
}));

test("per-IP rate limit returns 429 with Retry-After, healthz exempt", async () => {
  await withServer(async base => {
    assert.equal((await fetch(`${base}/v1/config`)).status, 200);
    assert.equal((await fetch(`${base}/v1/config`)).status, 200);
    const limited = await fetch(`${base}/v1/config`);
    assert.equal(limited.status, 429);
    assert.equal((await limited.json()).error, "rate_limited");
    assert.ok(Number(limited.headers.get("retry-after")) >= 1);
    assert.equal((await fetch(`${base}/healthz`)).status, 200);
  }, { rateLimit: { max: 2, windowMs: 60_000 } });
});

test("structured log line carries type, durations and requestId", async () => {
  const lines = [];
  await withServer(async base => {
    const response = await fetch(`${base}/v1/telemetry/playback`,
      json({ type: "first_audio", durationMs: 1200 }));
    const body = await response.json();
    // finish fires server-side; give it a tick before asserting.
    await new Promise(resolve => setTimeout(resolve, 25));
    assert.equal(lines.length, 1);
    const entry = JSON.parse(lines[0]);
    assert.equal(entry.requestId, body.requestId);
    assert.equal(entry.type, "first_audio");
    assert.equal(entry.eventDurationMs, 1200);
    assert.equal(typeof entry.durationMs, "number");
    assert.equal(entry.method, "POST");
    assert.equal(entry.path, "/v1/telemetry/playback");
    assert.equal(entry.status, 202);
  }, { logger: line => lines.push(line) });
});

test("parsePort accepts valid values and rejects junk with a friendly message", () => {
  assert.equal(parsePort(undefined), 8787);
  assert.equal(parsePort(""), 8787);
  assert.equal(parsePort("8899"), 8899);
  assert.equal(parsePort(" 8899 "), 8899);
  assert.equal(parsePort(8899), 8899);
  for (const bad of ["abc", "0", "-1", "65536", "87.5", "8787x",
    "0x10", "1e3", "+8787", "8787.0", "0b1000"]) {
    assert.throws(() => parsePort(bad), /Invalid PORT/, bad);
  }
});

test("rate limiter caps tracked IPs even when no bucket has expired", () => {
  const now = 1_000_000;
  const check = createRateLimiter({ max: 100, windowMs: 60_000, maxTrackedIPs: 3 });
  check("ip-a", now);
  check("ip-b", now + 1);
  check("ip-c", now + 2);
  check("ip-d", now + 3);
  // Oldest bucket (ip-a) was evicted, so it gets a fresh full quota.
  assert.equal(check("ip-a", now + 4).allowed, true);
});

test("shutdownServer closes a listening server", async () => {
  const server = createServer({ logger: () => {} });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  assert.equal(server.listening, true);
  await shutdownServer(server, { graceMs: 1000 });
  assert.equal(server.listening, false);
});

test("openapi stays in sync with the implementation", async () => {
  const spec = JSON.parse(await readFile(new URL("../openapi.json", import.meta.url), "utf8"));
  const pkg = JSON.parse(await readFile(new URL("../package.json", import.meta.url), "utf8"));
  assert.equal(spec.info.version, pkg.version);
  assert.equal(spec.components.schemas.PlaybackEvent.additionalProperties, false);
  for (const path of ["/healthz", "/v1/config"]) {
    assert.ok(spec.paths[path].get, path);
    assert.ok(spec.paths[path].head, path);
    assert.ok(spec.paths[path].get.responses["405"], path);
  }
  const telemetry = spec.paths["/v1/telemetry/playback"].post.responses;
  for (const code of ["202", "400", "405", "413", "415", "422", "429"]) {
    assert.ok(telemetry[code], code);
  }
  assert.ok(spec.servers[0].description.includes("self-hosted"));
});
