#!/usr/bin/env bash
# Upload a release DMG and its appcast to the update service's R2 bucket.
# Usage: publish-update.sh [--dry-run] <dmg> <appcast.xml> | --check
#
# The DMG goes first and the appcast last, so the live appcast never names a file that is not there yet. The appcast names only the
# newest DMG. Each publish then deletes the DMGs of the three tags just past the newest KEEP.
# --dry-run prints the wrangler commands instead of running them. --check only confirms wrangler is logged in and the service answers, so
# `make release` can fail before anything is built. Needs `wrangler login` (or CLOUDFLARE_API_TOKEN).
set -euo pipefail

USAGE="usage: publish-update.sh [--dry-run] <dmg> <appcast.xml> | --check"
BUCKET=linkbar-updates
WORKER_DIR="$(cd "$(dirname "$0")/../updates-worker" && pwd)"
# The version updates-worker/package-lock.json pins: --check runs before the build is signed, so a floating wrangler
# could tamper with a release that would still sign.
WRANGLER="$WORKER_DIR/node_modules/.bin/wrangler"
if [[ "${1:-}" != --dry-run && ! -x "$WRANGLER" ]]; then
    echo "ERROR: wrangler is not installed; run 'npm ci --ignore-scripts' in updates-worker." >&2
    exit 1
fi
if [[ "${1:-}" == --check ]]; then
    # whoami exits 0 when logged out too, so its text is the signal.
    whoami=$(cd "$WORKER_DIR" && "$WRANGLER" whoami 2>&1 || true)
    if ! grep -q "You are logged in" <<< "$whoami"; then
        echo "ERROR: wrangler is not logged in; run 'updates-worker/node_modules/.bin/wrangler login' (or NO_PUBLISH=1 to release without uploading)." >&2
        exit 1
    fi
    # A deployed Worker answers 401 without a key. Anything else means the upload would go nowhere testers can reach.
    status=$(curl -s -o /dev/null -m 15 -w '%{http_code}' "${UPDATES_ORIGIN:?}/appcast.xml" || true)
    if [[ "$status" != 401 ]]; then
        echo "ERROR: $UPDATES_ORIGIN/appcast.xml answered '$status', expected 401; run 'make deploy-worker' (or NO_PUBLISH=1)." >&2
        exit 1
    fi
    exit 0
fi
DRY=0
if [[ "${1:-}" == --dry-run ]]; then DRY=1; shift; fi
DMG="${1:?$USAGE}"
APPCAST="${2:?$USAGE}"
[[ -f "$DMG" ]] || { echo "ERROR: $DMG not found" >&2; exit 1; }
[[ -f "$APPCAST" ]] || { echo "ERROR: $APPCAST not found" >&2; exit 1; }
DMG="$(cd "$(dirname "$DMG")" && pwd)/$(basename "$DMG")"
APPCAST="$(cd "$(dirname "$APPCAST")" && pwd)/$(basename "$APPCAST")"
NAME=$(basename "$DMG")
# A mismatched pair would publish an appcast pointing at a file that was never uploaded.
grep -qF "/download/$NAME\"" "$APPCAST" || { echo "ERROR: $APPCAST has no enclosure for download/$NAME" >&2; exit 1; }

run() {
    # </dev/null: run is called inside a `while read` loop, whose input wrangler must not consume.
    if (( DRY )); then printf '%q ' "$@"; echo; else (cd "$WORKER_DIR" && "$@" </dev/null); fi
}

run "$WRANGLER" r2 object put "$BUCKET/download/$NAME" --remote --file "$DMG" --content-type application/x-apple-diskimage
run "$WRANGLER" r2 object put "$BUCKET/appcast.xml" --remote --file "$APPCAST" --content-type application/xml

# wrangler cannot list a bucket, so the release tags name what was published. Deletes are idempotent; clearing three
# tags past the cut, rather than only the one that just fell out, also clears any left by an earlier failed prune.
KEEP=5
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
git -C "$REPO_DIR" tag -l 'v*' --sort=-v:refname | sed -n "$((KEEP + 1)),$((KEEP + 3))p" | while read -r tag; do
    run "$WRANGLER" r2 object delete "$BUCKET/download/LinkBar-${tag#v}.dmg" --remote
done
