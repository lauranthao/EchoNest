# Soda Commercial

A clean-room commercial-grade music application foundation, developed independently from the legacy Soda app.

## Repository layout

- `ios/`: Swift package for local playback domain logic and deterministic tests (iOS 16+).
- `server/`: dependency-free Node.js API foundation and endpoint tests.
- `docs/`: architecture, API contract, privacy, and development notes.
- `.github/workflows/ci.yml`: automated Swift and Node test jobs.

## Current milestone

The foundation implements playback queue invariants, explicit playback state transitions, stable cache identity, a health endpoint, revisioned remote configuration, and allowlisted minimal playback telemetry.

No provider source adapters, cloud sync, or subscription features are enabled. Future integrations must use documented and authorized interfaces.