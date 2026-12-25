# Data and privacy — V1.00

LastFM Scrobbler runs locally on your Mac and connects directly to the music services it uses. The app does not contain an advertising or analytics SDK.

## Data on your Mac

- **macOS Keychain:** your Last.fm API secret and authorized session key.
- **App preferences:** your API key, account name, setup state, display/scrobbler settings, and your Discord application ID.
- **`~/Library/Application Support/LastFM/`:** locally recorded scrobbles (the only source of the lists, stats, and reports the app shows), pending offline scrobbles, artwork mappings, extracted Apple Music artwork, and downloaded image caches. A profile picture you choose is saved there as a resized copy in `profile_pictures/` (one file per account, never uploaded; kept when you disconnect, removed with Remove Profile Picture). Listening records include track, artist, album, and play time. Pending plays also retain their account association.
- **System URL cache:** cached network responses. The app also keeps temporary in-memory caches and a recent activity log.

These local history and queue files are ordinary files in your user account; they are not encrypted by the app. Exported JSON files are written wherever you choose in the save dialog.

## Data sent to services

- **Last.fm:** account and API information for authorization; track, artist, album, duration, and start time for scrobbles; current-track metadata for now-playing updates. The app sends nothing else to Last.fm and does not request your library, profile, or charts.
- **Deezer:** artist names and, for cover searches, artist plus album or track names. Image URLs returned by services are downloaded from their artwork hosts.
- **Discord (off by default):** if you turn it on in Settings → Discord, the current track, artist, cover address, Last.fm links, and playback times go to the Discord app on this Mac, which shows them on your profile. There is no Discord sign-in. Each track's cover is looked up on Deezer, unless the track has a bundled cover (Push by Jane Remover, or tracks from status update music by leroy), which Discord loads from the public cover images in the project's GitHub repository. The app uploads no images.
- **Apple Music on this Mac:** macOS Automation access reads playback state, track metadata, and artwork, and sends the playback controls you use. The app does not upload audio files.

Opening a service link launches its website in your browser. Those services handle the requests under their own policies.

## Your controls

- Turn off Discord sharing in Settings → Discord. Pausing playback or monitoring also clears it.
- Pause scrobbling from the app to stop playback monitoring.
- Disconnect in Account settings to remove the saved API credentials, session, and account name. Reset also returns the app to setup. Local history and pending plays are kept.
- Export or clear locally recorded listening history in Advanced settings. Clearing local history does not remove Last.fm history or pending offline plays.
- Manage the app's Apple Music access in System Settings → Privacy & Security → Automation.
- Manage history already submitted to Last.fm on the Last.fm website.

Uninstalling the app does not automatically erase Keychain entries, preferences, or files in Application Support. Pending plays are account scoped and are not sent as another account's listening history.
