#!/bin/bash
# Puts a reviewed branch into main as one commit, if its files are exactly those that scripts/check-branch.sh checked. If main or
# the branch has moved since, it stops: check again, which only runs what those changes touch. Runs on any computer that may push.
# Usage: scripts/merge.sh <branch> <the files, as check-branch.sh names them> <file with the commit message>
set -euo pipefail
cd "$(dirname "$0")/.."
branch=${1:?Which branch?} checked=${2:?Which files were checked?} message=${3:?Which file has the commit message?}
if [[ ${#checked} -lt 12 ]]; then echo "The files are named by at least 12 characters." >&2; exit 1; fi
if [[ -z "$(head -1 "$message")" ]]; then echo "The first line of $message is empty." >&2; exit 1; fi

git fetch -q origin "+refs/heads/main:refs/remotes/origin/main" "+refs/heads/$branch:refs/remotes/origin/$branch"
files=$(git merge-tree --write-tree origin/main "origin/$branch") || { echo "Doesn't merge with main by itself. Merge main into $branch." >&2; exit 1; }
if [[ "$files" != "$checked"* ]]; then
  echo "Not what was checked: main is at $(git log -1 --format='%h, %s' origin/main), $branch at $(git log -1 --format='%h, %s' "origin/$branch"). Check again." >&2
  exit 1
fi
if [[ "$files" == "$(git rev-parse 'origin/main^{tree}')" ]]; then echo "$branch changes nothing in main." >&2; exit 1; fi

# main's commits have the repository's owner as their author, so it's the author of the last one.
export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL
GIT_AUTHOR_NAME=$(git log -1 --format=%an origin/main) GIT_AUTHOR_EMAIL=$(git log -1 --format=%ae origin/main)
commit=$(git commit-tree "$files" -p origin/main -F "$message")
# Not forced, so GitHub refuses it if main has moved in this second.
git push -q origin "$commit:refs/heads/main" || { echo "main has moved. Check again." >&2; exit 1; }
git --no-pager log -1 --format='In main: %h %s (%an)' "$commit"
