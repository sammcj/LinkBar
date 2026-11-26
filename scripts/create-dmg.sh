#!/usr/bin/env bash
# Build and sign a DMG holding the app and a link to /Applications. The caller notarises it.
#
# Uses explicit hdiutil create, attach, copy and convert steps. `hdiutil create -srcfolder` can fail with
# "Operation not permitted" when TCC blocks its mount under /Volumes.
#
# Required env:
#   APP        Signed .app. For a release it is already notarised and stapled, so the copy inside opens offline.
#   DMG        Output path
#   IDENTITY   codesign identity, or - for ad-hoc
set -euo pipefail

: "${APP:?}" "${DMG:?}" "${IDENTITY:?}"
NAME="$(basename "$APP" .app)"

[[ -x "$APP/Contents/MacOS/$NAME" ]] || { echo "ERROR: $APP/Contents/MacOS/$NAME missing; run 'make app'" >&2; exit 1; }

mkdir -p "$(dirname "$DMG")"
rm -f "$DMG"

WORK=$(mktemp -d)
MOUNT="$WORK/mount"
mkdir -p "$MOUNT"
trap 'hdiutil detach "$MOUNT" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

SIZE_MB=$(($(du -sm "$APP" | cut -f1) + 20))
hdiutil create -quiet -volname "$NAME" -fs HFS+ -size "${SIZE_MB}m" -ov "$WORK/rw.dmg"
# -nobrowse keeps it out of Finder. -noautoopen stops a window opening.
hdiutil attach -quiet "$WORK/rw.dmg" -mountpoint "$MOUNT" -nobrowse -noverify -noautoopen
# ditto preserves signatures and extended attributes.
ditto "$APP" "$MOUNT/$NAME.app"
ln -s /Applications "$MOUNT/Applications"
hdiutil detach -quiet "$MOUNT"
# ULFO (lzfse) decompresses faster than UDBZ and every supported macOS reads it.
hdiutil convert -quiet "$WORK/rw.dmg" -format ULFO -ov -o "$DMG"

# A secure timestamp needs the network, and only a notarised build needs one.
if [[ "$IDENTITY" == "-" ]]; then TS_FLAG=--timestamp=none; else TS_FLAG=--timestamp; fi
codesign --force --sign "$IDENTITY" "$TS_FLAG" "$DMG"
echo "Built $DMG ($(du -h "$DMG" | cut -f1))"
