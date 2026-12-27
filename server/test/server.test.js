import test from "node:test";
import assert from "node:assert/strict";
import { createServer } from "../src/server.js";

async function withServer(run) {
  const server = createServer({ configRevision: "test-revision" });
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

test("config contract declares API version and direct Subsonic client mode", async () => withServer(async base => {
  const body = await (await fetch(`${base}/v1/config`)).json();
  assert.equal(body.apiVersion, "1");
  assert.equal(body.revision, "test-revision");
  assert.deepEqual(body.sourceAdapters, [{ id: "subsonic", mode: "direct-client", requiresUserServer: true }]);
  assert.equal(body.features.subscriptions, false);
}));

test("telemetry accepts allowlisted event without echoing sensitive fields", async () => withServer(async base => {
  const response = await fetch(`${base}/v1/telemetry/playback`, json({
    type: "first_audio", durationMs: 1200, streamURL: "must-not-be-echoed", token: "secret"
  }));
  const body = await response.json();
  assert.equal(response.status, 202);
  assert.equal(body.accepted, true);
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
