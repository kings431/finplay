# Finplay for iOS

A native SwiftUI client for Jellyfin, for iPhone and iPad (iOS 17+). It mirrors the desktop and TV app: home, library browsing, search, playlists, Live TV (Guide, On now, Hockey), offline downloads, Play on (cast to other Jellyfin apps and be a cast target) and Watch together (SyncPlay).

## Build

The Xcode project is generated from `project.yml` with [xcodegen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
cd ios
xcodegen generate
open Finplay.xcodeproj
```

Re-run `xcodegen generate` whenever files are added or removed.

From the command line, for a simulator:

```bash
xcodebuild -project Finplay.xcodeproj -scheme Finplay \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -configuration Debug build
```

## Try it without a server

`DevServer/server.mjs` is a small mock Jellyfin server (movies, shows, Live TV, HLS and direct play, push socket, SyncPlay). It needs Node 22 and ffmpeg.

```bash
cd ios/DevServer
node server.mjs        # listens on :8096
```

Sign in from the simulator at `http://localhost:8096` as `demo` / `demo`. `POST /debug/push` with a JSON body is broadcast to connected sockets, which is how Play on commands are simulated.

## Layout

- `Finplay/Core` – Jellyfin client, models, auth (tokens in the Keychain), playback, downloads, push socket, Play on and SyncPlay models.
- `Finplay/Features` – one folder per screen area (Home, Detail, Library, Search, Playlists, LiveTV, Player, Downloads, Remote, Settings).
- `Finplay/Components` – shared cards, menus and theme.

iPhone and iPad share one layout: a floating bottom bar (Home, Library, Live TV, Favorites, Search) with downloads, casting, the admin dashboard and settings as buttons along the top.

## Playback

Finplay plays files as stored, like the desktop app. AVPlayer handles what iOS opens natively (MP4/MOV with H.264 or HEVC; gives AirPlay and Picture in Picture). Everything else (MKV, AVI, MPEG-TS and live TV, DTS/TrueHD, picture subtitles) goes to libmpv through [MPVKit](https://github.com/mpvkit/MPVKit), direct play with no server transcode. The server only transcodes (HLS to AVPlayer) when the quality limit in Settings forces it. Swift Package Manager fetches MPVKit the first time you build.

## Not yet verified

Only the mock server has been exercised. Still to check against a real server and device: HEVC/fMP4 transcode profiles, background download resume after the app is killed, Picture in Picture and AirPlay hardware routing, and signing for a physical device.
