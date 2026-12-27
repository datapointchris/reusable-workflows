#!/usr/bin/env bash
# Pushes a packed archive to the registry as an OCI image manifest holding one
# layer, through the OCI distribution API, then writes "<state> <detail>" to
# CACHE_OUTCOME. save.sh runs it inside with-openbao-login, which puts the push
# login in CACHE_PUSH_USERNAME and CACHE_PUSH_PASSWORD.
#
# Each blob uploads only where the registry lacks it, so a save of an unchanged
# cache moves only the tag. The tag moves last, once every blob it names is
# held, so a push that stops partway leaves the archive it found.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../cache-archives.bash"

outcome() {
  printf '%s %s\n' "$1" "$2" >"$CACHE_OUTCOME"
  exit 0
}

# The login reaches curl as a config file on a descriptor, so the password is
# on no argv.
curl_login() {
  local user=${CACHE_PUSH_USERNAME//\\/\\\\} pass=${CACHE_PUSH_PASSWORD//\\/\\\\}
  printf 'user = "%s:%s"\n' "${user//\"/\\\"}" "${pass//\"/\\\"}"
}

# call <method> <url> [curl arguments] sends one request. It sets status to the
# HTTP status, 000 where curl gave up, and headers to the reply's headers.
headers=$(mktemp)
config=$(mktemp)
trap 'rm -f "$headers" "$config"' EXIT
call() {
  local method=(-X "$1") url=$2
  [ "$1" = HEAD ] && method=(--head)
  shift 2
  status=$(curl -sS --connect-timeout 10 --max-time 90 -K <(curl_login) "${method[@]}" \
    -D "$headers" -o /dev/null -w '%{http_code}' "$@" "$url" 2>/dev/null)
  local code=$?
  status=${status:-000}
  [ "$code" -eq 0 ] || status=000
}

# refusal <what> ends the push where the registry answered badly.
refusal() {
  case $status in
    401 | 403) outcome refused "The registry refused the push login $CACHE_PUSH_USERNAME with HTTP $status while $1." ;;
    000) outcome unreadable "The registry did not answer while $1." ;;
    *) outcome unreadable "The registry answered HTTP $status while $1." ;;
  esac
}

# upload <digest> <file> puts one blob, unless the registry already holds it.
upload() {
  local digest=$1 file=$2 location
  call HEAD "$CACHE_BASE/blobs/$digest"
  [ "$status" = 200 ] && return 0
  call POST "$CACHE_BASE/blobs/uploads/"
  [ "$status" = 202 ] || refusal "starting the upload of $digest"
  location=$(sed -n 's/^[Ll]ocation: *//p' "$headers" | tr -d '\r' | tail -n 1)
  case $location in
    http://* | https://*) ;;
    /*) location=${CACHE_BASE%%/v2/*}$location ;;
    *) outcome unreadable "The registry named no upload location for $digest." ;;
  esac
  case $location in
    *\?*) location="$location&digest=$digest" ;;
    *) location="$location?digest=$digest" ;;
  esac
  call PUT "$location" -H 'Content-Type: application/octet-stream' --upload-file "$file"
  [ "$status" = 201 ] || refusal "uploading $digest"
}

printf '{}' >"$config"
upload "$CACHE_EMPTY_CONFIG_DIGEST" "$config"
upload "$CACHE_DIGEST" "$CACHE_ARCHIVE"

manifest=$(jq -cn \
  --arg layer "$CACHE_LAYER_MEDIA_TYPE" --arg digest "$CACHE_DIGEST" --argjson bytes "$CACHE_BYTES" \
  --arg config "$CACHE_EMPTY_CONFIG_MEDIA_TYPE" --arg configDigest "$CACHE_EMPTY_CONFIG_DIGEST" \
  --arg mediaType "$CACHE_MANIFEST_MEDIA_TYPE" --arg artifactType "$CACHE_ARTIFACT_TYPE" \
  --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg revision "${GITHUB_SHA:-}" \
  --arg source "${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}" \
  --arg run "${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}" \
  '{schemaVersion: 2, mediaType: $mediaType, artifactType: $artifactType,
    config: {mediaType: $config, digest: $configDigest, size: 2},
    layers: [{mediaType: $layer, digest: $digest, size: $bytes}],
    annotations: {"org.opencontainers.image.created": $created, "org.opencontainers.image.revision": $revision,
      "org.opencontainers.image.source": $source, "ci-cache.run": $run}}')
call PUT "$CACHE_BASE/manifests/$CACHE_TAG" -H "Content-Type: $CACHE_MANIFEST_MEDIA_TYPE" --data-binary "$manifest"
[ "$status" = 201 ] || refusal "moving the tag $CACHE_TAG"
outcome saved "pushed"
