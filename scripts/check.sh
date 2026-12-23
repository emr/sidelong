#!/bin/bash
# Every check a branch must pass before it goes into main. Run it on a Mac: GitHub doesn't build branches, because its Mac
# runners can take half an hour to start. Installs nothing.
set -euo pipefail
cd "$(dirname "$0")/.."

swift test
./build.sh

# The companions run on the PC, and the picture scripts need extra packages, so here they're only checked for syntax.
PYTHONPYCACHEPREFIX=$(mktemp -d) python3 -m py_compile companions/linux/kvm-follow.py scripts/screenshots/demo_data.py \
  scripts/mockup/compose.py scripts/mockup/desk.py
for f in companions/linux/*.sh; do sh -n "$f"; done
for f in build.sh scripts/*.sh scripts/screenshots/*.sh; do bash -n "$f"; done

echo "All checks passed for $(git rev-parse --short HEAD)$([[ -z "$(git status --porcelain)" ]] || echo " plus uncommitted changes")"
