#!/bin/bash
# Puts a reviewed branch into main as one commit, if its files are exactly those that scripts/check-branch.sh checked. If main or
# the branch has moved since, it stops: check again, which only runs what those changes touch. Runs on any computer that may push.
# Usage: scripts/merge.sh <branch> <the files, as check-branch.sh names them> <file with the commit message>
set -euo pipefail
branch=${1:?Which branch?} checked=${2:?Which files were checked?} message=$(cat "${3:?Which file has the commit message?}")
cd "$(dirname "$0")/.."
if [[ ${#checked} -lt 12 ]]; then echo "The files are named by at least 12 characters." >&2; exit 1; fi
if [[ -z "${message%%$'\n'*}" ]]; then echo "The first line of $3 is empty." >&2; exit 1; fi

# Merging needs the history, which a copy in the cloud often doesn't have.
if [[ "$(git rev-parse --is-shallow-repository)" == true ]]; then git fetch -q --unshallow origin; fi
git fetch -q origin "+refs/heads/main:refs/remotes/origin/main" "+refs/heads/$branch:refs/remotes/origin/$branch"
# From here on only these two, whatever another fetch does to the names.
onto=$(git rev-parse origin/main) from=$(git rev-parse "origin/$branch")
files=$(git merge-tree --write-tree "$onto" "$from") || { echo "Doesn't merge with main by itself. Merge main into $branch." >&2; exit 1; }
if [[ "$files" != "$checked"* ]]; then
  echo "Not what was checked: main is at $(git log -1 --format='%h, %s' "$onto"), $branch at $(git log -1 --format='%h, %s' "$from"). Check again." >&2
  exit 1
fi
if [[ "$files" == "$(git rev-parse "$onto^{tree}")" ]]; then echo "$branch changes nothing in main." >&2; exit 1; fi

# The author is the repository's owner, as of main's last commit that no bot or agent wrote.
IFS=$'\t' read -r GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL < <(git log --format='%an%x09%ae' "$onto" | awk '!/\[bot\]|@anthropic\.com$/ && !n++')
export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL
commit=$(git commit-tree "$files" -p "$onto" -F - <<< "$message")
# Not forced, so GitHub refuses it if main has moved in this second.
git push -q origin "$commit:refs/heads/main" || { echo "Not pushed, for the reason above. If main has moved, check again." >&2; exit 1; }
git --no-pager log -1 --format='In main: %h %s (%an)' "$commit"
