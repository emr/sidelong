#!/bin/bash
# Every check a branch must pass before it goes into main. Run it on a Mac: GitHub doesn't build branches, because its Mac
# runners can take half an hour to start. Installs nothing.
set -euo pipefail
cd "$(dirname "$0")/.."

swift test
# Again as the app is built for users: the compiler's optimization has broken what worked without it. In a folder of its own,
# because the app itself is built without -enable-testing.
swift test -c release -Xswiftc -enable-testing --scratch-path .build/optimized
UNIVERSAL=1 ./build.sh

# The agent for Linux and Windows. It doesn't need a Mac, but a branch that changes it does need Go.
if command -v go > /dev/null; then
  (cd agent && go vet ./... && GOOS=linux go vet ./... && GOOS=windows go vet ./... && go test ./... && ./build.sh)
elif ! git diff --quiet origin/main -- agent; then
  echo "This branch changes the agent. Install Go to check it: brew install go" >&2; exit 1
fi

# The companions run on the PC, and the picture scripts need extra packages, so here they're only checked for syntax.
PYTHONPYCACHEPREFIX=$(mktemp -d) python3 -m py_compile companions/linux/kvm-follow.py scripts/screenshots/demo_data.py \
  scripts/mockup/compose.py scripts/mockup/desk.py
for f in companions/linux/*.sh agent/*.sh; do sh -n "$f"; done
for f in build.sh scripts/*.sh scripts/screenshots/*.sh; do bash -n "$f"; done

# The picture script replaces these two lines. It only runs on GitHub, so nothing else tells here when one of them changes.
if ! grep -qF '{ try await PrivateRequest.get($0, headers: $1) }' Sources/Sidelong/Modules/Runtimes/ClaudeProjectsClient.swift ||
   ! grep -qxF '    private static func link(to monitor: String) throws -> DDCLink {' Sources/Sidelong/Modules/Displays/DDC.swift; then
  echo "scripts/screenshots/run.sh replaces a line that has changed or moved. Change it there too." >&2; exit 1
fi

echo "All checks passed for $(git rev-parse --short HEAD)$([[ -z "$(git status --porcelain)" ]] || echo " plus uncommitted changes")"
