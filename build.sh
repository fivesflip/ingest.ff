#!/bin/bash
# Builds ingest.ff.app into build/. Glass and HUD look are both included and switched inside the app.
# Install: `./build.sh --install` copies it to ~/Applications – or to the folder named in a local
# `.install-dir` file (not committed), e.g.: echo "$HOME/Desktop/My Apps" > .install-dir
set -e
cd "$(dirname "$0")"
NAME="ingest.ff"
swift build -c release
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Ingest "$APP/Contents/MacOS/Ingest"
sed -e "s#<string>ingest</string>#<string>$NAME</string>#g" Info.plist > "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" >/dev/null

if [ "$1" = "--install" ] || [ -f .install-dir ]; then
    DEST="$HOME/Applications"
    [ -f .install-dir ] && DEST="$(cat .install-dir)"
    mkdir -p "$DEST"
    rm -rf "$DEST/$NAME.app"
    cp -R "$APP" "$DEST/"
    echo "$DEST/$NAME.app"
else
    echo "$APP"
fi
