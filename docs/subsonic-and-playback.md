# Local source and playback contract

## Public local interfaces

- `Track` is a source-neutral value model. Its stable ID is `sourceID:sourceTrackID`; the provider's original track ID is retained separately.
- `MusicSource` exposes async search and stream URL resolution. A source may only resolve tracks whose `sourceID` it owns.
- `Player` exposes play, pause, resume, stop, and interruption lifecycle methods.
- `PlaybackCoordinator` owns queue consistency, request generations, and the playback state machine.
- `AudioPlaybackEngine` is the platform audio output boundary. The iOS implementation uses AVPlayer.

## Subsonic

The first adapter uses the documented Subsonic-compatible JSON endpoints `search3.view` and `stream.view`. Authentication uses a per-request random salt and the Subsonic token digest (MD5(password + salt)); the raw password is not retained by the adapter. Production servers must use HTTPS. HTTP is accepted only for loopback development hosts.

Credentials and stream URLs are sensitive. Do not log them, put them in analytics, or persist signed/authorized URLs as cache identities. The user supplies their own Subsonic-compatible server and account; no shared server or media catalog is bundled.

## Lock-screen / interruption behavior

The iOS host app must enable the Audio background mode and configure its audio session for playback. `AudioSessionInterruptionObserver` pauses when the system reports an interruption and resumes only when the interruption ends with `shouldResume` and playback was active before the interruption. Manual pause is not overridden.

This milestone handles audio-session interruptions. Lock-screen Now Playing metadata and remote transport commands are a separate integration step.
