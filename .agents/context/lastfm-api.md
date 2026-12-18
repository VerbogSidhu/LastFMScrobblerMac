# Last.fm API Reference & Protocol

This document describes the Last.fm Web Services 2.0 integration used by **LastFMSwift**.

---

## 1. Endpoints & Base Configuration

- **Base URL**: `https://ws.audioscrobbler.com/2.0/`
- **Format**: JSON (`format=json`)
- **No read-only key**: since 1 Dec 2026 Last.fm answers every method except the four below with error 33 ("Pro Required", HTTP 403). The app has no public read key and never calls a read method.
- **Registered API Key & Secret**: Configured by user in UserDefaults (`lastfm_api_key`, `lastfm_api_secret`).
- **Session Key**: Obtained through web authentication flow, stored in UserDefaults (`lastfm_session_key`).

---

## 2. Authentication Flow (`ScrobbleService.swift`)

1. **Request Token**:
   - `auth.getToken` (GET) -> returns 32-character token.
2. **User Authorization in Browser**:
   - URL: `http://www.last.fm/api/auth/?api_key=<API_KEY>&token=<TOKEN>`
3. **Session Key Exchange**:
   - `auth.getSession` (POST, signed with MD5) -> returns permanent `sessionKey`.

---

## 3. MD5 Signature Generation Algorithm

All authenticated POST requests (scrobble, updateNowPlaying, getSession) require an `api_sig` parameter generated as follows:

1. Collect all query/form parameters **excluding** `format` and `callback`.
2. Sort parameters alphabetically by key name (ASCII sort).
3. Concatenate each `key + value` without separators.
4. Append the application's `api_secret` to the end of the string.
5. Compute the MD5 hash (lowercase hex string).

### Swift Implementation
```swift
func generateSignature(params: [String: String], secret: String) -> String {
    let sorted = params
        .filter { $0.key != "format" && $0.key != "callback" }
        .sorted { $0.key < $1.key }
        .map { "\($0.key)\($0.value)" }
        .joined()
    
    let toHash = sorted + secret
    return Insecure.MD5.hash(data: Data(toHash.utf8))
        .map { String(format: "%02hhx", $0) }
        .joined()
}
```

---

## 4. API Methods (the only four)

| Method | HTTP | Auth Required | Purpose |
|---|---|---|---|
| `auth.getToken` | GET | API key | Starts web authorization |
| `auth.getSession` | POST | Yes (Signed) | Exchanges the authorized token for a session key and the account name |
| `track.updateNowPlaying` | POST | Yes (Signed) | Broadcasts current playing track to Last.fm profile |
| `track.scrobble` | POST | Yes (Signed) | Submits confirmed scrobble (track, artist, album, timestamp) |

Every other method (`user.*`, `artist.*`, `album.*`, `track.love`, `track.getInfo`, ...) requires a Pro-owned API key. Never add one. `ProRestrictionTests` fails when a method name outside this table appears in `Sources/`. All lists, stats, reports and the inspector read plays stored by `ScrobbleStatsManager`.

---

## 5. Rate Limiting & Error Handling

- Last.fm allows up to **5 requests per second**.
- Scrobbles are delivered from the offline queue with bounded backoff. Error 33 is kept for retry like other transient errors.
- Menu bar counts come from local plays and are recomputed on every change and once a minute.
