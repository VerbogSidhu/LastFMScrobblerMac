#!/bin/zsh
# Sourced by build/test scripts after changing to the repository root.
# Keep the compiler and SDK together. A caller's explicit choices take priority.
if [[ -z "${DEVELOPER_DIR:-}" && -x /Library/Developer/CommandLineTools/usr/bin/swift && -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
    export SDKROOT="${SDKROOT:-$DEVELOPER_DIR/SDKs/MacOSX26.5.sdk}"
fi
if [[ -z "${SDKROOT:-}" ]]; then
    export SDKROOT="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
fi
lastfm_swift="$(/usr/bin/xcrun --find swift)"
# Keep compiler and package caches local to this checkout.
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/ModuleCache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$PWD/.build/ModuleCache}"
lastfm_build_options=(--build-system native --cache-path "$PWD/.build/swiftpm-cache")
