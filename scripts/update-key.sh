#!/bin/bash
# Makes the key that signs updates. Run it once, on the Mac of whoever publishes releases: it needs `gh`, signed in to an
# account that may change this repository's secrets.
#
# The private half goes to your login Keychain (your backup) and to the GitHub secret SPARKLE_PRIVATE_KEY, and is never
# printed. The public half goes to Resources/update-key.txt: commit that. Running it again reuses the same key.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO=emr/sidelong
ACCOUNT=sidelong
gh secret list --repo "$REPO" >/dev/null || { echo "Sign in first: gh auth login" >&2; exit 1; }

swift package resolve
KEYS=.build/artifacts/sparkle/Sparkle/bin/generate_keys
"$KEYS" --account "$ACCOUNT" >/dev/null
PUBLIC=$("$KEYS" --account "$ACCOUNT" -p)
# Installed copies only accept the key they came with, so a new one would cut them off from updates.
if [[ -f Resources/update-key.txt && "$(cat Resources/update-key.txt)" != "$PUBLIC" ]]; then
  echo "This Mac's key isn't the one in Resources/update-key.txt. Nothing was changed: see docs/releasing.md." >&2; exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$KEYS" --account "$ACCOUNT" -x "$tmp/key" >/dev/null
gh secret set SPARKLE_PRIVATE_KEY --repo "$REPO" < "$tmp/key"
echo "$PUBLIC" > Resources/update-key.txt
echo "Done. Commit Resources/update-key.txt."
