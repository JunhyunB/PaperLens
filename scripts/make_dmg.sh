#!/bin/bash
# Builds build/PaperLens.app and packs it into build/PaperLens-<version>.dmg (and build/PaperLens.dmg).
# The DMG window looks like the app's side-by-side view (macos/dmg, drawn by scripts/dmg_background.py)
# with PaperLens on the left and an Applications shortcut on the right, so installing is one drag.
# The window layout is stored by Finder: the first run asks to let Terminal (or the app running
# this script) control Finder. Set DMG_PLAIN=1 to skip the layout and get a plain window.
# To try it while build/PaperLens.app is running: APP_OUT=<path>/PaperLens.app DMG_OUT=<folder>.
# Release: scripts/release.sh <version> "<notes>" uploads both DMG files.
# The app is ad-hoc signed, not notarized: on another Mac the first launch needs
# "Open Anyway" in System Settings, or `xattr -dr com.apple.quarantine /Applications/PaperLens.app`.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build_app.sh

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" macos/Info.plist)
VOLNAME="PaperLens $VERSION"
OUT="${DMG_OUT:-build}"
DMG="$OUT/PaperLens-$VERSION.dmg"
RW="$OUT/PaperLens-rw.dmg"
STAGE=$(mktemp -d)
MOUNT=""
cleanup() {
    [[ -n "$MOUNT" ]] && hdiutil detach "$MOUNT" -quiet -force 2>/dev/null || true
    rm -rf "$STAGE" "$RW"
}
trap cleanup EXIT

cp -R "${APP_OUT:-build/PaperLens.app}" "$STAGE/PaperLens.app"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
# One TIFF with both resolutions, so the background is sharp on Retina screens.
tiffutil -cathidpicheck macos/dmg/background.png macos/dmg/background@2x.png -out "$STAGE/.background/background.tiff" 2>/dev/null

rm -f "$RW" "$DMG"
# Room to spare: the volume icon and Finder's .DS_Store are written after mounting.
hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -size 64m -ov "$RW" >/dev/null
MOUNT=$(hdiutil attach "$RW" -readwrite -noverify -noautoopen | awk -F'\t' '/\/Volumes\// {print $NF}')
SetFile -a V "$MOUNT/.background"

if [[ "${DMG_PLAIN:-}" != "1" ]]; then
    # Window 660 x 420 (content, below a 32 pt title bar) at 200,120; icons 128 pt at the spots the background was drawn for.
    osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOLNAME"
        open
        delay 2
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {200, 120, 860, 572}
        set opts to icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 128
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "PaperLens.app" of container window to {169, 290}
        set position of item "Applications" of container window to {491, 290}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
    sync
    sleep 1
fi

# Disk icon last: the Finder step above drops a .VolumeIcon.icns that is already there.
cp -X macos/PaperLens.icns "$MOUNT/.VolumeIcon.icns"
SetFile -a V "$MOUNT/.VolumeIcon.icns"
SetFile -a C "$MOUNT"
sync
hdiutil detach "$MOUNT" -quiet
MOUNT=""
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
# Same file under a fixed name: the README's download link points at releases/latest/download/PaperLens.dmg.
cp "$DMG" "$OUT/PaperLens.dmg"
echo "dmg: $DMG ($(du -h "$DMG" | cut -f1))"
