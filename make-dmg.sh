#!/bin/zsh
# Standard drag-to-Applications DMG: Papack.app left, Applications
# shortcut right, arrow background, fixed window size.
# Usage: ./make-dmg.sh [APP_PATH] [OUTPUT_DMG]
set -e
cd "$(dirname "$0")"
APP="${1:-/Applications/Papack.app}"
OUT="${2:-$HOME/Downloads/Papack.dmg}"
VOL="Papack Installer"
WORK="$(mktemp -d /tmp/papack-dmg.XXXXXX)"
DEV=""
# Detach by DEVICE, never by volume name: a same-named volume the
# user already had mounted must not be ejected, and after the
# rename below the mount no longer answers to $VOL anyway. DEV is
# cleared after a successful detach so the trap cannot detach a
# device node that has since been reused by something else.
trap '[ -n "$DEV" ] && hdiutil detach "$DEV" >/dev/null 2>&1; rm -rf "$WORK"' EXIT

STAGE="$WORK/stage"
mkdir -p "$STAGE/.background"
cp -R "$APP" "$STAGE/Papack.app"
ln -s /Applications "$STAGE/Applications"
cp Resources/dmg-background.png "$STAGE/.background/background.png"

RW="$WORK/rw.dmg"
hdiutil create -srcfolder "$STAGE" -volname "$VOL" -fs HFS+ \
  -format UDRW -ov "$RW" >/dev/null
ATTACH_OUT="$(hdiutil attach "$RW")"
DEV="$(printf '%s\n' "$ATTACH_OUT" | awk 'NR==1{print $1}')"
# Actual mount point from attach output: if a same-named volume
# was already mounted this one lands at "$VOL 1" etc.
MNT="$(printf '%s\n' "$ATTACH_OUT" | sed -n 's|.*\(/Volumes/.*\)|\1|p' | tail -n 1)"
[ -n "$DEV" ] && [ -n "$MNT" ] && [ -d "$MNT" ] || { echo "attach failed: $ATTACH_OUT" >&2; exit 1; }
VOLNAME="$(basename "$MNT")"

osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$VOLNAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 200, 860, 600}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set background picture of viewOptions to POSIX file "$MNT/.background/background.png"
    set position of item "Papack.app" of container window to {165, 190}
    set position of item "Applications" of container window to {495, 190}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT

diskutil rename "$MNT" Papack >/dev/null 2>&1 || true
sync
for i in 1 2 3 4 5; do
  if hdiutil detach "$DEV" >/dev/null 2>&1; then DEV=""; break; fi
  sleep 2
  if [ "$i" = 5 ]; then hdiutil detach -force "$DEV" >/dev/null && DEV=""; fi
done
[ -z "$DEV" ] || { echo "detach $DEV failed" >&2; exit 1; }
rm -f "$OUT"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
hdiutil verify "$OUT" >/dev/null
echo "DMG $OUT"
