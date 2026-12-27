# Security and privacy baseline

- Never embed server secrets, provider private keys, or service credentials in the iOS app.
- Do not bypass subscriptions, DRM, regional restrictions, or access controls.
- Integrate only documented APIs and media resources the user or service is authorized to access.
- Do not log signed media URLs, tokens, personal identifiers, or raw provider responses.
- Deploy behind TLS; local development binds to loopback only.
- Treat remote configuration as untrusted and validate all fields locally.
- Account sync and subscriptions stay disabled until authentication, retention, deletion, and billing requirements are reviewed.
