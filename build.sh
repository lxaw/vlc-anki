#!/bin/bash
# Builds "build/Mandarin Player.app".
# With --install, also copies it to /Applications.
set -euo pipefail
cd "$(dirname "$0")"

# Fetches only what is missing.
./fetch-deps.sh

APP="build/Mandarin Player.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling..."
swiftc -swift-version 5 -O -target arm64-apple-macos15.0 \
    -import-objc-header Sources/Player/Bridge.h -Xcc -Ivendor/vlc/include \
    -Lvendor/vlc/lib -lvlc -Xlinker -rpath -Xlinker @executable_path/lib \
    $(find Sources -name '*.swift') -o "$APP/Contents/MacOS/MandarinPlayer"

echo "Assembling app..."
cp Info.plist "$APP/Contents/Info.plist"
cp -R vendor/vlc/lib vendor/vlc/plugins "$APP/Contents/MacOS/"
cp vendor/whisper/whisper-cli "$APP/Contents/MacOS/"
cp vendor/data/cedict_ts.u8 vendor/data/frequency.txt vendor/data/chinese.tsv "$APP/Contents/Resources/"
swift tools/make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature for running on this Mac. No hardened runtime, so the
# VideoLAN-signed libraries can be loaded.
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = --install ]; then
    installed="/Applications/Mandarin Player.app"
    # Only ever replace an earlier copy of this app.
    if [ -e "$installed" ] && ! grep -q local.mandarin-player "$installed/Contents/Info.plist" 2>/dev/null; then
        echo "$installed is a different app, so it was not replaced." >&2
        exit 1
    fi
    if pgrep -qf "$installed/Contents/MacOS/MandarinPlayer"; then
        echo "Quit Mandarin Player first, then run this again." >&2
        exit 1
    fi
    rm -rf "$installed"
    ditto "$APP" "$installed"
    echo "Installed $installed"
fi
