#!/usr/bin/env bash
# Interactively store LinkBar's build credentials in the login keychain, so nobody types `security` commands by hand.
# Enter keeps the value shown in [brackets]. Optional items accept "-" to clear.
# Run through `make setup-release-keychain`, which passes the service name in KEYCHAIN_SERVICE.
#
# COPY_FROM names another Keychain service that uses the same accounts, such as another app's release service. Its
# values are offered where this service has none. The Developer ID identity and the notarisation key belong to the
# team, so one set serves every app, and Apple offers a .p8 file for download only once.
set -euo pipefail

SERVICE="${KEYCHAIN_SERVICE:?run through make setup-release-keychain}"
COPY_FROM="${COPY_FROM:-}"

read_item() { security find-generic-password -s "$1" -a "$2" -w 2>/dev/null || true; }
get() { read_item "$SERVICE" "$1"; }

# The value Enter keeps: this service's, or else the one in COPY_FROM.
offered() {
    local value
    value=$(get "$1")
    [[ -n "$value" || -z "$COPY_FROM" ]] || value=$(read_item "$COPY_FROM" "$1")
    printf '%s' "$value"
}

# store <account> <value>
# The value goes to the tool's interactive mode on stdin, never on argv, where any local process can read it for the
# life of the call. That mode reads one command per line into a fixed buffer (4 KiB in Apple's source) and splits it
# on spaces and quotes, so the value must fit the line and hold no double quote, backslash or line break.
# Reading the item back catches a value the tool parsed differently.
store() {
    local account="$1" value="$2" line
    if [[ "$value" == *[\"\\$'\n'$'\r']* ]]; then
        echo "  $account holds a double quote, backslash or line break; not stored." >&2
        exit 1
    fi
    line="add-generic-password -s \"$SERVICE\" -a \"$account\" -w \"$value\""
    if (( ${#line} > 4000 )); then
        echo "  $account is too long for the keychain tool's stdin; not stored." >&2
        exit 1
    fi
    security delete-generic-password -s "$SERVICE" -a "$account" >/dev/null 2>&1 || true
    printf '%s\n' "$line" | security -i >/dev/null
    if [[ "$(get "$account")" != "$value" ]]; then
        echo "  $account did not read back as entered; check the $SERVICE items in Keychain Access." >&2
        exit 1
    fi
}

# prompt <account> <label> required|optional
prompt() {
    local account="$1" label="$2" need="$3" current value
    current=$(offered "$account")
    read -r -p "$label [${current:-none}]: " value
    value=${value:-$current}
    if [[ "$value" == "-" && "$need" == optional ]]; then
        security delete-generic-password -s "$SERVICE" -a "$account" >/dev/null 2>&1 || true
        echo "  cleared $account"
        return
    fi
    if [[ -z "$value" ]]; then
        if [[ "$need" == required ]]; then
            echo "  $account is required; nothing stored." >&2
            exit 1
        fi
        echo "  skipped $account"
        return
    fi
    store "$account" "$value"
    echo "  stored $account"
}

# Stores the .p8 file's contents (base64), so the file can be deleted afterwards.
prompt_key() {
    local account=api-key-file current shown=none value file
    current=$(offered "$account")
    # The key is a secret, so the prompt says only that there is one.
    [[ -z "$current" ]] || shown="stored in Keychain"
    read -r -p "App Store Connect API key (.p8), path to the file [$shown]: " value
    if [[ -z "$value" ]]; then
        if [[ -z "$current" ]]; then
            echo "  $account is required; nothing stored." >&2
            exit 1
        fi
        # A key already here is left alone: storing deletes the item first, and it may be the only copy.
        if [[ -n "$(get "$account")" ]]; then
            echo "  kept $account"
        else
            store "$account" "$current"
            echo "  copied $account from $COPY_FROM"
        fi
        return
    fi
    file="${value/#\~/$HOME}"
    if [[ ! -f "$file" ]]; then
        echo "  $value does not exist; $account not stored." >&2
        exit 1
    fi
    if [[ "$(head -n 1 "$file")" != "-----BEGIN PRIVATE KEY-----" ]]; then
        echo "  $value is not a .p8 private key; $account not stored." >&2
        exit 1
    fi
    store "$account" "$(base64 -i "$file")"
    echo "  stored $account (the file is no longer needed)"
}

if [[ ! -t 0 ]]; then
    echo "setup-release-keychain needs an interactive terminal: with no tty, read would store empty values." >&2
    exit 1
fi
echo "Store LinkBar build credentials in the macOS Keychain (service: $SERVICE)"
[[ -z "$COPY_FROM" ]] || echo "Values missing here are offered from: $COPY_FROM"
echo ""
echo "Available codesigning identities:"
security find-identity -v -p codesigning | sed 's/^/  /'
echo ""
prompt dev-signing-identity "Development signing identity (Apple Development, for local builds)" optional
prompt signing-identity "Developer ID Application signing identity" required
prompt api-issuer "App Store Connect API Issuer ID" required
prompt api-key "App Store Connect API Key ID" required
prompt_key
echo ""
echo "Done. 'make setup-signing' shows what each build will use."
