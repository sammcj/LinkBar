#!/usr/bin/env bash
# Generate the EdDSA-signed Sparkle appcast for a release DMG.
# Usage: appcast.sh <dmg> <output appcast.xml>
#
# The private key is the login keychain item Sparkle's generate_keys created under SPARKLE_ACCOUNT. The account is
# explicit because Sparkle's default one is shared with other projects.
#
# Required env:
#   GENERATE_APPCAST     Path to Sparkle's generate_appcast
#   SPARKLE_ACCOUNT      Keychain account of this project's update key
#   DOWNLOAD_URL_PREFIX  URL the DMG is downloaded from, ending in /
set -euo pipefail

DMG="${1:?usage: appcast.sh <dmg> <appcast.xml>}"
OUT="${2:?usage: appcast.sh <dmg> <appcast.xml>}"
: "${GENERATE_APPCAST:?}" "${SPARKLE_ACCOUNT:?}" "${DOWNLOAD_URL_PREFIX:?}"
[[ -f "$DMG" ]] || { echo "ERROR: $DMG not found" >&2; exit 1; }
[[ -x "$GENERATE_APPCAST" ]] || { echo "ERROR: generate_appcast not found at $GENERATE_APPCAST" >&2; exit 1; }

# generate_appcast treats every archive in its directory as an update, so it gets a directory holding only this
# DMG. The feed then names only the newest release.
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp "$DMG" "$STAGE/"

"$GENERATE_APPCAST" --account "$SPARKLE_ACCOUNT" --download-url-prefix "$DOWNLOAD_URL_PREFIX" \
    -o "$STAGE/appcast.xml" "$STAGE"

# The DMG's enclosure must be signed.
enclosure=$(grep -F "$(basename "$DMG")" "$STAGE/appcast.xml" || true)
grep -q 'sparkle:edSignature=' <<<"$enclosure" \
    || { echo "ERROR: appcast enclosure for $(basename "$DMG") has no EdDSA signature" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"
cp "$STAGE/appcast.xml" "$OUT"
echo "Appcast: $OUT"
