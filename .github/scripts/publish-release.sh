#!/usr/bin/env bash
set -euo pipefail

fail() {
  echo "::error::$*" >&2
  exit 1
}

repository=${GITHUB_REPOSITORY,,}
image="ghcr.io/$repository"
digest=$(jq -ser --arg image "$image" --arg version "$VERSION" --arg sha "$MERGE_SHA" \
  --arg run_id "$CI_RUN_ID" --arg attempt "$CI_RUN_ATTEMPT" '
    if length != 1 then error("Expected one validated image record") else .[0] end |
    select(.version == $version and .sha == $sha and .run_id == $run_id and .attempt == $attempt) |
    .image | select(startswith($image + "@")) | split("@")[1:] |
    select(length == 1) | .[0] | select(test("^sha256:[a-f0-9]{64}$"))
  ' "${1:?Validated image record is required}") || fail "No matching validated image for this CI attempt."

git merge-base --is-ancestor "$MERGE_SHA" origin/main ||
  fail "Release merge commit '$MERGE_SHA' is not reachable from origin/main."

tag_exists=false
if git ls-remote --exit-code --tags origin "refs/tags/$VERSION" >/dev/null; then
  tag_exists=true
  git fetch --no-tags origin "refs/tags/$VERSION:refs/tags/$VERSION"
  tag_commit=$(git rev-parse "refs/tags/$VERSION^{commit}")
  [[ "$tag_commit" == "$MERGE_SHA" ]] ||
    fail "Existing Git tag '$VERSION' identifies '$tag_commit', not '$MERGE_SHA'."
elif [[ $? != 2 ]]; then
  fail "Could not check the existing Git tag '$VERSION'."
fi

work_dir=$(mktemp -d)
trap 'rm -f -- "$work_dir/release.json" "$work_dir/source.json" "$work_dir/tag.json"; rmdir -- "$work_dir"' EXIT

release_status=$(curl --silent --show-error --output "$work_dir/release.json" --write-out '%{http_code}' \
  --header "Authorization: Bearer $GH_TOKEN" --header 'Accept: application/vnd.github+json' \
  "$GITHUB_API_URL/repos/$GITHUB_REPOSITORY/releases/tags/$VERSION")
case "$release_status" in
  200)
    release_target=$(jq -er .target_commitish "$work_dir/release.json")
    [[ "$release_target" == "$MERGE_SHA" ]] ||
      fail "Existing GitHub Release '$VERSION' identifies '$release_target', not '$MERGE_SHA'."
    ;;
  404) ;;
  *) fail "GitHub Release lookup failed (HTTP $release_status)." ;;
esac

token=$(curl --fail --silent --show-error --user "$GITHUB_ACTOR:$GH_TOKEN" \
  --get --data-urlencode 'service=ghcr.io' --data-urlencode "scope=repository:$repository:pull,push" \
  'https://ghcr.io/token' | jq -er .token)
echo "::add-mask::$token"
manifest_url="https://ghcr.io/v2/$repository/manifests"
accept='application/vnd.oci.image.manifest.v1+json, application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json'

get_manifest() {
  curl --silent --show-error --output "$2" --write-out '%{http_code}' \
    --header "Authorization: Bearer $token" --header "Accept: $accept" "$manifest_url/$1"
}

verify_manifest() {
  local checksum
  checksum=$(sha256sum < "$1")
  [[ "sha256:${checksum%% *}" == "$digest" ]] || fail "$2 does not match the validated digest '$digest'."
}

status=$(get_manifest "$digest" "$work_dir/source.json")
[[ "$status" == 200 ]] || fail "Validated digest '$digest' is unavailable in GHCR (HTTP $status)."
verify_manifest "$work_dir/source.json" "The source manifest"
media_type=$(jq -er '.mediaType | select(type == "string")' "$work_dir/source.json")
case "$media_type" in
  application/vnd.oci.image.manifest.v1+json|application/vnd.oci.image.index.v1+json|\
  application/vnd.docker.distribution.manifest.v2+json|application/vnd.docker.distribution.manifest.list.v2+json) ;;
  *) fail "Unexpected manifest media type '$media_type'." ;;
esac

image_status=$(get_manifest "$VERSION" "$work_dir/tag.json")
case "$image_status" in
  200) verify_manifest "$work_dir/tag.json" "Existing GHCR tag '$VERSION'" ;;
  404)
    jq -e 'any(.errors[]; .code == "MANIFEST_UNKNOWN")' "$work_dir/tag.json" >/dev/null ||
      fail "GHCR did not confirm that tag '$VERSION' is absent."
    ;;
  *) fail "GHCR tag lookup failed (HTTP $image_status)." ;;
esac

if [[ "$tag_exists" == false && ( "$release_status" == 200 || "$image_status" == 200 ) ]]; then
  fail "Release artifacts exist for '$VERSION' without its Git tag."
fi
if [[ "$release_status" == 200 && "$image_status" == 404 ]]; then
  fail "GitHub Release '$VERSION' exists but its semantic GHCR tag is missing. Cannot verify its original digest."
fi

if [[ "$tag_exists" == false ]]; then
  git -c user.name='github-actions[bot]' \
    -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    tag --annotate "$VERSION" "$MERGE_SHA" --message "Release $VERSION"
  git push origin "refs/tags/$VERSION"
fi

if [[ "$image_status" == 404 ]]; then
  # PUT the original manifest bytes; reserializing or wrapping it changes the digest.
  status=$(curl --silent --show-error --output "$work_dir/tag.json" --write-out '%{http_code}' \
    --request PUT --header "Authorization: Bearer $token" --header "Content-Type: $media_type" \
    --data-binary "@$work_dir/source.json" "$manifest_url/$VERSION")
  [[ "$status" == 201 ]] || fail "GHCR manifest publication failed (HTTP $status)."
  status=$(get_manifest "$VERSION" "$work_dir/tag.json")
  [[ "$status" == 200 ]] || fail "Could not read the published GHCR tag (HTTP $status)."
  verify_manifest "$work_dir/tag.json" "Published GHCR tag '$VERSION'"
fi

if [[ "$release_status" == 404 ]]; then
  gh release create "$VERSION" --verify-tag --target "$MERGE_SHA" --title "$VERSION" --generate-notes
fi
echo "Published release $VERSION: $image@$digest"
