# API contract v1

- GET /healthz: returns status and request ID.
- GET /v1/config: returns revisioned non-secret configuration. The app uses safe local defaults when offline.
- POST /v1/telemetry/playback: accepts resolve_started, resolve_failed, first_audio, playback_failed and optional durationMs from 0 through 600000.

Do not send media URLs, access tokens, user identifiers, or raw provider responses. Initial telemetry is validated and acknowledged but not persisted.
