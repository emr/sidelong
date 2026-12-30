#!/bin/bash
# Every check a change must pass before it goes into main. It runs on a Mac of yours, because GitHub's can take half an hour to
# start, and installs and opens nothing. scripts/check-branch.sh runs it for a branch as it would be in main.
#   scripts/check.sh           everything. What passed before with the same files and the same tools isn't run again
#   scripts/check.sh --quick   for unfinished work: without the tests with optimization and the app
# Without a Mac it checks what doesn't need one. The whole output of each part is in build/check.
set -euo pipefail
cd "$(dirname "$0")/.."

quick=
if [[ "${1:-}" == --quick ]]; then quick=yes; fi
mac=
if [[ "$(uname)" == Darwin ]]; then mac=yes; fi
logs=build/check
rm -rf "$logs"
mkdir -p "$logs"

# The parts. Each runs in a shell of its own that ends at the first error.

# The tests share their settings on disk, so only one of the two runs at a time.
alone() {
  until mkdir "$logs/testing" 2>/dev/null; do sleep 0.2; done
  local result=0
  "$@" || result=$?
  rmdir "$logs/testing"
  return $result
}

tests() {
  swift build --build-tests
  alone swift test --skip-build
}

# Again as the app is built for users: the compiler's optimization has broken what worked without it. In a folder of its own,
# because the app itself is built without -enable-testing.
optimized() {
  local how=(-c release -Xswiftc -enable-testing --scratch-path .build/optimized)
  swift build --build-tests "${how[@]}"
  alone swift test --skip-build "${how[@]}"
}

app() { SCRATCH=.build/app UNIVERSAL=1 ./build.sh; }

# For Linux and Windows. It doesn't need a Mac.
agent() {
  cd agent
  go vet ./...
  GOOS=linux go vet ./...
  GOOS=windows go vet ./...
  go test ./...
  ./build.sh
}

