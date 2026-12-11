#!/usr/bin/env bash
# git delete-merged removes merged / ff / squash branches and keeps the rest.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/bin/git-delete-merged"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

cd "$WORKDIR"
git init -q -b main
git config user.email test@example.com
git config user.name test
commit() { echo "$1" >>"$1.txt"; git add "$1.txt"; git commit -q -m "$1"; }

commit base

git checkout -q -b merged-branch
commit merged
git checkout -q main
git merge -q --no-ff merged-branch -m "merge merged-branch"

git checkout -q -b ff-branch
commit ff
git checkout -q main
git merge -q --ff-only ff-branch

git checkout -q -b squash-branch
commit squash1
commit squash2
git checkout -q main
git merge -q --squash squash-branch
git commit -q -m "squash squash-branch"

git checkout -q -b unmerged-branch
commit unmerged
git checkout -q main

"$SCRIPT" -f

fail=0
for b in merged-branch ff-branch squash-branch; do
  if git rev-parse --verify -q "refs/heads/$b" >/dev/null; then
    echo "FAIL: $b should be deleted"
    fail=1
  fi
done
for b in main unmerged-branch; do
  if ! git rev-parse --verify -q "refs/heads/$b" >/dev/null; then
    echo "FAIL: $b should be kept"
    fail=1
  fi
done

# No main/master -> error.
git branch -q -m main other
if "$SCRIPT" -n 2>/dev/null; then
  echo "FAIL: expected error without main/master"
  fail=1
fi

[[ $fail -eq 0 ]] || exit 1
echo PASS
