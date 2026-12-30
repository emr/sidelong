#!/bin/bash
# Has Apple check build/Sidelong.app ("notarize"), and staples its answer to the app, so macOS opens it without a warning on any
# Mac. The app must be signed with a Developer ID certificate (build.sh). Usually takes a few minutes.
# Usage: scripts/notarize.sh, with the App Store Connect API key either in the Keychain, where scripts/apple-signing.sh puts it,
# or in NOTARY_KEY, NOTARY_KEY_ID and NOTARY_ISSUER_ID.
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/Sidelong.app
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

LOGIN=(--keychain-profile sidelong-notary)
if [[ -n "${NOTARY_KEY:-}" ]]; then
  (umask 077; printf '%s\n' "$NOTARY_KEY" > "$tmp/key.p8")
  LOGIN=(--key "$tmp/key.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
fi

ditto -c -k --keepParent "$APP" "$tmp/Sidelong.zip"
# It can say "Invalid" and still end without an error, so the answer itself decides.
xcrun notarytool submit "$tmp/Sidelong.zip" "${LOGIN[@]}" --wait --timeout 2h --output-format json > "$tmp/answer.json" ||
  echo "notarytool ended with an error." >&2
cat "$tmp/answer.json"; echo
answer() { plutil -extract "$1" raw -o - "$tmp/answer.json" 2>/dev/null || true; }
id=$(answer id)
if [[ "$(answer status)" != Accepted ]]; then
  [[ -z "$id" ]] || xcrun notarytool log "$id" "${LOGIN[@]}" >&2 || true
  echo "Apple hasn't accepted the app. If it's still in progress, Apple is taking a closer look, which can take days for a new account." >&2
  exit 1
fi

xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
# What macOS will say when somebody opens a downloaded copy.
spctl --assess --type execute --verbose=2 "$APP"
