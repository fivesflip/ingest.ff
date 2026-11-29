#!/bin/bash
# Publishes a release that installed apps pick up through "Update to …":
#   ./release.sh 0.7 "What's new"
# Sets the version, builds, zips the app, commits, tags and creates the GitHub release (needs `gh`).
set -e
cd "$(dirname "$0")"
VERSION="$1"; NOTES="${2:-}"
[ -z "$VERSION" ] && { echo "usage: ./release.sh <version> [notes]"; exit 1; }
[ -n "$(git status --porcelain)" ] && { echo "Commit your changes first."; exit 1; }
/usr/bin/sed -i '' "s#<key>CFBundleShortVersionString</key><string>[^<]*</string>#<key>CFBundleShortVersionString</key><string>$VERSION</string>#" Info.plist
NO_INSTALL=1 ./build.sh >/dev/null
ZIP="build/ingest.ff-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent build/ingest.ff.app "$ZIP"
git commit -qam "Version $VERSION"
git tag "v$VERSION"
git push -q && git push -q origin "v$VERSION"
gh release create "v$VERSION" "$ZIP" --title "ingest.ff $VERSION" --notes "$NOTES

**Install:** unzip, move \`ingest.ff.app\` to Applications, first launch right-click → Open (not notarized). Installed apps from 0.7 on update themselves."
