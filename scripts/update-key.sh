#!/bin/bash
# Makes the key that signs updates. Run it once, on the Mac of the repository's owner: it needs `gh`, signed in to their
# account.
#
# The private half goes to your login Keychain (your backup) and to the secret SPARKLE_PRIVATE_KEY of the GitHub environment
# "release", and is never printed. The public half goes to Resources/update-key.txt: commit that. Running it again reuses the
# same key.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO=emr/sidelong
ACCOUNT=sidelong
PUBLIC_FILE=Resources/update-key.txt
fail() { echo "$1" >&2; exit 1; }

swift package resolve
KEYS=.build/artifacts/sparkle/Sparkle/bin/generate_keys

# Only tags v* may use the environment, and only after you approve the run. A repository secret could be read by a workflow on
# any branch.
USER_ID=$(gh api user --jq .id) || fail "Sign in first: gh auth login"
gh api -X PUT "repos/$REPO/environments/release" --silent --input - <<JSON || fail "This account can't change the settings of $REPO."
{"reviewers": [{"type": "User", "id": $USER_ID}], "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
POLICIES="repos/$REPO/environments/release/deployment-branch-policies"
rules() { gh api "$POLICIES" --jq '[.branch_policies[] | "\(.type) \(.name)"] | join(", ")'; }
[[ -n "$(rules)" ]] || gh api -X POST "$POLICIES" -f name='v*' -f type=tag --silent
[[ "$(rules)" == "tag v*" ]] || fail "The environment \"release\" should only allow the tag v*, but allows: $(rules)"

# Installed copies only accept the key they came with, so a new one would cut them off from updates.
if [[ -f "$PUBLIC_FILE" ]]; then
  PUBLIC=$("$KEYS" --account "$ACCOUNT" -p) || fail "This Mac doesn't have the key. docs/releasing.md says how to bring it over."
  [[ "$PUBLIC" == "$(cat "$PUBLIC_FILE")" ]] || fail "This Mac's key isn't the one in $PUBLIC_FILE: see docs/releasing.md."
else
  "$KEYS" --account "$ACCOUNT" >/dev/null || fail "Couldn't make the key. To see why: $KEYS --account $ACCOUNT"
  PUBLIC=$("$KEYS" --account "$ACCOUNT" -p) || fail "Couldn't read the key back from the Keychain."
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$KEYS" --account "$ACCOUNT" -x "$tmp/key" >/dev/null || fail "Couldn't read the private key from the Keychain."
gh secret set SPARKLE_PRIVATE_KEY --repo "$REPO" --env release < "$tmp/key"
echo "$PUBLIC" > "$PUBLIC_FILE"
echo "Done. Commit $PUBLIC_FILE."
