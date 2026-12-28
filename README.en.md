<p align="center"><img src="docs/logo.png" alt="EchoNest" width="120"></p>

[简体中文](README.md) · **English**

# EchoNest

**EchoNest — a local + server + cloud-drive music player.**

EchoNest is an iOS music player for your own library: your local songs, your own music servers, and your own cloud drives, merged into one library. No account, no subscription, no tracking, and no built-in online catalog — what you can listen to depends on what is in your files, servers, and cloud drives.

- Latest release: **0.1.0 build44** ([download the IPA](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build44))
- Requirements: iOS 16 or later (iPhone / iPad, adaptive layout for large screens and foldable form factors)
- Bundle ID: `com.haostudio.echonest`
- Publisher: HAo Studio
- Website: https://lauranthao.github.io/EchoNest/ ([中文](https://lauranthao.github.io/EchoNest/) · [English](https://lauranthao.github.io/EchoNest/en/))

## Features

### Library sources (connect several at once)

- **Local music**: import single files or whole folders (all common audio formats: mp3 / flac / ogg / opus / ape / wma / dsf / dff / wv / tta / mpc / ac3 / dts / amr and more; formats the system cannot decode are transcoded automatically). Same-name `.lrc` lyrics are picked up automatically; you can edit title / artist / album, import lyrics, and set a custom cover. Files named "Artist - Title" get the artist parsed automatically.
- **Music servers (multiple online at once)**: Navidrome / Subsonic / OpenSubsonic, Jellyfin, Emby, Feiniu Music (fnOS, unofficial private API), Songloft, Audiobookshelf (audiobooks/podcasts), and Plex (with your own account token). SMB / NFS shares are also supported read-only (SMB2, NFSv3; no SMB1, SMB3 encryption, forced signing, Kerberos, DFS, or NFSv4; playback downloads the whole song to cache first). Each server keeps its own account; library and search merge concurrently, and playback, artwork, lyrics, and star sync route to the server a song belongs to. Deleting a server deletes its data too (index, favorites, recents, queue, caches, credentials).
- **Apple Music**: authorize with MusicKit to search the subscription catalog and play your library and subscription songs (subscription required; playback uses the system player, so EQ/rate do not apply; self-signed builds may lack the MusicKit entitlement and fail authorization).
- **WebDAV cloud drives (multiple accounts at once)**: Jianguoyun, Nextcloud / ownCloud, Synology NAS, AList bridge, and generic WebDAV presets. Pick which folders to scan; only those are indexed.
- **Chinese cloud drives, direct**: Aliyun Drive, Baidu Netdisk, Quark, 115, Guangya, and 123 Pan, sign in inside the app and credentials are captured automatically (manual token / cookie entry still works), with folder selection. Note: these services offer no public music API for third parties, so direct connections use unofficial interfaces that may break when they change, and may trigger account risk controls. Credentials stay in the on-device Keychain only — never uploaded, never logged. If that bothers you, use WebDAV or an AList bridge instead.

### Playback and interface

- Home / Discover / Library / Search, artist, album, and playlist pages, and unified search across local files, all servers, and all cloud drives.
- Full-screen player: cover / lyrics / queue faces, tap the cover to open lyrics, close or expand lyrics to full screen, sleep timer and EQ right on the player, tap artist or album to jump, swipe to change tracks, swipe down to close, system volume slider, AirPlay. Artist / album / playlist pages include in-page search, a three-button action row, and a top-tracks shelf.
- Mini player, Lock Screen and Control Center Now Playing (artwork, progress, remote controls), background playback, pause on headphone unplug, audio interruption handling.
- Queue: play next, add to queue, drag to reorder, shuffle / repeat one / repeat all, playback speed; queue and progress restore after relaunch.
- Lyrics: structured server lyrics, classic LRC, same-folder `.lrc`, synced highlighting, tap a line to seek. Plain-text lyrics without timestamps display statically — timing is never faked.
- Favorites synced with server stars, recently played, shuffle play, download for offline listening.
- Caches: two-level artwork cache (memory + disk) and audio cache (played songs are cached to disk and replayed without re-streaming). Size, toggle, and clear live in Settings.
- Settings include an About page (version, website, source repository, publisher, privacy, open-source license, feedback, acknowledgements, changelog) and update checking.
- Equalizer (EQ) with sound presets (real audio processing), sleep timer with fade-out, crossfade and gapless playback (next track preloaded).
- Home Screen and Lock Screen widgets (self-signing may strip the App Group / extension, so widget data may not update or the widget may not install; the app says so in its UI).
- Listening statistics and reports (real on-device records: one count per actual play, duration counts only seconds actually played; week / month / year / all time, top tracks / artists / albums), playlist import / export (.m3u), folder browsing for local files and cloud drives, and true format / sample-rate / bitrate display (never inflated).
- Backup and restore (library, playlists, settings), multiple themes (light / dark), offline download management (true queue cancellation, downloaded items, storage use), and batch tag editing.
- Wi-Fi transfer on your local network: the app serves an upload page; open the address with its access code in a browser to add songs (plain HTTP — only enable it on networks you trust).
- Online lyrics / artwork / track-info matching: imported songs, cloud-drive scans, and songs missing lyrics/artwork at playback are auto-matched in the background (public iTunes TW+US, Deezer, MusicBrainz, and LRCLIB APIs with multi-source fallback; tiered same-song checks before applying, version words must agree; songs without duration still match, artwork-only fallback, same-album artwork reuse, backfill on launch). The player menu has Match Song for manual candidate picking.
- Chinese / English interface switch and a full iPad sidebar layout.

