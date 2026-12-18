# Data and privacy — V1.00

LastFM Scrobbler runs locally on your Mac and connects directly to the music services it uses. The app does not contain an advertising or analytics SDK.

## Data on your Mac

- **macOS Keychain:** your Last.fm API secret and authorized session key.
- **App preferences:** your API key, account name, setup state, and display/scrobbler settings.
- **`~/Library/Application Support/LastFM/`:** locally recorded scrobbles (the only source of the lists, stats, and reports the app shows), pending offline scrobbles, artwork mappings, extracted Apple Music artwork, and downloaded image caches. A profile picture you choose is saved there as a resized copy in `profile_pictures/` (one file per account, never uploaded; kept when you disconnect, removed with Remove Profile Picture). Listening records include track, artist, album, and play time. Pending plays also retain their account association.
- **System URL cache:** cached network responses. The app also keeps temporary in-memory caches and a recent activity log.

These local history and queue files are ordinary files in your user account; they are not encrypted by the app. Exported JSON files are written wherever you choose in the save dialog.

## Data sent to services

- **Last.fm:** account and API information for authorization; track, artist, album, duration, and start time for scrobbles; current-track metadata for now-playing updates. The app sends nothing else to Last.fm and does not request your library, profile, or charts.
- **Deezer:** artist names and, for cover searches, artist plus album or track names. Image URLs returned by services are downloaded from their artwork hosts.
- **Apple Music on this Mac:** macOS Automation access reads playback state, track metadata, and artwork, and sends the playback controls you use. The app does not upload audio files.

Opening a service link launches its website in your browser. Those services handle the requests under their own policies.

## Your controls

- Pause scrobbling from the app to stop playback monitoring.
- Disconnect in Account settings to remove the saved API credentials, session, and account name. Reset also returns the app to setup. Local history and pending plays are kept.
- Export or clear locally recorded listening history in Advanced settings. Clearing local history does not remove Last.fm history or pending offline plays.
- Manage the app's Apple Music access in System Settings → Privacy & Security → Automation.
- Manage history already submitted to Last.fm on the Last.fm website.

Uninstalling the app does not automatically erase Keychain entries, preferences, or files in Application Support. Pending plays are account scoped and are not sent as another account's listening history.
