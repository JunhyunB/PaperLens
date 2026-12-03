#!/bin/bash
# Builds build/PaperLens.app and packs it into build/PaperLens-<version>.dmg
# (the app plus an Applications shortcut, so installing is one drag).
# Release: gh release create v<version> build/PaperLens-<version>.dmg build/PaperLens.dmg
# The app is ad-hoc signed, not notarized: on another Mac the first launch needs
# "Open Anyway" in System Settings, or `xattr -dr com.apple.quarantine /Applications/PaperLens.app`.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build_app.sh

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" macos/Info.plist)
DMG="build/PaperLens-$VERSION.dmg"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

cp -R build/PaperLens.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "PaperLens $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
# Same file under a fixed name: the README's download link points at releases/latest/download/PaperLens.dmg.
cp "$DMG" build/PaperLens.dmg
echo "dmg: $DMG ($(du -h "$DMG" | cut -f1))"
