#!/bin/bash
# Every check a pull request must pass before it's merged. Run it on a Mac: GitHub doesn't build pull requests, because
# its Mac runners can take half an hour to start. Installs nothing.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -d Tests ]]; then swift test; fi
./build.sh

# The companions run on the PC, so here they're only checked for syntax.
PYTHONPYCACHEPREFIX=$(mktemp -d) python3 -m py_compile companions/linux/kvm-follow.py scripts/screenshots/demo_data.py
for f in companions/linux/*.sh; do sh -n "$f"; done
for f in build.sh scripts/*.sh scripts/screenshots/*.sh; do bash -n "$f"; done

echo "All checks passed for $(git rev-parse --short HEAD)$([[ -z "$(git status --porcelain)" ]] || echo " plus uncommitted changes")"
