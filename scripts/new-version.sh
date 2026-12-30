#!/bin/bash
# Prepares a version: writes VERSION, and moves what's in changes/ to a new section of CHANGELOG.md, which becomes the release
# notes, so read it afterwards: order it and merge what belongs together.
# Usage: scripts/new-version.sh X.Y.Z
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?Which version?}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Versions look like 1.2.3." >&2; exit 1; }
old=$(cat VERSION)
if [[ "$(printf '%s\n' "$old" "$version" | sort -V | tail -1)" == "$old" ]]; then echo "$version isn't higher than $old." >&2; exit 1; fi
notes=(changes/*.md)
[[ -e "${notes[0]}" ]] || { echo "changes/ is empty: nothing to release." >&2; exit 1; }
if grep -q '^## Unreleased' CHANGELOG.md; then echo "Move what's under Unreleased in CHANGELOG.md to files in changes/ first." >&2; exit 1; fi

echo "$version" > VERSION
new=$(mktemp)
{
  sed '/^## /,$d' CHANGELOG.md
  echo "## $version"; echo
  # Each file without empty lines at its end.
  for note in "${notes[@]}"; do printf '%s\n' "$(cat "$note")"; done
  echo
  sed -n '/^## /,$p' CHANGELOG.md
} > "$new"
cat "$new" > CHANGELOG.md
rm "$new" "${notes[@]}"
echo "Sidelong $version: now read its section in CHANGELOG.md."
