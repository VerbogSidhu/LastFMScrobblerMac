#!/bin/zsh
set -eu
cd "${0:A:h:h}"
source scripts/toolchain.sh
frameworks="$(/usr/bin/xcode-select -p)/Library/Developer/Frameworks"
args=("${lastfm_build_options[@]}" --disable-xctest --enable-swift-testing)
if [[ -d "$frameworks/Testing.framework" ]]; then
    args+=(-Xswiftc -F -Xswiftc "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$(/usr/bin/xcode-select -p)/Library/Developer/usr/lib")
fi
if [[ "$LASTFM_DISCORD_SDK" == 1 ]]; then
    args+=(-Xlinker -rpath -Xlinker "${discord_library:h}")
fi
"$lastfm_swift" test "${args[@]}" "$@"