## Supported formats

- **Audio**: MP3, FLAC, WAV, AAC, M4A, ALAC, AIFF (AIF/AIFF), OGG, Opus, APE, WMA, DSF, DFF (DSD), WavPack (WV), TTA, MPC, AC3, DTS, AMR. Formats iOS can decode play natively; the rest are transcoded automatically (local files, servers, and cloud drives alike).
- **Lyrics**: synced LRC (same-folder `.lrc` auto-linked), structured server lyrics, plain-text lyrics.
- **Playlists**: M3U import / export.

## Install (self-signing)

EchoNest is not on the App Store. Releases are unsigned IPAs that you sign yourself:

1. Download `EchoNest-0.1.0-build44.ipa` from the latest Release: https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build44
2. Sign and install it with your own Apple ID / developer certificate using any self-signing tool (AltStore, SideStore, Feather, KSign, etc.).
3. Free Apple ID signing expires after 7 days and limits how many apps you can install at once; a paid developer account lasts longer. Apple's and your signing tool's rules apply.

## Build

You need macOS, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
# Build an unsigned IPA (version/build read from ios/project.yml,
# output ios/EchoNest-<version>-build<build>.ipa)
bash scripts/build-ipa.sh

# Generate the Xcode project only
cd ios && xcodegen generate && open EchoNest.xcodeproj

# Run tests
swift test --package-path ios
cd server && npm test
```

Repository layout:

- `ios/`: Swift Package (`PlaybackCore` playback and source adapters + `EchoNestUI` interface) and the app target; `project.yml` is the XcodeGen config.
- `server/`: dependency-free Node.js API (health check, remote config, playback event acknowledgement). Stores no credentials, media URLs, or telemetry.
- `docs/`: the website (Chinese + English), served by GitHub Pages.
- `dev-docs/`: architecture, API, privacy, and deployment notes.
- `scripts/build-ipa.sh`: packaging script with in-package checks (version, icon, launch screen, background audio); no IPA is produced if a check fails.

## Privacy

- No EchoNest account, no subscription, no behavior tracking, no third-party analytics SDKs.
- Server and cloud-drive accounts, passwords, tokens, and cookies live only in this device's Keychain and are never uploaded to any EchoNest server.
- Playback, artwork, and lyrics requests go directly between your device and your own servers / cloud drives.
- Update checking only asks the public update source for the latest version number; no personal information is sent.
- EchoNest only plays content you have the right to access: local files, your own servers, and your own cloud drives. It does not bypass any membership, DRM, or access control.

## License

EchoNest is open source under the [Mozilla Public License 2.0 (MPL-2.0)](LICENSE).

Why MPL-2.0: commercial use is allowed; it is file-level copyleft — if you redistribute modified files from this project, those files must stay open under MPL-2.0, while files you write yourself may stay closed, so a whole product does not have to be open. That fits "open source + commercial edition side by side" better than GPL, and keeps contributed fixes from being taken closed better than MIT.

Protocol and trademark attributions are in [NOTICE](NOTICE). EchoNest uses no third-party open-source libraries: iOS uses only Apple system frameworks, and the server is dependency-free Node.js.
