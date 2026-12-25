# LastFM Scrobbler for Mac — V1.00

ai slop readme below
i used mimo v2.5 for like 99% of it and got gemini 3.8 flash to improve the ui a bunch and then 6.1 sol to fix a bunch of bugs. also used opus 5.5 to add a lyric overlay feature and used opus 5.5 to adjust the app in accordance to the new last.fm api changes. also used deepseek v4.1 flash 1214 to ensure that some songs i listen to locally have their album covers appear on discord rich presences

A native macOS app that scrobbles Apple Music to Last.fm and shows your recent plays, top artists, albums, statistics, and reports, all built from the plays this Mac recorded.

## What it does

- Automatically scrobbles eligible Apple Music plays, with a persistent offline queue.
- Shows the current track, matching artwork, playback controls, and scrobble progress.
- Browses recent plays, top artists, top albums, listening statistics, and reports. These come from plays recorded on this Mac, so they work offline and can be lower than your Last.fm profile.
- Supports manual scrobbles and shareable listening cards. Open any track on Last.fm to love it there.
- Runs in the Dock or menu bar, with configurable accents and launch at login.
- Optionally shows the current track on your Discord profile (needs the Discord Social SDK at build time).
- Stores the API secret and authorized session in macOS Keychain.

## Requirements

- macOS 13 Ventura or later.
- Apple Music for automatic playback detection.
- A Last.fm account and your own [Last.fm API key and secret](https://www.last.fm/api/account/create). Last.fm now requires a Pro subscription to create a new API key; an existing key keeps scrobbling.
- For building: Xcode or Command Line Tools with a compatible Swift compiler and macOS SDK. The tests use Swift Testing and require a newer toolchain/runtime than the app's macOS 13 deployment target.

## Build and install

```sh
./scripts/test.sh
./scripts/build-app.sh
```

The build script defaults to an optimized release build for the Mac's current architecture. It creates:

- `.build/LastFM.app`
- `.build/LastFM-1.00-build100-<architecture>.zip`
- Matching `.sha256` and `-build-info.txt` files.

Copy `.build/LastFM.app` into Applications, then open it. A raw `swift build` executable is not a complete app bundle and does not include the Automation permission description or app icon.

The default package is ad-hoc signed for local testing. It is not notarized. See the [release checklist](docs/release-v1.00.md) for distribution requirements and build options.

### Discord Social SDK (optional)

Discord Rich Presence uses the [Discord Social SDK](https://docs.discord.com/developers/discord-social-sdk/getting-started/using-c++), which may not be redistributed, so it is not in this repository. The app builds and runs without it. To include it, download the C++ SDK from your application's page in the Discord Developer Portal, then run:

```sh
./scripts/setup-discord-sdk.sh ~/Downloads/discord_social_sdk
```

This copies the macOS library and header into `Vendor/discord_social_sdk`, which git ignores. Builds then embed the library in the app and its ZIP. Use `LASTFM_DISCORD_SDK=0 ./scripts/build-app.sh` for a build without it.

In the app, open Settings → Discord, enter your Discord application ID, and turn it on.

Tracks with a bundled cover (Push by Jane Remover; every track on status update music by leroy) use that image instead of the online lookup. Discord can only load public https images, so the covers are served from this repository's public raw GitHub addresses.

## First launch

1. Enter your API key and secret in the setup window.
2. Continue to Last.fm, authorize the app in your browser, then return to finish connecting.
3. Allow the app to control Apple Music when macOS asks. This permits playback detection and controls.
4. Play a track in Apple Music. The dashboard and menu bar show the current track and progress.

To change accounts or reconnect, open Settings → Account. If Apple Music access was denied, enable it in System Settings → Privacy & Security → Automation.

## Lyrics

The app also shows the lyrics of whatever Apple Music is playing, one line at a time, in a see-through card pinned to the top-right corner of your screen (this used to be the separate Lyrics Overlay app). Turn it on or off from the menu bar popover, and adjust it in Settings > Lyrics. Lyrics come from `.lrc` files in `~/Music/Lyrics` first, then [LRCLIB](https://lrclib.net). The lyrics log is at `~/Library/Logs/LastFM-Lyrics.log`.

## Daily use

| Shortcut | Action |
|---|---|
| ⌘R | Refresh the lists and retry plays waiting in the offline queue |
| ⌘N | Open the manual scrobbler |
| ⌘1–⌘5 | Switch dashboard tabs |
| ⌘, | Open Settings |

The default scrobble threshold is half the track duration or four minutes, whichever comes first. Tracks lasting 30 seconds or less are skipped. Only observed listening time counts; seeking forward does not earn listening time. Pausing monitoring preserves the current play's submission state.

Eligible plays are saved before delivery. Temporary network failures remain queued for retry, scoped to the account that recorded them. Authentication failures require reconnecting the account. Keeping the app open allows its queue to retry.

Settings → Advanced can export or clear local listening history. Clearing local history does not delete your Last.fm scrobbles or pending queue. Read the [data and privacy notes](docs/privacy.md) for storage and network details.

## Development

```text
Sources/
├── App/        App lifecycle, shared state, and navigation
├── Core/       Playback monitoring, credentials, persistence, and caches
├── Models/     Domain models, API responses, and listening reports
├── Services/   Last.fm requests and artwork lookup
└── UI/         Views, settings, reusable components, and design tokens
Tests/          Isolated Swift Testing regression fixtures
scripts/        Build, test, and packaging tools
```

The test suite uses disposable fixtures; it does not submit real scrobbles or clear personal listening history. The [V1.00 checklist](docs/release-v1.00.md) records validation still required before public distribution.

## Credits and license

Created by VerbogSidhu with AI-assisted development, including MiMo and Gemini. Built with SwiftUI, AppKit, and Apple Charts. Uses Last.fm for listening data, Apple Music artwork, and Deezer artwork fallbacks. This is an independent app, unaffiliated with Last.fm, Apple, or Deezer.

[MIT](LICENSE). Artwork and third-party service content remain subject to their respective owners' terms.
