#!/usr/bin/env bash
# Merges a pull request, retrying while GitHub's write API fails
# (5xx errors, empty replies) even though reads work.
#
#   tools/gh-merge-retry.sh <pr-number> <head-sha> [tries] [seconds-between]
#
# Merges only if the PR's head is still <head-sha> (a merge commit, not a
# squash). Stops early if the PR is already merged or the head has moved.
# Prints the merge commit and the remote develop hash.
set -u
pr=${1:?usage: $0 <pr-number> <head-sha> [tries] [seconds]}
sha=${2:?usage: $0 <pr-number> <head-sha> [tries] [seconds]}
tries=${3:-15}
wait=${4:-60}
repo=$(gh repo view --json nameWithOwner -q .nameWithOwner) || exit 1

for i in $(seq 1 "$tries"); do
  state=$(gh api "repos/$repo/pulls/$pr" -q '"\(.merged) \(.head.sha) \(.state)"' 2>/dev/null)
  if [ -n "$state" ]; then
    set -- $state
    if [ "$1" = "true" ]; then break; fi
    if [ "$2" != "$sha" ]; then echo "head moved to $2; not merging" >&2; exit 2; fi
    if [ "$3" != "open" ]; then echo "PR is $3; not merging" >&2; exit 2; fi
    gh api -X PUT "repos/$repo/pulls/$pr/merge" -f merge_method=merge -f sha="$sha" >/dev/null 2>&1
    [ "$(gh api "repos/$repo/pulls/$pr" -q .merged 2>/dev/null)" = "true" ] && break
  fi
  echo "try $i/$tries failed; retrying in ${wait}s" >&2
  [ "$i" -lt "$tries" ] && sleep "$wait"
done

merged=$(gh api "repos/$repo/pulls/$pr" -q '"\(.merged) \(.merge_commit_sha) \(.base.ref)"' 2>/dev/null)
set -- $merged
if [ "${1:-}" != "true" ]; then echo "PR #$pr not merged after $tries tries" >&2; exit 1; fi
echo "PR #$pr merged: $2"
git ls-remote --heads origin "$3"
