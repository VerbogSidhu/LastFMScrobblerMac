# V1.00 — release candidate

- Last.fm now answers every API method except scrobbling, now-playing, and sign-in with "Pro Required". The app no longer calls any of them: Recent, Top Artists, Top Albums, Stats, Reports, and the artist and album inspector are built from plays recorded on this Mac, work offline, and update as plays are added or removed. Totals can be lower than your Last.fm profile.
- Removed love/unlove (and ⌘L); Open on Last.fm links remain. The refresh button and ⌘R reload the local lists and retry plays waiting in the offline queue.
- Artwork is looked up (Deezer) only for rows on screen, deduplicated and rate-limited; the lists never wait for it.

- The sidebar avatar can be set by clicking it, its right-click menu, or dropping an image on it (Last.fm no longer provides a profile photo); the picture is a resized copy kept per account on this Mac.
- Optional Discord Rich Presence for the current track, in builds made with a local copy of the Discord Social SDK. Off by default.
- Correct top-artist and top-album period results, including empty periods and refreshes.
- Native Library and Playback menus with discoverable shortcuts; Settings opens with ⌘, and closes with Escape.
- Artist and album cards work as native buttons. Playback controls, volume, settings, and the seek control have clearer accessibility labels.
- Sidebar content scrolls at smaller window sizes while Settings stays available. Track status has its own line beside long metadata.
- A new play resets the previous play’s accepted-scrobble badge. Manual submission stays disabled after success.
- V1.00/build 100 identification, optimized release packaging, architecture-labeled archives, checksums, and build records.
- Updated setup, privacy, licensing, and release documentation.

This candidate is ad-hoc signed for local testing. Public distribution signing, notarization, and the remaining manual scenarios are tracked in `release-v1.00.md`.
