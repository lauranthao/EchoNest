# EchoNest

A clean-room commercial music application foundation, developed independently from the legacy Soda app.

## Repository layout

- `ios/`: Swift package for local playback domain logic, Subsonic direct-client adapter, device Keychain credential storage, and deterministic tests (iOS 16+).
- `server/`: dependency-free Node.js API foundation and endpoint tests.
- `docs/`: architecture, API contract, privacy, deployment, and development notes.
- `.github/workflows/ci.yml`: automated Swift and Node test jobs.

## Current milestone

The iOS core implements playback queue invariants, explicit playback state transitions, quality-specific cache identity, cancellation-safe stream resolution, AVPlayer item-readiness gating, and audio-session interruption handling. The Subsonic adapter supports search and stream URL resolution against a user-configured server; remote servers must use HTTPS, and credentials are stored locally in Keychain.

The core now also provides a unified multi-source library search, cross-source recording grouping, and queue operations for append, play-next, reorder, previous/next, and repeat-all. The server provides health, revisioned non-secret configuration, and allowlisted playback telemetry acknowledgement. It is stateless and does not persist telemetry, credentials, or media URLs.

Cloud sync, subscriptions, account management, persistent telemetry storage, and additional provider adapters are not implemented. Future integrations must use documented and authorized interfaces.
