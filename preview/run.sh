#!/bin/bash
# Temporary: draws the dashboard with made-up data into preview/out, from a patched copy, in an empty home folder.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD; copy=$(cd .. && pwd)/preview-copy
mkdir -p "$copy" preview/out
rsync -a --delete --exclude .git --exclude build --exclude preview --exclude .build ./ "$copy/"
cp preview/PreviewTests.swift "$copy/Tests/SidelongTests/"
cd "$copy"
[[ -d .build ]] || cp -Rc "$root/.build" .build 2>/dev/null || true
grep -rl 'private(set) var\|private(set) lazy' Sources | while read -r f; do sed -i '' 's/private(set) var/var/' "$f"; done
sed -i '' 's/for m in enabled { m.start() }//' Sources/Sidelong/App/ModuleRegistry.swift
sed -i '' 's/@State private var isOpen = false/@State private var isOpen = previewIsOpen/' Sources/Sidelong/Modules/AIUsage/AIUsageView.swift Sources/Sidelong/Modules/APICost/APICostView.swift
sed -i '' 's/@State private var open: Set<String> = \[\]/@State private var open = previewOpen/; s/@State private var showsMachines = false/@State private var showsMachines = previewIsOpen/' \
  Sources/Sidelong/Modules/AIUsage/UsageLimitsView.swift Sources/Sidelong/Modules/Runtimes/RuntimesView.swift
echo 'nonisolated(unsafe) var previewIsOpen = false; nonisolated(unsafe) var previewOpen: Set<String> = []' > Sources/Sidelong/Preview.swift
swift build --build-tests
home=$(mktemp -d)
CFFIXED_USER_HOME="$home" HOME="$home" PREVIEW_OUT="$root/preview/out" \
  xcrun xctest -XCTest SidelongTests.PreviewTests "$(swift build --show-bin-path)/SidelongPackageTests.xctest"
ls -la "$root/preview/out"