scripts() {
  # The companions run on the PC, and the picture scripts need extra packages, so here they're only checked for syntax.
  PYTHONPYCACHEPREFIX=$(mktemp -d) python3 -m py_compile companions/linux/kvm-follow.py scripts/screenshots/demo_data.py \
    scripts/mockup/compose.py scripts/mockup/desk.py
  for f in companions/linux/*.sh agent/*.sh; do sh -n "$f"; done
  for f in build.sh scripts/*.sh scripts/screenshots/*.sh; do bash -n "$f"; done

  # The picture script replaces these two lines. It only runs on GitHub, so nothing else tells here when one of them changes.
  if ! grep -qF '{ try await PrivateRequest.get($0, headers: $1) }' Sources/Sidelong/Core/ClaudeProjectsService.swift ||
     ! grep -qxF '    private static func link(to monitor: String) throws -> DDCLink {' Sources/Sidelong/Modules/Displays/DDC.swift; then
    echo "error: scripts/screenshots/run.sh replaces a line that has changed or moved. Change it there too."; exit 1
  fi
  # Branches that all write to the same lines of CHANGELOG.md get in each other's way.
  if grep -q '^## Unreleased' CHANGELOG.md; then
    echo "error: what's new goes in a file of its own in changes/, not in CHANGELOG.md. scripts/new-version.sh puts it there."; exit 1
  fi
}

# Nothing personal goes into this repository, which is public. This finds what has a fixed form, and the names of this account and
# this Mac. A reviewer looks for the rest. The names and addresses left out are made up.
personal() {
  local found
  found=$({
    git grep -nIoE '(/Users/|/home/|\\Users\\)[A-Za-z0-9._-]+' | grep -vE '[/\\](me|sam|anna|ben)$'
    git grep -nIoE '[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[a-z]{2,}' | grep -vE '@(example\.(com|org)|users\.noreply\.github\.com)$'
    git grep -nIowE '([0-9]{1,3}\.){3}[0-9]{1,3}' -- . ':!*.sum' ':!*go.mod' |
      grep -vE ':(0\.0\.0\.0|127\.0\.0\.1|192\.0\.2\.[0-9]+|192\.168\.1\.(20|50))$'
    git grep -nIowiE '([0-9a-f]{2}:){5}[0-9a-f]{2}'
    if [[ -n "$mac" ]] && git rev-parse -q --verify origin/main > /dev/null; then
      # Only in new lines: somebody's name can be a word that was there before.
      { id -un; id -F; scutil --get ComputerName; hostname -s; } | grep -vxE '.{0,3}|root|admin|runner' > "$logs/names"
      git diff origin/main -- . | grep -E '^\+' | grep -nwFf "$logs/names"
    fi
  } || true)
  if [[ -n "$found" ]]; then
    echo "error: this looks personal. Replace it with something made up:"; echo "$found"; exit 1
  fi
}

# What passed is remembered by its files and tools, for all copies of the repository on this computer.
if [[ -n "$mac" ]]; then passed=~/Library/Caches/sidelong-check/passed; else passed=~/.cache/sidelong-check/passed; fi
mkdir -p "$passed"
commit=$(git rev-parse HEAD)
changes() { git status --porcelain; }
clean=
if [[ -z "$(changes)" ]]; then clean=yes; fi
# None of the app's build and tests reads these. Two tests do read files of agent/ and .github/ISSUE_TEMPLATE.
not_app='^(docs|changes|companions|examples|scripts/(mockup|screenshots)|\.github/workflows)/|^[^/]*\.md$'

names=() pids=() keys=()
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
start() { # <part> <the version of its tools> <its files, as arguments of grep>...
  local name=$1 tools=$2 key
  shift 2
  key="$passed/$name-$({ echo "$tools"; git ls-tree -r HEAD | sed $'s/^\\([^\t]*\\)\t\\(.*\\)/\\2\t\\1/' | grep -E "$@"; } | git hash-object --stdin)"
  if [[ -n "$clean" && -e "$key" ]]; then echo "✓ $name (passed before with the same files)"; return; fi
  ( set -e; "$name" ) > "$logs/$name.log" 2>&1 &
  names+=("$name") pids+=($!) keys+=("$key")
}

if [[ -n "$mac" ]]; then
  swift=$(swift --version 2>/dev/null; sw_vers)
  start tests "$swift" -v "$not_app"
  if [[ -z "$quick" ]]; then
    start optimized "$swift" -v "$not_app"
    start app "$swift" -v "$not_app"
  fi
fi
if command -v go > /dev/null; then
  start agent "$(go version)" '^(agent/|VERSION|scripts/check\.sh)'
elif ! git diff --quiet origin/main -- agent; then
  echo "This branch changes the agent. Install Go to check it: brew install go" >&2; exit 1
fi
# These two take a second, so they always run.
start scripts "$(date)$RANDOM" ''
start personal "$(date)$RANDOM" ''

failed=
for i in ${pids[@]+"${!pids[@]}"}; do
  name=${names[i]} log="$logs/${names[i]}.log"
  if wait "${pids[i]}"; then
    count=$(grep -Eo 'Executed [0-9]+ tests' "$log" | tail -1 || true)
    echo "✓ $name${count:+ ($count)}"
    # Warnings in this repository's own files, which a build only tells when it compiles them.
    grep -E "^$PWD/(Sources|Tests)/.*warning:" "$log" | sort -u | sed "s|^$PWD/|  |" || true
    if [[ -n "$clean" && -z "$(changes)" && "$(git rev-parse HEAD)" == "$commit" ]]; then touch "${keys[i]}"; fi
  else
    failed=yes
    echo "✗ $name. The whole output is in $PWD/$log"
    # Of a long output only the errors.
    if [[ $(wc -l < "$log") -gt 40 ]]; then
      { grep -E 'error:|Fatal error|unexpected signal|^ *--- FAIL|^FAIL' "$log" || tail -40 "$log"; } | awk '!seen[$0]++' | head -60
    else
      cat "$log"
    fi
  fi
done
if [[ -n "$failed" ]]; then echo "Checks failed for $(git rev-parse --short HEAD)."; exit 1; fi

what="$(git rev-parse --short HEAD)$([[ -n "$clean" ]] || echo " plus uncommitted changes")"
if [[ -z "$mac" ]]; then
  echo "Passed for $what, but the app wasn't built or tested: that needs a Mac."
elif [[ -n "$quick" ]]; then
  echo "Quick checks passed for $what. Before it goes into main it needs all of them."
else
  echo "All checks passed for $what"
fi
