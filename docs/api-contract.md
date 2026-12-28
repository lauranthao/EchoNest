# API contract v1

- GET|HEAD /healthz: returns status and request ID (HEAD: headers only).
- GET|HEAD /v1/config: returns revisioned non-secret configuration, the real source adapters (subsonic, jellyfin, webdav, cloud, local) and honest feature flags (cloud library sync, subscriptions, account management, telemetry persistence all false). The app uses safe local defaults when offline.
- POST /v1/telemetry/playback: accepts resolve_started, resolve_failed, first_audio, playback_failed and optional durationMs from 0 through 600000. Any other field is rejected with 422.
- Unknown paths: 404. Wrong method on a known path: 405 with Allow. /v1/* is per-IP rate-limited (429 + Retry-After); /healthz is exempt.

Do not send media URLs, access tokens, user identifiers, or raw provider responses. Initial telemetry is validated and acknowledged but not persisted.
