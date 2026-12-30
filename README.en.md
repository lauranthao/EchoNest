<div align="center">

<br>

<img src="docs/logo.png" alt="EchoNest" width="128">

<h1>EchoNest</h1>

<p><strong>Local files, your own music servers, and your cloud drives, in one place.</strong></p>

<p>A music player for iOS. No account. No subscription. No tracking. No built-in online catalog.</p>

[![Version](https://img.shields.io/badge/version-0.1.0%20build103-111827?style=flat-square)](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103)
[![iOS](https://img.shields.io/badge/iOS-18%2B-6b7280?style=flat-square)](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103)
[![Swift](https://img.shields.io/badge/Swift-native-6b7280?style=flat-square)](#building)
[![License](https://img.shields.io/badge/license-MPL--2.0-6b7280?style=flat-square)](LICENSE)
[![Stars](https://img.shields.io/github/stars/lauranthao/EchoNest?style=flat-square&color=6b7280)](https://github.com/lauranthao/EchoNest/stargazers)

[**Download build103**](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103) &nbsp;·&nbsp; [Website](https://lauranthao.github.io/EchoNest/en/) &nbsp;·&nbsp; [简体中文](README.md) &nbsp;·&nbsp; [Issues](https://github.com/lauranthao/EchoNest/issues)

<br>

<table>
  <tr>
    <td align="center" width="33%"><img src="docs/screenshots/97BC4D05-B631-4A15-B253-27474AB8E532-photo-61F46637-BCDF-4072-9F66-B2D13A68CC10.jpg" alt="Discover" width="255"></td>
    <td align="center" width="34%"><img src="docs/screenshots/556A82E1-9741-4FB5-AF1B-3A63B3A5927C-photo-626D674C-9E77-4672-ACBC-04F4CE8DED6E.jpg" alt="Home" width="255"></td>
    <td align="center" width="33%"><img src="docs/screenshots/F97582C8-CAFE-4572-98F8-E83E29C63239-photo-112B73AB-212F-42B7-80DC-0D64466756E9.jpg" alt="Immersive lyrics" width="255"></td>
  </tr>
  <tr>
    <td align="center"><strong>Discover</strong><br><sub>Shuffle play, rediscover your library</sub></td>
    <td align="center"><strong>Home</strong><br><sub>Keep listening, playlists at a glance</sub></td>
    <td align="center"><strong>Immersive lyrics</strong><br><sub>Word by word, over the artwork</sub></td>
  </tr>
</table>

</div>

---

## Contents

- [Why EchoNest](#why-echonest)
- [Screenshots](#screenshots)
- [Features](#features)
- [Installation](#installation)
- [Building](#building)
- [Questions](#questions)
- [Privacy](#privacy)
- [Contributing](#contributing)
- [License](#license)

---

## Why EchoNest

Your songs live in a few places: files on your phone, a server at home, a cloud drive. EchoNest connects them into one library. One search covers everything, and playback, artwork, and lyrics come from the source each song belongs to.

| | |
| :--- | :--- |
| **Several sources at once** | Local files, multiple music servers, and multiple cloud accounts, all connected |
| **Word-by-word lyrics** | Word-timed lyrics highlight as they are sung; missing lyrics and artwork are matched in the background |
| **No account** | No sign-up, no subscription, no tracking. Credentials stay in this device's Keychain |
| **Only your music** | Your local files, your servers, your cloud drives. No bypassing memberships, DRM, or access controls |

| Item | Details |
| :--- | :--- |
| Latest version | 0.1.0 build103 ([download the IPA](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103)) |
| Requirements | iOS 18 or later, iPhone / iPad |
| Bundle ID | `com.haostudio.echonest` |
| Publisher | HAo Studio |
| Website | [English](https://lauranthao.github.io/EchoNest/en/) · [中文](https://lauranthao.github.io/EchoNest/) |
| License | [Mozilla Public License 2.0 (MPL-2.0)](LICENSE) |

---

## Screenshots

### Interface

Home, Discover, Library, Search. Artist and album pages. Settings, servers, and cloud drives.

| **Home** | **Discover** | **Library** | **Search** |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/556A82E1-9741-4FB5-AF1B-3A63B3A5927C-photo-626D674C-9E77-4672-ACBC-04F4CE8DED6E.jpg" alt="Home" width="200"> | <img src="docs/screenshots/97BC4D05-B631-4A15-B253-27474AB8E532-photo-61F46637-BCDF-4072-9F66-B2D13A68CC10.jpg" alt="Discover" width="200"> | <img src="docs/screenshots/40F44258-8153-473E-873A-0453DB523BBE-photo-26F2E6B4-FC53-4DAA-96B3-B44ED3BB8CF6.jpg" alt="Library" width="200"> | <img src="docs/screenshots/FD037586-87DD-4538-9B6B-1A13C13B9646-photo-4BF94776-7E7B-4AB3-9E5B-8AC376852032.jpg" alt="Search" width="200"> |
| <sub>Keep listening & playlists</sub> | <sub>Shuffle play</sub> | <sub>Local & all sources</sub> | <sub>Every source, one search</sub> |

| **Artist** | **Album** | **Settings** | **Servers & cloud** |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/FDE50574-7A2E-45AF-AF32-95A439C2311E-photo-A5C656EB-3943-42D6-824E-A94D47F8CA59.jpg" alt="Artist page" width="200"> | <img src="docs/screenshots/0C6121F8-F6B2-48AE-B861-120F525A41C8-photo-C3A732B9-59C9-475A-B05C-3140B00F9406.jpg" alt="Album page" width="200"> | <img src="docs/screenshots/6F43F1F2-BA75-471D-B66C-689378D6B331-photo-2AB61EC0-D79C-42D8-94B9-96C6358E464F.jpg" alt="Settings" width="200"> | <img src="docs/screenshots/9DF959C4-39C8-4D55-9BC0-7660477EC6E6-photo-B2BACD83-1587-4469-B24D-E7FC5B4FD227.jpg" alt="Servers and cloud drives" width="200"> |
| <sub>Top tracks & albums</sub> | <sub>Tracks & in-page search</sub> | <sub>Caches, themes, About</sub> | <sub>Servers & cloud accounts</sub> |

### Players

Four looks: Minimal, Classic, Vinyl, Immersive lyrics.

| **Minimal** | **Classic** | **Vinyl** | **Immersive lyrics** |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/3DFC4A1E-971D-4E44-9537-69FD6DB7C60F-photo-F71FE32D-AEAE-483A-B529-1586856E7CCD.jpg" alt="Minimal player" width="200"> | <img src="docs/screenshots/48FDE6FD-3D08-4A8A-89F2-F71D4E292697-photo-60E2D77B-3D0A-4CDD-BEFE-6C733474EB46.jpg" alt="Classic player" width="200"> | <img src="docs/screenshots/F8EBB025-7A08-4815-A47B-338F30BED13B-photo-E90A2C5C-B766-4019-B621-FD7032875A1D.jpg" alt="Vinyl player" width="200"> | <img src="docs/screenshots/F97582C8-CAFE-4572-98F8-E83E29C63239-photo-112B73AB-212F-42B7-80DC-0D64466756E9.jpg" alt="Immersive lyrics" width="200"> |
| <sub>Artwork & lyrics</sub> | <sub>The familiar player</sub> | <sub>Spinning record</sub> | <sub>Word by word</sub> |

---

## Features

### Sources

| Source | Details |
| :--- | :--- |
| **Local music** | Import single files or whole folders. mp3, flac, ogg, opus, ape, wma, dsf, dff, wv, tta, mpc, aac, ac3, dts, amr, and more; formats the system cannot decode are transcoded. Same-name lyrics files (`.lrc`, `.yrc`, `.qrc`, `.ttml`, etc.) match automatically. Title, artist, and cover can be edited; “Artist - Title” file names are parsed |
| **Music servers** | Navidrome / Subsonic / OpenSubsonic, Jellyfin, Emby, Feiniu Music (fnOS, unofficial API), Songloft, Audiobookshelf, Plex (your own account token). Several online at once, each with its own account; stars sync with the server. Delete a server and its index, favorites, recents, queue, caches, and credentials go with it |
| **SMB / NFS** | Read-only browsing and playback from shared folders. SMB2 and NFSv3; no SMB1, SMB3 encryption, forced signing, Kerberos, DFS, or NFSv4. Songs download to cache before playing |
| **Apple Music** | With MusicKit authorization, search the subscription catalog and play library and subscription songs. A subscription is required. Playback uses the system player, so EQ and rate do not apply. Self-signed builds may lack the MusicKit entitlement and fail authorization |
| **WebDAV drives** | Jianguoyun, Nextcloud / ownCloud, Synology NAS, AList bridge, generic WebDAV. Several accounts at once; you choose which folders to scan, and only those are indexed |
| **Chinese cloud drives** | Aliyun Drive, Baidu Netdisk, Quark, 115, Guangya, 123 Pan. Sign in inside the app and credentials are captured, or enter a token / cookie manually. Folders are selectable. See the note below |

> [!NOTE]
> These services have no public music API for third parties, so direct connections use unofficial interfaces: they may break when the services change, and may trigger account risk controls. Credentials stay in the on-device Keychain, are not uploaded, and are not logged. If you would rather not, use WebDAV or an AList bridge.

### Playback

| Feature | Details |
| :--- | :--- |
| Pages | Home, Discover, Library, Search; artist, album, and playlist pages with in-page search |
| Player | Artwork, lyrics, and queue. Tap the artwork for lyrics; lyrics can be hidden or full-screen. Swipe to skip, swipe down to close. Tap an artist or album to go there |
| Queue | Play next, add to queue, drag to reorder. Shuffle, repeat one, repeat all, playback rate. Queue and progress survive a relaunch |
| Sound | Equalizer and presets, sleep timer with fade-out, crossfade, gapless playback with the next track preloaded |
| System | Mini player; artwork and progress on the Lock Screen and in Control Center, with remote controls; background playback; pause when headphones are unplugged; audio interruption handling; AirPlay |
| Interface | Chinese / English, sidebar on iPad. Format, sample rate, and bitrate shown as they are |

### Lyrics and track info

| Feature | Details |
| :--- | :--- |
| Word by word | The artwork moves behind the lyrics. Word-timed lyrics (YRC, QRC, TTML, enhanced LRC, structured server lyrics, embedded word-timed lyrics) highlight word by word; line-only lyrics spread the highlight across the line. It can be turned off |
| Matched for you | Songs missing lyrics or artwork are filled in in the background: imported songs, freshly scanned cloud songs, and songs found missing during playback. Public iTunes (TW and US), Deezer, MusicBrainz, and LRCLIB endpoints; a match is only applied when it is the same song, version words must agree, duration is not required, album artwork is reused, older songs are backfilled after launch |
| Matched by hand | “Match song” in the player menu: edit the title and artist, then pick from the candidates yourself |

### Library

| Feature | Details |
| :--- | :--- |
| Favorites & downloads | Favorites sync with server stars; recently played, shuffle play; offline downloads, with a cancellable download queue |
| Caches | Artwork in memory and on disk; played songs are cached on disk and replayed from there. Size, switches, and clearing are in Settings |
| Listening stats | Recorded on the device: one play when a song starts, duration counts actual playback seconds. Week / month / year / all time, top songs, artists, albums |
| Playlists & backup | Playlist import / export as `.m3u`; backup and restore for library, playlists, and settings; batch tag editing; local and cloud folder browsing |
| Wi-Fi transfer | The app runs a local server; you upload from a browser with an access code. Plain HTTP — only on networks you trust |
| Themes & About | Light and dark themes. The About page lists version, website, source, publisher, privacy, open-source licenses, and changelog; update checks are there too |

> [!NOTE]
> Widgets are not in the current build. The source is in `ios/Widget/`; self-signed builds do not enable the App Group or widget extension, and the app says so.

---

## Installation

EchoNest is not on the App Store. Releases are unsigned IPAs. You sign them yourself.

1. Download `EchoNest-0.1.0-build103.ipa` from [v0.1.0-build103](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103).
2. Sign and install with your own Apple ID or developer certificate, using AltStore, SideStore, Feather, KSign, or a similar tool, on iOS 18 or later.
3. A free Apple ID signs for 7 days, with a limit on simultaneous installs. Sign again when it expires; your data stays. Paid developer accounts last longer. Apple's and your signing tool's rules apply.

---

## Building

You need macOS, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
# Unsigned IPA; version and build number come from ios/project.yml
bash scripts/build-ipa.sh

# Xcode project only
cd ios && xcodegen generate && open EchoNest.xcodeproj

# Tests
swift test --package-path ios
cd server && npm test
```

### Layout

| Path | What it is |
| :--- | :--- |
| `ios/` | Swift Package (`PlaybackCore` playback and source adapters, `EchoNestUI` interface) and the app target; `project.yml` is the XcodeGen config |
| `server/` | Dependency-free Node.js API: health check, remote config, playback-event acknowledgement. Stores no credentials, media URLs, or telemetry |
| `docs/` | Website, Chinese and English, published with GitHub Pages; `docs/screenshots/` holds the app screenshots |
| `dev-docs/` | Architecture, API, privacy, and deployment notes |
| `scripts/build-ipa.sh` | Packaging script. Checks version, icon, launch screen, background audio, and more; if a check fails, no IPA |

---

## Questions

<details>
<summary><strong>Why is it not on the App Store?</strong></summary>

Releases are unsigned IPAs. You sign them with your own Apple ID or developer certificate. See [Installation](#installation).

</details>

<details>
<summary><strong>My signature expired. Is my data gone?</strong></summary>

No. Sign and install again; your library, playlists, and settings stay. You can also back up in the app first.

</details>

<details>
<summary><strong>Apple Music authorization fails.</strong></summary>

Self-signed builds may lack the MusicKit entitlement, and authorization fails without it. Apple Music requires a subscription, and playback uses the system player, so EQ and rate do not apply.

</details>

<details>
<summary><strong>Are direct Chinese cloud connections safe?</strong></summary>

Credentials stay in the on-device Keychain, are not uploaded, and are not logged. But these connections use unofficial interfaces, which may break and may trigger account risk controls. If you would rather not, use WebDAV or an AList bridge.

</details>

<details>
<summary><strong>Where are my accounts and passwords stored?</strong></summary>

Only in this device's Keychain. There is no EchoNest account, no tracking, and no third-party analytics.

</details>

<details>
<summary><strong>Are there widgets?</strong></summary>

Not in the current build. The source is in `ios/Widget/`; self-signed builds do not enable the App Group or widget extension.

</details>

<details>
<summary><strong>How do I update?</strong></summary>

Check for updates in Settings. New versions are on [GitHub Releases](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103); download and sign again.

</details>

---

## Privacy

- No EchoNest account, no subscription, no behavioral tracking, no third-party analytics SDKs.
- Server and cloud accounts, passwords, tokens, and cookies stay in this device's Keychain. They are not uploaded.
- Playback, artwork, and lyrics requests go directly between your device and your own servers / cloud drives.
- Update checks only ask for the latest version number. No personal information is sent.

---

## Contributing

Open an [issue](https://github.com/lauranthao/EchoNest/issues) for bugs and suggestions. Read the architecture and API notes in `dev-docs/` before changing code.

---

## License

EchoNest is under the [Mozilla Public License 2.0 (MPL-2.0)](LICENSE).

In short: commercial use is fine. If you redistribute modified project files, those files stay open under MPL-2.0. Files you write yourself can stay closed; the whole product does not have to be open.

See [NOTICE](NOTICE) for protocol and trademark attribution, and “About → Open-source licenses” in the app for third-party licenses. The server is dependency-free Node.js.

---

<div align="center">

<img src="docs/logo.png" alt="EchoNest" width="44">

**EchoNest** · HAo Studio

[Download build103](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103) &nbsp;·&nbsp; [Website](https://lauranthao.github.io/EchoNest/en/) &nbsp;·&nbsp; [简体中文](README.md) &nbsp;·&nbsp; [Back to top](#echonest)

</div>
