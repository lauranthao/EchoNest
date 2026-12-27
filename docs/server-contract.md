# Server contract v1

The server is deliberately separate from the user's Subsonic server. It never receives Subsonic passwords, auth tokens, or media URLs.

- `GET /healthz`: liveness response with request ID.
- `GET /v1/config`: non-secret app configuration, API version, and adapter capability metadata.
- `POST /v1/telemetry/playback`: allowlisted event acknowledgement only. Payload is not persisted.

The telemetry allowlist is `resolve_started`, `resolve_failed`, `first_audio`, and `playback_failed`. Optional `durationMs` must be an integer from 0 to 600000. Requests must use the exact `application/json` media type, contain a top-level JSON object, and be no larger than 16 KiB. Malformed JSON or a non-object JSON value returns `400`; unsupported event types or invalid durations return `422`.

The initial Subsonic adapter is direct-client mode: the app connects to the server chosen by the user. This product API does not proxy, store, or relay third-party media.
