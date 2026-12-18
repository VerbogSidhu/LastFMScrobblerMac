---
name: lastfm-workflow
description: Build, test, package, and verify the LastFMSwift macOS application.
---

# LastFMSwift workflow

Use `./scripts/test.sh` for isolated regression checks and `./scripts/build-app.sh` for an optimized, complete app bundle. Both source `scripts/toolchain.sh`, which respects explicit toolchain/SDK choices and selects the compatible local development setup when available.

The generated `.build/LastFM.app` includes its icon, Automation description, license, and privacy notes. The versioned ZIP, checksum, and build record identify its version and architecture. Validate signatures on the complete bundle; never copy a new executable into an already signed app.

For local UI checks, quit the old app instance and open the exact packaged app path. Keep personal history and credentials intact. Use isolated tests for destructive history, failed authentication, offline queue, and playback transitions.

Distribution steps and remaining manual checks are in `docs/release-v1.00.md`. Packaging defaults to ad-hoc signing for local use. Developer ID signing, notarization, publishing, and installation are separate actions; do not imply they happened merely because packaging succeeded.
