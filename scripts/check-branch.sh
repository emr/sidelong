#!/bin/bash
# Checks a branch on this Mac as it would be in main: its latest pushed commit, merged with the latest main. It works in a copy of
# the repository of its own, ~/Library/Caches/sidelong-check/repo, which stays, so that the next check only builds what's new.
# It installs and opens nothing and touches no other copy. One runs at a time, the next one waits.
# Usage: scripts/check-branch.sh [--quick] <branch>. CLAUDE.md has the line that runs main's version of it from that copy.
set -euo pipefail

main() {
  [[ "$(uname)" == Darwin ]] || { echo "The app needs a Mac to be checked." >&2; exit 1; }
  local quick=
  if [[ "${1:-}" == --quick ]]; then quick=$1; shift; fi
  local branch=${1:?Which branch?} home=~/Library/Caches/sidelong-check
  mkdir -p "$home"

  # The lock is the open file, which everything started here has too, so it's gone when all of it has ended.
  exec 9>>"$home/lock"
  if ! lock -n; then
    echo "Waiting for the check of $(cat "$home/lock")."
    lock
  fi
  echo "$branch, since $(date +%H:%M)" > "$home/lock"

  [[ -d "$home/repo" ]] || git clone -q https://github.com/emr/sidelong.git "$home/repo"
  cd "$home/repo"
  rm -f .git/index.lock     # A git that was killed leaves it.
  # Another fetch must not take FETCH_HEAD from the line that runs this, nor move main in the middle of a check.
  git fetch -q --no-write-fetch-head origin "+refs/heads/main:refs/remotes/origin/main" "+refs/heads/$branch:refs/remotes/origin/$branch"
  local onto from files commit
  onto=$(git rev-parse origin/main) from=$(git rev-parse "origin/$branch")
  if ! files=$(git merge-tree --write-tree "$onto" "$from"); then
    echo "$files" | tail -n +2
    echo "Doesn't merge with main by itself. Merge main into $branch and push it." >&2; exit 1
  fi
  export GIT_AUTHOR_NAME=check GIT_AUTHOR_EMAIL=check@example.com GIT_COMMITTER_NAME=check GIT_COMMITTER_EMAIL=check@example.com
  commit=$(git commit-tree "$files" -p "$onto" -p "$from" -m "$branch in main")
  git checkout -q --force --detach "$commit"
  git clean -fdq
  echo "$branch at $(git log -1 --format='%h, %s' "$from")"
  echo "with main at $(git log -1 --format='%h, %s' "$onto")"

  local start=$SECONDS
  CHECK_BASE=$onto scripts/check.sh $quick
  echo "Took $(((SECONDS - start) / 60))m $(((SECONDS - start) % 60))s."
  if [[ -z "$quick" ]]; then echo "To merge what was checked: scripts/merge.sh $branch ${files:0:12} <file with the commit message>"; fi
}

lock() { python3 -c 'import fcntl, sys; fcntl.flock(9, fcntl.LOCK_EX | (fcntl.LOCK_NB if sys.argv[1:] else 0))' "$@" 2>/dev/null; }

main "$@"
