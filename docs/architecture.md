# Architecture baseline

- iOS local core owns playback state transitions, queue integrity, and stable cache identity.
- Server owns revisioned non-secret remote configuration and accepts minimal operational telemetry.
- The app must remain usable if the server is offline.
- A track must enter preparing before playing; failed resolution must not silently become playback.
- The active track appears in the queue at most once.
- Cache keys use provider, provider track ID, quality, and container; never signed URLs.
- Remote configuration is advisory and is validated locally.
- This is a clean-room baseline. Legacy source reuse requires file-level license and dependency review first.
- Provider adapters require documented, authorized interfaces.
