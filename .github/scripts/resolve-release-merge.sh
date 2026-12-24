#!/usr/bin/env bash
set -euo pipefail

merge_sha=${1:?Merge SHA is required}
release=$(gh api --paginate "repos/${GITHUB_REPOSITORY}/commits/${merge_sha}/pulls" |
  jq -rs --arg repo "$GITHUB_REPOSITORY" --arg sha "$merge_sha" '
    [ .[][] | select(.merged_at != null and .base.ref == "main" and
      .head.repo.full_name == $repo and .merge_commit_sha == $sha and
      (.head.ref | startswith("release/"))) | [.head.ref, .head.sha] ] | unique |
    if length > 1 then error("Multiple associated release branches") else (.[0] // []) | @tsv end
  ')

if [[ -z "$release" ]]; then
  echo 'No associated same-repository release merge into main.'
  exit 0
fi

IFS=$'\t' read -r release_branch release_head <<< "$release"
if [[ ! "$release_head" =~ ^[0-9a-f]{40}$ ]]; then
  echo '::error::The merged release pull request has no valid head SHA.'
  exit 1
fi

if [[ ! "$release_branch" =~ ^release/((0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*))$ ]]; then
  echo "::error::Release branch '$release_branch' must use release/MAJOR.MINOR.PATCH."
  exit 1
fi

{
  echo "version=${BASH_REMATCH[1]}"
  echo "release_branch=$release_branch"
  echo "release_head=$release_head"
} >> "$GITHUB_OUTPUT"
