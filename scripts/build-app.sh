#!/bin/zsh
set -eu
set -o pipefail
cd "${0:A:h:h}"
source scripts/toolchain.sh

configuration="${BUILD_CONFIGURATION:-release}"
signing_identity="${SIGNING_IDENTITY:--}"
if [[ "$configuration" != release && "$configuration" != debug ]]; then
    print -u2 'BUILD_CONFIGURATION must be release or debug.'
    exit 1
fi
/usr/bin/plutil -lint Info.plist scripts/LastFM.entitlements
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
build_number="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist)"
if [[ ! "$version" =~ '^[0-9]+(\.[0-9]+){1,2}$' || ! "$build_number" =~ '^[0-9]+$' ]]; then
    print -u2 'Info.plist must contain a numeric version and build number.'
    exit 1
fi

"$lastfm_swift" build "${lastfm_build_options[@]}" --configuration "$configuration"
binary_directory="$("$lastfm_swift" build "${lastfm_build_options[@]}" --configuration "$configuration" --show-bin-path)"
# Stage outside synced folders, which may attach Finder metadata while signing.
stage="$(mktemp -d "${TMPDIR:-/tmp}/lastfm-package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/LastFM.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp -X "$binary_directory/LastFM" "$bundle/Contents/MacOS/LastFM"
cp -X Info.plist "$bundle/Contents/Info.plist"
cp -X Resources/LastFM.icns "$bundle/Contents/Resources/LastFM.icns"
cp -X LICENSE "$bundle/Contents/Resources/LICENSE"
cp -X docs/privacy.md "$bundle/Contents/Resources/privacy.md"
discord_description='not included'
if [[ "$LASTFM_DISCORD_SDK" == 1 ]]; then
    mkdir -p "$bundle/Contents/Frameworks"
    cp -X "$discord_library" "$bundle/Contents/Frameworks/"
    cp -X "$discord_sdk/License-Notices.txt" "$bundle/Contents/Resources/DiscordSocialSDK-License-Notices.txt"
    discord_description='included'
fi
/usr/bin/xattr -cr "$bundle"

signing_description='Ad-hoc signed local build; not notarized'
embedded_library="$bundle/Contents/Frameworks/${discord_library:t}"
if [[ "$signing_identity" == - ]]; then
    if [[ -f "$embedded_library" ]]; then /usr/bin/codesign --force --sign - "$embedded_library"; fi
    /usr/bin/codesign --force --sign - "$bundle"
else
    # Hardened runtime only loads libraries signed by the same team, so replace Discord's signature.
    if [[ -f "$embedded_library" ]]; then
        /usr/bin/codesign --force --sign "$signing_identity" --options runtime --timestamp "$embedded_library"
    fi
    /usr/bin/codesign --force --sign "$signing_identity" --options runtime --timestamp --entitlements scripts/LastFM.entitlements "$bundle"
    signing_description='Identity signed; notarization must be completed separately'
fi
/usr/bin/codesign --verify --deep --strict "$bundle"

architectures="$(/usr/bin/lipo -archs "$bundle/Contents/MacOS/LastFM")"
architecture_label="${architectures// /-}"
artifact="LastFM-${version}-build${build_number}-${architecture_label}"
if [[ "$configuration" != release ]]; then artifact+="-$configuration"; fi
/usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$bundle" "$stage/$artifact.zip"
(
    cd "$stage"
    /usr/bin/shasum -a 256 "$artifact.zip" > "$artifact.sha256"
    /usr/bin/shasum -a 256 -c "$artifact.sha256"
)
{
    print "LastFM V$version (build $build_number)"
    print "Configuration: $configuration"
    print "Architectures: $architectures"
    print "Signing: $signing_description"
    print "SDK: $SDKROOT"
    print "Discord Social SDK: $discord_description"
    print "Compiler: $lastfm_swift"
    "$lastfm_swift" --version
    print "Archive: $artifact.zip"
} > "$stage/$artifact-build-info.txt"

# Replace only the generated app, once a complete package has passed verification.
# Do not merge into an old bundle: leftover resources would invalidate its signature.
rm -rf .build/LastFM.app
mv "$bundle" .build/LastFM.app
mv -f "$stage/$artifact.zip" "$stage/$artifact.sha256" "$stage/$artifact-build-info.txt" .build/
/usr/bin/codesign --verify --deep --strict .build/LastFM.app
print "Built $PWD/.build/LastFM.app"
print "Archive: $PWD/.build/$artifact.zip"
print "Checksum: $PWD/.build/$artifact.sha256"
print "$signing_description"
