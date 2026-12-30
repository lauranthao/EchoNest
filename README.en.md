<p align="center">
  <img src="docs/logo.png" alt="EchoNest" width="128">
</p>

<h1 align="center">EchoNest</h1>

<p align="center">
  <strong>Local files + music servers + cloud drives, merged into one library.</strong><br>
  No account, no subscription, no tracking, and no built-in online catalog — what you can listen to depends on what is in your own files, servers, and cloud drives.
</p>

<p align="center">
  <a href="https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103"><img alt="Version 0.1.0 build103" src="https://img.shields.io/badge/version-0.1.0%20build103-ff5f8f?style=flat-square"></a>
  <a href="https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103"><img alt="iOS 18+" src="https://img.shields.io/badge/iOS-18%2B-111827?style=flat-square&logo=apple&logoColor=white"></a>
  <a href="LICENSE"><img alt="License MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-6d5cff?style=flat-square"></a>
  <img alt="Swift" src="https://img.shields.io/badge/Swift-native-f05138?style=flat-square&logo=swift&logoColor=white">
</p>

<p align="center">
  <a href="https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103"><strong>⬇ Download the latest build103</strong></a>
  &nbsp;·&nbsp;
  <a href="https://lauranthao.github.io/EchoNest/en/">Website</a>
  &nbsp;·&nbsp;
  <a href="README.md">简体中文</a>
</p>

---

## Overview

