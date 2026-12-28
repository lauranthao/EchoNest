# EchoNest

A clean-room commercial music application foundation, developed independently from the legacy Soda app.

## Repository layout

- `ios/`: Swift package (PlaybackCore + EchoNestUI) and the iOS app target. Generate the Xcode project with `xcodegen` in `ios/` (see `project.yml`). App: Subsonic/Navidrome server (HTTPS, or HTTP on a private LAN) with Keychain credentials, local files/folders and a self-hosted server in one unified library: first-launch source setup, Home / Discover / Library / Search, browse artists/albums/playlists/favorites across both sources, unified search, download server tracks for offline playback, server star sync and scrobbling, queue restoration, full player with cover art, synced lyrics, seek, queue, shuffle/repeat/rate, AirPlay, lock-screen Now Playing with artwork and remote seek, background audio (iOS 16+). No account, no subscription, no tracking; credentials stay in Keychain and playback goes directly between the device and the user server.
- `server/`: dependency-free Node.js API foundation and endpoint tests.
- `docs/`: architecture, API contract, privacy, deployment, and development notes.
- `.github/workflows/ci.yml`: automated Swift and Node test jobs.

## Current milestone

The iOS core implements playback queue invariants, explicit playback state transitions, quality-specific cache identity, cancellation-safe stream resolution, AVPlayer item-readiness gating, and audio-session interruption handling. The Subsonic adapter supports search and stream URL resolution against a user-configured server; remote servers must use HTTPS, and credentials are stored locally in Keychain.

The server provides health, revisioned non-secret configuration, and allowlisted playback telemetry acknowledgement. It is stateless and does not persist telemetry, credentials, or media URLs.

Cloud sync, subscriptions, account management, persistent telemetry storage, and additional provider adapters are not implemented. Future integrations must use documented and authorized interfaces.

## Packaging

On macOS with Xcode and XcodeGen, run `scripts/build-ipa.sh` to produce an unsigned `ios/EchoNest-0.1.0-build12.ipa` for self-signing (bundle `com.haostudio.echonest`, version 0.1.0 build 12).

## Unified library milestone

EchoNest core includes concurrent multi-source search, cross-source recording grouping with retained playable variants, partial-source failure diagnostics, and queue append/play-next/reorder/previous/next/repeat-all operations. See [library, search, and queue contract](docs/library-search-queue.md).
