#!/bin/zsh
# Copies the macOS parts of the Discord Social SDK into Vendor/, which git ignores.
# The SDK may not be redistributed: download it from your app's page in the Discord Developer Portal.
# Usage: ./scripts/setup-discord-sdk.sh [path to the unzipped discord_social_sdk folder]
set -eu
cd "${0:A:h:h}"
source_sdk="${1:-$HOME/Downloads/discord_social_sdk}"
destination=Vendor/discord_social_sdk
files=(include/cdiscord.h lib/release/libdiscord_partner_sdk.dylib License-Notices.txt)
for file in "${files[@]}"; do
    if [[ ! -f "$source_sdk/$file" ]]; then
        print -u2 "Not a Discord Social SDK folder (missing $file): $source_sdk"
        exit 1
    fi
done
/usr/bin/git check-ignore -q "$destination/include/cdiscord.h" || {
    print -u2 "$destination is not ignored by git; refusing to copy the SDK there."
    exit 1
}
for file in "${files[@]}"; do
    mkdir -p "$destination/${file:h}"
    cp -X "$source_sdk/$file" "$destination/$file"
done
print "Discord Social SDK installed in $destination"
