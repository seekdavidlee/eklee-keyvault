#!/usr/bin/env bash
set -euo pipefail

package_owner="${GITHUB_REPOSITORY%%/*}"
package_name="${GITHUB_REPOSITORY#*/}"
package_name="${package_name,,}"
image_tag=$(REF_NAME="${BRANCH_NAME:?Branch name is required}" bash .github/scripts/resolve-image-tag.sh)
if [[ ! "${BRANCH_SHA:-}" =~ ^[0-9a-f]{40}$ ]]; then
  echo '::error::Cleanup requires the merged branch head SHA.'
  exit 1
fi

owner_type=$(gh api "/users/${package_owner}" --jq '.type')
if [[ "$owner_type" == Organization ]]; then
  versions_endpoint="/orgs/${package_owner}/packages/container/${package_name}/versions"
  delete_endpoint="$versions_endpoint"
else
  versions_endpoint="/users/${package_owner}/packages/container/${package_name}/versions"
  delete_endpoint="/user/packages/container/${package_name}/versions"
fi

# The package API deletes an entire manifest, not just the selected branch tag.
version_ids=$(IMAGE_TAG="$image_tag" SHA_TAG="sha-$BRANCH_SHA" gh api --paginate "${versions_endpoint}?per_page=100" --jq '
  .[] | select((.metadata.container.tags // []) | index(env.IMAGE_TAG) and index(env.SHA_TAG)) |
  select(all(.metadata.container.tags[]; . == env.IMAGE_TAG or . == env.SHA_TAG)) | .id
')

if [[ -z "$version_ids" ]]; then
  echo "GHCR tag '$image_tag' is absent or shares a protected package version."
  exit 0
fi

while IFS= read -r version_id; do
  gh api --method DELETE --silent "${delete_endpoint}/${version_id}"
  echo "Deleted GHCR image tag '$image_tag' (package version ${version_id})."
done <<< "$version_ids"
