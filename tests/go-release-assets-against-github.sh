#!/usr/bin/env bash
# Checks the release go-release-assets.yml published for tests/fixtures/go on
# a scratch tag at this run's commit: both archives and checksums.txt, the tag
# at the commit, Latest left where it was, and the version the binary prints.
# fixtures.yml runs it on a branch push, with GH_TOKEN granted contents: write.
# The release and its tag are deleted on exit.
set -euo pipefail

: "${TAG:?names the scratch tag the call published}"
: "${RESULT:?names how the call ended}"
api="repos/${GITHUB_REPOSITORY}"
version=${TAG##*/}
work=$(mktemp -d)

cleanup() {
  local id
  gh api --paginate "${api}/releases" --jq ".[] | select(.tag_name == \"${TAG}\") | .id" \
    | while read -r id; do
      gh api --method DELETE "${api}/releases/${id}" || true
    done
  git push --quiet origin --delete "refs/tags/${TAG}" 2>/dev/null || true
}
trap cleanup EXIT

# Usage: expect <what is checked> <actual> <expected>
expect() {
  if [ "$2" != "$3" ]; then
    echo "::error::$1 is '$2', where '$3' was expected"
    exit 1
  fi
  echo "ok: $1 is '$3'"
}

if [ "$RESULT" != success ]; then
  echo "::error::the go-release-assets.yml call ended ${RESULT}"
  exit 1
fi

# The publish step leaves the release to a later push that changed a workflow
# file, as a second push to this branch can.
if ! release=$(gh api "${api}/releases/tags/$(jq -rn --arg tag "$TAG" '$tag | @uri')"); then
  tip=$(git ls-remote origin "$GITHUB_REF" | cut -f1)
  if [ "$tip" != "$GITHUB_SHA" ]; then
    echo "::notice::${GITHUB_REF} moved to ${tip}, so this run's call left the release to that push"
    exit 0
  fi
  echo "::error::GitHub holds no release for ${TAG}"
  exit 1
fi

expect "the release's assets" "$(jq -r '[.assets[].name] | sort | join(" ")' <<<"$release")" \
  "checksums.txt fixture_${version#v}_darwin_arm64.tar.gz fixture_${version#v}_linux_amd64.tar.gz"
expect "the release's draft flag" "$(jq -r .draft <<<"$release")" false
expect "the commit ${TAG} names" "$(git ls-remote origin "refs/tags/${TAG}" | cut -f1)" "$GITHUB_SHA"
if [ "$(gh api "${api}/releases/latest" --jq .tag_name)" = "$TAG" ]; then
  echo "::error::${TAG} is marked Latest, though the call passed latest: false"
  exit 1
fi
echo "ok: ${TAG} is not marked Latest"

while IFS=$'\t' read -r id name; do
  gh api -H 'Accept: application/octet-stream' "${api}/releases/assets/${id}" >"${work}/${name}"
done < <(jq -r '.assets[] | [.id, .name] | @tsv' <<<"$release")
(cd "$work" && sha256sum -c checksums.txt)
tar -xzf "${work}/fixture_${version#v}_linux_amd64.tar.gz" -C "$work"
expect "the version the linux/amd64 binary prints" "$("${work}/fixture")" "$version"
