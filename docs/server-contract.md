# Server contract v1

The server is deliberately separate from the user's Subsonic server. It never receives Subsonic passwords, auth tokens, or media URLs.

- `GET|HEAD /healthz`: liveness response with request ID (HEAD: headers only).
- `GET|HEAD /v1/config`: non-secret app configuration, API version, and adapter capability metadata. Adapters are the ones the app really ships — `subsonic`, `jellyfin`, `webdav`, `cloud` (all direct-client, user server required) and `local` (on-device). Feature flags are honest: cloud library sync, subscriptions, account management and telemetry persistence are all `false`.
- `POST /v1/telemetry/playback`: allowlisted event acknowledgement only. Payload is not persisted.
- Unknown paths return `404` for any method; a wrong method on a known path returns `405` with an exact `Allow` header. `/v1/*` is rate-limited per client IP (fixed window, `429` + `Retry-After`); `/healthz` is exempt so container health checks never trip it.

The telemetry allowlist is `resolve_started`, `resolve_failed`, `first_audio`, and `playback_failed`. Optional `durationMs` must be an integer from 0 to 600000. Requests must use the exact `application/json` media type, contain a top-level JSON object, and be no larger than 16 KiB. Malformed JSON or a non-object JSON value returns `400`; unknown fields (only `type` and `durationMs` are allowed), unsupported event types, or invalid durations return `422`.

All server/cloud adapters are direct-client mode: the app connects to the server chosen by the user. This product API does not proxy, store, or relay third-party media.

Every request emits one structured JSON log line (`ts`, `level`, `requestId`, `method`, `path`, `status`, `durationMs`, plus telemetry `type`/`eventDurationMs` when accepted). An invalid `PORT` fails fast with a plain message; `SIGTERM`/`SIGINT` shut down gracefully (in-flight requests finish, then connections are force-closed after a grace period).
