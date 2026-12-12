#!/bin/bash
# Packs Palmpad.app into a disk image whose window matches the website.
# Usage: ./dmg.sh [app] [output.dmg]   (run ./build.sh first)
# The Finder lays the window out, so macOS may ask once to let the terminal control it.
set -euo pipefail
cd "$(dirname "$0")"
APP=${1:-build/Palmpad.app}
VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
OUT=${2:-dist/Palmpad-$VERSION.dmg}
WORK=$(mktemp -d)
MOUNT=
trap '[ -n "$MOUNT" ] && hdiutil detach -quiet -force "$MOUNT"; rm -rf "$WORK"' EXIT

mkdir -p "$WORK/stage/.background" "$(dirname "$OUT")"
cp -R "$APP" "$WORK/stage/Palmpad.app"
ln -s /Applications "$WORK/stage/Applications"
cp assets/dmg-background.tiff "$WORK/stage/.background/background.tiff"
cp assets/AppIcon.icns "$WORK/stage/.VolumeIcon.icns"

hdiutil create -quiet -volname Palmpad -srcfolder "$WORK/stage" -fs HFS+ -format UDRW "$WORK/rw.dmg"
MOUNT=$(hdiutil attach -readwrite -noverify -noautoopen "$WORK/rw.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}')
xcrun SetFile -a C "$MOUNT"   # show the volume icon

# Icon positions match assets/make-dmg-background.swift.
osascript - "$(basename "$MOUNT")" >/dev/null <<'SCRIPT'
on run argv
  tell application "Finder"
    tell disk (item 1 of argv)
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set bounds of container window to {200, 120, 860, 572}
      set opts to the icon view options of container window
      set arrangement of opts to not arranged
      set icon size of opts to 104
      set text size of opts to 13
      set background picture of opts to file ".background:background.tiff"
      set position of item "Palmpad.app" of container window to {170, 205}
      set position of item "Applications" of container window to {490, 205}
      close
      open
      delay 2
      close
    end tell
  end tell
end run
SCRIPT
for i in {1..20}; do [ -s "$MOUNT/.DS_Store" ] && break; sleep 0.5; done
[ -s "$MOUNT/.DS_Store" ] || { echo "The Finder didn't save the window layout." >&2; exit 1; }
rm -rf "$MOUNT/.fseventsd"
sync
hdiutil detach -quiet "$MOUNT"
MOUNT=
rm -f "$OUT"
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -o "$OUT"
hdiutil verify -quiet "$OUT"
echo "Made $OUT"
