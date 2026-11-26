#!/usr/bin/env bash
# Sign LinkBar.app inside-out: Sparkle's nested code, the embedded linkctl, then the app. Each item is signed on its
# own with the hardened runtime (except ad-hoc, see sign()). --deep is never used because it would apply one set of
# entitlements to every nested item.
#
# Required env:
#   APP         Bundle to sign
#   IDENTITY    codesign identity, or - for ad-hoc
#   BUNDLE_ID   The app's bundle identifier
# Optional env:
#   TIMESTAMP   release (secure timestamp, needed for notarisation) | none (default, offline builds)
set -euo pipefail

: "${APP:?}" "${IDENTITY:?}" "${BUNDLE_ID:?}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLI="$APP/Contents/Helpers/linkctl"

[[ -d "$APP" ]] || { echo "ERROR: $APP not found; run 'make app'" >&2; exit 1; }

case "${TIMESTAMP:-none}" in
    release) TS_FLAG=--timestamp ;;
    none) TS_FLAG=--timestamp=none ;;
    *) echo "ERROR: TIMESTAMP must be release or none" >&2; exit 1 ;;
esac

# The hardened runtime turns on library validation, which refuses an ad-hoc Sparkle.framework in an ad-hoc app (no
# Team ID on either side), so the app would not launch. Ad-hoc builds are never given to anyone, so they skip it.
sign() {
    local out status=0
    if [[ "$IDENTITY" == "-" ]]; then
        out=$(codesign --force --sign - "$TS_FLAG" "$@" 2>&1) || status=$?
    else
        out=$(codesign --force --sign "$IDENTITY" --options runtime "$TS_FLAG" "$@" 2>&1) || status=$?
    fi
    # Every build replaces an existing signature, so that note carries nothing.
    if [[ -n "$out" ]]; then
        grep -v ': replacing existing signature$' <<<"$out" >&2 || true
    fi
    return "$status"
}

for file in "$ROOT/scripts/linkctl.entitlements" "$ROOT/App/LinkBar.entitlements"; do
    plutil -lint -s "$file"
done

# Order and per-item flags follow Sparkle's sandboxing documentation. Downloader keeps its own entitlements.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
[[ -d "$SPARKLE" ]] || { echo "ERROR: Sparkle.framework missing from $APP" >&2; exit 1; }
V="$SPARKLE/Versions/B"
sign "$V/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$V/XPCServices/Downloader.xpc"
sign "$V/Autoupdate"
sign "$V/Updater.app"
sign "$SPARKLE"

sign --identifier "$BUNDLE_ID.linkctl" --entitlements "$ROOT/scripts/linkctl.entitlements" "$CLI"
sign --entitlements "$ROOT/App/LinkBar.entitlements" "$APP"

codesign --verify --deep --strict "$APP"