| Item | Details |
| --- | --- |
| Latest release | **0.1.0 build103** ([download the IPA](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103)) |
| Requirements | iOS 18 or later (iPhone / iPad, adaptive layout for large and foldable form factors) |
| Bundle ID | `com.haostudio.echonest` |
| Publisher | HAo Studio |
| Website | [English](https://lauranthao.github.io/EchoNest/en/) · [中文](https://lauranthao.github.io/EchoNest/) |
| License | [Mozilla Public License 2.0 (MPL-2.0)](LICENSE) |

> EchoNest only plays content you are entitled to access: your local files, your own servers, and your own cloud drives. It does not bypass any membership, DRM, or access control.

## Features

### 🎵 Library sources (connect several at once)

- **Local music** — import single files or whole folders (mp3 / flac / ogg / opus / ape / wma / dsf / dff / wv / tta / mpc / aac / ac3 / dts / amr and more; formats the system cannot decode are transcoded automatically). Same-name lyrics files (`.lrc` / `.yrc` / `.qrc` / `.ttml` and more) are picked up automatically; you can edit title / artist / album, import lyrics, and set a custom cover. Files named “Artist - Title” get the artist parsed automatically.
- **Music servers (multiple online at once)** — Navidrome / Subsonic / OpenSubsonic, Jellyfin, Emby, Feiniu Music (fnOS, unofficial private API), Songloft, Audiobookshelf (audiobooks / podcasts), and Plex (with your own account token). SMB / NFS shares are also supported read-only (SMB2, NFSv3; no SMB1, SMB3 encryption, forced signing, Kerberos, DFS, or NFSv4; playback downloads the whole song to cache first). Each server keeps its own account; library and search merge concurrently, and playback, artwork, lyrics, and star sync route to the server a song belongs to. Deleting a server deletes its data too (index, favorites, recents, queue, caches, credentials).
- **Apple Music** — authorize with MusicKit to search the subscription catalog and play your library and subscription songs (subscription required; playback uses the system player, so EQ / rate do not apply; self-signed builds may lack the MusicKit entitlement and fail authorization).
- **WebDAV cloud drives (multiple accounts at once)** — Jianguoyun, Nextcloud / ownCloud, Synology NAS, AList bridge, and generic WebDAV presets. Pick which folders to scan; only those are indexed.
- **Chinese cloud drives, direct** — Aliyun Drive, Baidu Netdisk, Quark, 115, Guangya, and 123 Pan; sign in inside the app and credentials are captured automatically (manual token / cookie entry still works), with folder selection. Note: these services offer no public music API for third parties, so direct connections use unofficial interfaces that may break when they change, and may trigger account risk controls. Credentials stay in the on-device Keychain only — never uploaded, never logged. If that bothers you, use WebDAV or an AList bridge instead.

### ▶️ Playback & interface

- Home / Discover / Library / Search, artist / album / playlist pages, and unified search across local files, all servers, and all cloud drives.
- Full-screen player with artwork / lyrics / queue panes, tap artwork for lyrics, optional and full-screen lyrics, sleep timer and EQ right in the player, tap artist or album to jump, swipe to skip, swipe down to dismiss, system volume slider, and AirPlay; artist / album / playlist pages include in-page search, quick actions, and a top-tracks shelf.
- Mini player, Lock Screen and Control Center Now Playing (artwork, progress, remote controls), background playback, pause on headphone removal, and audio-interruption handling.
- Queue: play next, add to queue, drag to reorder, shuffle / repeat one / repeat all, playback rate; queue and progress are restored after relaunch.
- Equalizer with presets (real audio processing), sleep timer with fade-out, crossfade, and gapless playback with next-track preloading.
- Home and Lock Screen widgets are not included in the current build (the source stays in `ios/Widget/`; self-signed builds do not enable the App Group or widget extension, and the UI says so).
- Chinese / English interface switching, with a full iPad sidebar layout.

### 🎤 Lyrics & metadata

- Flowing artwork fills the player as a background with lyrics rendered on top; word-by-word karaoke highlighting follows source timing when available (YRC / QRC / TTML / enhanced LRC / structured server lyrics / embedded word-timed lyrics), otherwise words are spread evenly across each line. Word highlighting can be turned off.
- Online lyrics / artwork / track-info matching runs in the background for imported songs, freshly scanned cloud songs, and songs missing lyrics or artwork at playback (public iTunes TW + US, Deezer, MusicBrainz, and LRCLIB endpoints as multi-source fallback; graded matching only applies confident matches, version words must agree, duration is not required, artwork is fetched first for unscraped songs, album artwork is reused, and older songs are backfilled after launch). “Match song” in the player menu lets you edit title / artist and pick a candidate manually.

### 🗂 Library management

- Favorites synced with server stars, recently played, shuffle play, and offline downloads.
- Two-level artwork cache (memory + disk) and an audio cache (played songs are cached to disk and replayed without re-streaming); size, toggles, and clearing live in Settings.
- Listening statistics and reports recorded on-device (a play counts once at start; duration counts actual playback seconds only; week / month / year / all time, top songs / artists / albums), playlist import / export as `.m3u`, local and cloud folder browsing, and honest format / sample-rate / bitrate display.
- Backup and restore (library, playlists, settings), multiple light / dark themes, offline-download management (real queue cancellation, downloaded items, storage use), and batch tag editing.
- Wi-Fi transfer over your LAN: the app runs a local server and you upload through a browser using an access code (plain HTTP — only enable it on trusted networks).
- An About page in Settings (version, website, source, publisher, privacy, open-source licenses, feedback, credits, changelog) plus update checks.

## Installation (self-signing)

EchoNest is not on the App Store. Releases are unsigned IPAs that you sign yourself:

1. Download `EchoNest-0.1.0-build103.ipa` from the [latest release (v0.1.0-build103)](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103).
2. Sign and install it with your own Apple ID / developer certificate using any self-signing tool (such as AltStore, SideStore, Feather, or KSign).
3. Free Apple IDs are limited to 7 days and a small number of simultaneous installs, after which you re-sign; paid developer accounts last longer. Apple's and your signing tool's rules apply.

## Building

You need macOS, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
# Build an unsigned IPA (version / build number come from ios/project.yml;
# output: ios/EchoNest-VERSION-buildNUMBER.ipa)
bash scripts/build-ipa.sh

# Generate the Xcode project only
cd ios && xcodegen generate && open EchoNest.xcodeproj

# Run tests
swift test --package-path ios
cd server && npm test
```

### Repository layout

| Path | Description |
| --- | --- |
| `ios/` | Swift Package (`PlaybackCore` playback and source adapters + `EchoNestUI` interface) and the app target; `project.yml` is the XcodeGen config |
| `server/` | Dependency-free Node.js API (health check, remote config, playback-event acknowledgement); stores no credentials, media URLs, or telemetry |
| `docs/` | Website (Chinese + English, published with GitHub Pages) |
| `dev-docs/` | Architecture, API, privacy, and deployment notes |
| `scripts/build-ipa.sh` | Packaging script with self-checks for version, icon, launch screen, background audio, and more; no IPA is produced if a check fails |

## Privacy

- No EchoNest account, no subscription, no behavioral tracking, and no third-party analytics SDKs.
- Server and cloud-drive accounts, passwords, tokens, and cookies live only in this device's Keychain and are never uploaded to any EchoNest server.
- Playback, artwork, and lyrics requests go directly between your device and your own servers / cloud drives.
- Update checks only query a public update source for the latest version number and send no personal information.

## License

EchoNest is open source under the [Mozilla Public License 2.0 (MPL-2.0)](LICENSE).

Why MPL-2.0: commercial use is allowed; its file-level copyleft means modified project files must stay open under MPL-2.0 when redistributed, while files you write yourself may remain closed and the whole product need not be open. It suits “open source + commercial” better than GPL, and protects contributed changes from being taken closed better than MIT.

See [NOTICE](NOTICE) for protocol and trademark attribution, and “About → Open-source licenses” in the app for third-party component licenses. The server is dependency-free Node.js.

---

<p align="center">
  <sub>EchoNest · HAo Studio · <a href="https://lauranthao.github.io/EchoNest/en/">Website</a> · <a href="https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103">Download build103</a></sub>
</p>
