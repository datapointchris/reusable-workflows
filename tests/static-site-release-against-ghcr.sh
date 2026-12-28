#!/usr/bin/env bash
# Checks what static-site-release.yml published for tests/fixtures/docs on a
# scratch tag at this run's commit: the tag at the commit, the manifests'
# version tag at the pushed digest, and the image serving the site under its
# prefix, read-only as its uid with every capability dropped. A second call
# released the same commit again, as a re-run does, and must name the same
# release. fixtures.yml runs it on a branch push, with GH_TOKEN granted
# contents: write and packages: read. Every tag under the calls' tag prefix is
# deleted on exit, so a call that failed after tagging leaves none either.
set -euo pipefail

: "${TAG_PREFIX:?names the scratch prefix the call tagged under}"
api="repos/${GITHUB_REPOSITORY}"
container=static-site-release-fixture

cleanup() {
  local ref
  docker rm -f "$container" >/dev/null 2>&1 || true
  gh api "${api}/git/matching-refs/tags/${TAG_PREFIX}" --jq '.[].ref' 2>/dev/null \
    | while read -r ref; do
      gh api --method DELETE "${api}/git/${ref}" >/dev/null || true
    done
}
trap cleanup EXIT

: "${RESULT:?names how the call ended}"
: "${TAG:?names the scratch tag the call cut}"
: "${VERSION:?names the version the call released}"
: "${IMAGE:?names the pushed image by digest}"
: "${MANIFESTS:?names the pushed manifests by digest}"
: "${PREFIX:?names the path the site is served under}"
: "${RUN_AS_USER:?names the uid the image runs as}"

# Usage: expect <what is checked> <actual> <expected>
expect() {
  if [ "$2" != "$3" ]; then
    echo "::error::$1 is '$2', where '$3' was expected"
    exit 1
  fi
  echo "ok: $1 is '$3'"
}

if [ "$RESULT" != success ]; then
  echo "::error::the static-site-release.yml call ended ${RESULT}"
  exit 1
fi
expect "the second call's result" "${AGAIN_RESULT:-}" success
expect "the second call's tag" "${AGAIN_TAG:-}" "$TAG"
expect "the second call's image" "${AGAIN_IMAGE:-}" "$IMAGE"
expect "the second call's manifests" "${AGAIN_MANIFESTS:-}" "$MANIFESTS"

tagged=$(gh api "${api}/git/ref/tags/${TAG}" --jq .object.sha)
expect "the commit ${TAG} names" "$tagged" "$GITHUB_SHA"

# The registry's own answer for the version tag, read with a pull token for
# the manifests repository.
repository=${MANIFESTS%@*}
repository=${repository#ghcr.io/}
token=$(curl -fsS -u "${GITHUB_ACTOR}:${GH_TOKEN}" \
  "https://ghcr.io/token?scope=repository:${repository}:pull" | jq -r .token)
echo "::add-mask::$token"
digest=$(curl -fsS -o /dev/null -D - -H "Authorization: Bearer ${token}" \
  -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
  "https://ghcr.io/v2/${repository}/manifests/${VERSION}" \
  | tr -d '\r' | awk -F': ' 'tolower($1) == "docker-content-digest" { print $2 }')
expect "the manifests tag ${VERSION}" "$digest" "${MANIFESTS##*@}"

docker login ghcr.io --username "$GITHUB_ACTOR" --password-stdin <<<"$GH_TOKEN" >/dev/null
docker run --detach --name "$container" --user "${RUN_AS_USER}:${RUN_AS_USER}" --read-only \
  --tmpfs "/data:uid=${RUN_AS_USER}" --tmpfs "/config:uid=${RUN_AS_USER}" --cap-drop ALL \
  --publish 127.0.0.1:8080:8080 "$IMAGE" >/dev/null
for _ in $(seq 30); do
  curl -fsS -o /dev/null http://127.0.0.1:8080/health 2>/dev/null && break
  sleep 1
done
expect "/health" "$(curl -sS http://127.0.0.1:8080/health)" ok
expect "the image's user" "$(docker inspect --format '{{.Config.User}}' "$IMAGE")" "${RUN_AS_USER}:${RUN_AS_USER}"

site="http://127.0.0.1:8080${PREFIX}"
expect "the status of ${PREFIX}" "$(curl -sS -o /dev/null -w '%{http_code}' "$site")" 200
grep -q 'docs-deploy fixture' <<<"$(curl -fsS "$site")" || {
  echo "::error::${PREFIX} does not serve the fixture's page"
  exit 1
}
expect "the languages in ${PREFIX}pagefind/pagefind-entry.json" \
  "$(curl -fsS "${site}pagefind/pagefind-entry.json" | jq -r '.languages | keys | join(",")')" en
headers=$(curl -fsS -o /dev/null -D - "$site" | tr -d '\r')
expect "the page's Cache-Control" "$(awk -F': ' 'tolower($1) == "cache-control" { print $2 }' <<<"$headers")" no-cache
grep -qi "^content-security-policy: default-src 'self'" <<<"$headers" || {
  echo "::error::${PREFIX} carries no Content-Security-Policy"
  exit 1
}
expect "the status of a missing page" \
  "$(curl -sS -o /dev/null -w '%{http_code}' "${site}no-such-page/")" 404
