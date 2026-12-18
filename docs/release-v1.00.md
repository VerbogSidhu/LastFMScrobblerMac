# V1.00 release checklist

Target: **V1.00, build 100**. `Info.plist` owns the version and build number. Packaging reads those values; About displays them from the running bundle.

## Build artifacts

```sh
./scripts/test.sh
./scripts/build-app.sh
```

The default is an optimized release build, compiled for the current architecture and ad-hoc signed for local testing. The output app is `.build/LastFM.app`. The ZIP, checksum, and build record use `LastFM-1.00-build100-<architecture>` in their filenames.

Build and test scripts select the compatible Command Line Tools compiler with the macOS 26.5 SDK when installed on this development Mac. Explicit `DEVELOPER_DIR` and `SDKROOT` values are respected; elsewhere the selected toolchain and its default macOS SDK are used. Package and module caches stay under `.build/`.

`BUILD_CONFIGURATION=debug` creates a development build with `-debug` in the archive name. Each package is staged in a fresh temporary directory, its signature is checked, and the final app is replaced only after staging succeeds. Build from an unsynced checkout when using the loose app bundle: a sync provider can attach Finder metadata after signing. The ZIP omits that metadata; the extracted ZIP was verified in a temporary folder for this candidate. A checksum verifies the ZIP's bytes; it is not proof of notarization or developer identity.

## Public distribution

A local ad-hoc build is not a notarized public release. The packaging script accepts a Developer ID Application signing identity when the maintainer is ready to create that build:

```sh
SIGNING_IDENTITY='Developer ID Application: Your Name (TEAMID)' ./scripts/build-app.sh
```

That path enables hardened runtime, a secure timestamp, and the Apple Events entitlement needed for Apple Music Automation. It does not submit to Apple, publish a release, or install the app. See Apple's [Apple Events entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.automation.apple-events) and [notarization guidance](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

After notarization and stapling, create the final ZIP and checksum again from the stapled app. The pre-notarization ZIP does not acquire a ticket when the app is stapled later.

## Verification record

Do not mark a check complete from a previous release's results. Record the tested revision, architecture, macOS version, and date alongside the results.

- [x] Regression suite: 47 tests across 9 suites pass for this candidate.
- [x] Optimized app and ZIP build successfully; bundled version is 1.00 / 100.
- [x] Final app signature verifies, ZIP extracts cleanly, and checksum matches.
- [x] Existing-account dashboard, artist/album charts, Settings, and reports are checked in the running app.
- [ ] Menu bar popover is checked in this candidate.
- [ ] Fresh setup and browser authorization complete on a test account.
- [ ] Denied Apple Music permission is explained and recovers after permission is granted.
- [ ] Playback, pause/resume, track changes, and sleep/wake do not duplicate scrobbles.
- [ ] Offline delivery survives restart and resumes for the correct account.
- [ ] Expired/revoked authorization asks to reconnect and retains pending plays.
- [ ] Launch at login and menu-only dashboard reopening work from an installed app.
- [x] Native Library menu, ⌘2/⌘3 navigation, ⌘, Settings, Escape dismissal, and accessibility labels/adjustable seek actions are inspected.
- [ ] Full keyboard traversal, VoiceOver, reduced motion, and minimum-window layouts are checked.
- [ ] Local export and confirmed clear are checked with disposable history.
- [ ] Supported macOS versions and each advertised CPU architecture are checked.
- [ ] Developer ID signing, notarization, stapling, and Gatekeeper assessment pass for the final distribution artifact.
- [x] Candidate release notes, arm64 architecture labels, bundled license/privacy notes, and checksum match the artifact.

### Candidate verification — November 6, 2026

- Source: local `codex/v1-00-polish` changes based on `39799db`; no commit or public release created.
- Host: Apple Silicon, macOS 27.0 (26A428); Command Line Tools Swift 6.4, macOS 26.5 SDK. Other OS versions and Intel are not verified.
- Tests: `./scripts/test.sh` passed 47 tests in 9 suites. New fixtures reproduce missing final history pages and inherited scrobble acceptance before the fixes, then pass after them. Chart fixtures cover empty periods, out-of-order responses, account changes, retry, disconnect, and cancellation.
- Package: `./scripts/build-app.sh` produced an optimized arm64 app; `codesign --verify --deep --strict`, plist validation, ZIP extraction, version/build inspection, and `shasum -a 256 -c` passed.
- UI: the packaged release launches and loads the existing account. Reports load real data through the native Library menu. A development preview of the same implementation also confirms period switching, Settings/About, Escape dismissal, and a live track transition. No destructive history or credential actions were used.

## V1.00 scope

Native Apple Music scrobbling, account-scoped offline delivery, current-track artwork and playback controls, Last.fm history and charts, listening reports, manual scrobbling, share cards, Dock/menu-bar preferences, and local data export. Credentials use Keychain. The release preparation adds consistent version/build identification, optimized packaging, distribution records, and user-facing data documentation.

No public release or notarization is implied by the presence of these files. The original October audit results remain in `audit-resolution.md` as historical evidence only.
