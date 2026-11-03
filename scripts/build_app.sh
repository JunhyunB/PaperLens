#!/bin/bash
# Builds build/PaperLens.app from the SwiftPM package (release) and ad-hoc signs it.
# Usage: scripts/build_app.sh [--install]   (--install copies the app to /Applications)
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product PaperLens

APP="build/PaperLens.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp ".build/release/PaperLens" "$APP/Contents/MacOS/PaperLens"
cp -R ".build/release/PaperLens_PaperLensCore.bundle" "$APP/Contents/Resources/"
cp "macos/Info.plist" "$APP/Contents/Info.plist"
cp "macos/PaperLens.icns" "$APP/Contents/Resources/PaperLens.icns"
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
