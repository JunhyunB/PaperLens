#!/bin/bash
# Builds build/PaperLens.app from the SwiftPM package (release) and ad-hoc signs it.
# Usage: scripts/build_app.sh [--install]   (--install copies the app to /Applications)
# APP_OUT=<path>.app builds somewhere else, leaving build/PaperLens.app (which may be running) alone.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product PaperLens
swift build -c release --product paperlens-command

APP="${APP_OUT:-build/PaperLens.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

cp ".build/release/PaperLens" "$APP/Contents/MacOS/PaperLens"
# The terminal command. Not in MacOS/: PaperLens and paperlens are the same name on a macOS disk.
cp ".build/release/paperlens-command" "$APP/Contents/Helpers/paperlens"
cp -R ".build/release/PaperLens_PaperLensCore.bundle" "$APP/Contents/Resources/"
cp "macos/Info.plist" "$APP/Contents/Info.plist"
# SwiftSoup is linked into the app; its license asks to travel with it.
mkdir -p "$APP/Contents/Resources/Licenses"
install -m 644 ".build/checkouts/SwiftSoup/LICENSE" "$APP/Contents/Resources/Licenses/SwiftSoup.txt"
# The icon, twice: Assets.car for macOS 26 and later, the .icns for older systems and the disk image. scripts/make_icon.swift draws both.
cp "macos/PaperLens.icns" "macos/Assets.car" "$APP/Contents/Resources/"
echo "APPL????" > "$APP/Contents/PkgInfo"

# Finder metadata / xattrs on copied assets make codesign refuse the bundle.
xattr -cr "$APP"
find "$APP" -name ".DS_Store" -delete
codesign --force --deep --sign - "$APP"
echo "built: $APP"

if [[ "${1:-}" == "--install" ]]; then
    rm -rf "/Applications/PaperLens.app"
    cp -R "$APP" "/Applications/PaperLens.app"
    echo "installed: /Applications/PaperLens.app"
fi
