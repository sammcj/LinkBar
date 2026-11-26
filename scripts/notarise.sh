#!/usr/bin/env bash
# Submit a file to Apple's notary service and staple the ticket.
# Usage: notarise.sh <file to submit> <path to staple>
#
# Required env (App Store Connect API key):
#   APPLE_API_ISSUER     Issuer ID
#   APPLE_API_KEY        Key ID
#   APPLE_API_KEY_PATH   Path to the .p8 key file, or empty to read it from the Keychain
#   KEYCHAIN_SERVICE     Keychain service holding api-key-file (base64), used when APPLE_API_KEY_PATH is empty
set -euo pipefail

SUBMIT="${1:?usage: notarise.sh <submit path> <staple path>}"
STAPLE="${2:?usage: notarise.sh <submit path> <staple path>}"
: "${APPLE_API_ISSUER:?not set; run make setup-release-keychain}"
: "${APPLE_API_KEY:?not set; run make setup-release-keychain}"
# notarytool's own error text, kept so a refusal can be shown below.
ERRORS=$(mktemp)
KEY_DIR=""
cleanup() {
    rm -f "$ERRORS"
    [[ -z $KEY_DIR ]] || { rm -f "$KEY_DIR/AuthKey.p8"; rmdir "$KEY_DIR"; }
}
trap cleanup EXIT
if [[ -n "${APPLE_API_KEY_PATH:-}" ]]; then
    KEY_PATH="${APPLE_API_KEY_PATH/#\~/$HOME}"
else
    : "${KEYCHAIN_SERVICE:?APPLE_API_KEY_PATH and KEYCHAIN_SERVICE not set}"
    # notarytool reads the key from a file. Only this user can read it, and it is removed however the script ends.
    KEY_DIR=$(mktemp -d)
    KEY_PATH="$KEY_DIR/AuthKey.p8"
    (umask 077 && security find-generic-password -s "$KEYCHAIN_SERVICE" -a api-key-file -w | base64 -d >"$KEY_PATH")
fi
[[ -s "$KEY_PATH" ]] || { echo "ERROR: API key file not found or empty at $KEY_PATH" >&2; exit 1; }

auth=(--issuer "$APPLE_API_ISSUER" --key-id "$APPLE_API_KEY" --key "$KEY_PATH")

echo "Submitting $SUBMIT for notarisation..."
# Captured even on a non-zero exit so the submission id and message are printed. The status field decides.
result=$(xcrun notarytool submit "$SUBMIT" "${auth[@]}" --wait --output-format json 2>"$ERRORS") || true
cat "$ERRORS" >&2
status=$(plutil -extract status raw -o - - <<<"$result" 2>/dev/null || echo unknown)
id=$(plutil -extract id raw -o - - <<<"$result" 2>/dev/null || echo unknown)
echo "Notarisation $id: $status"
if [[ "$status" != Accepted ]]; then
    echo "$result"
    [[ "$id" != unknown ]] && xcrun notarytool log "$id" "${auth[@]}" || true
    if grep -qi "agreement" "$ERRORS"; then
        echo "ERROR: Apple refused the request because a developer agreement is unsigned or has expired." >&2
        echo "  This is not the Xcode licence. The team's Account Holder accepts it at" >&2
        echo "  https://developer.apple.com/account, or under Agreements in App Store Connect." >&2
        echo "  Apple can take a few minutes to apply it. Nothing was notarised, so run 'make release' again." >&2
    fi
    exit 1
fi

xcrun stapler staple "$STAPLE"
