#!/usr/bin/env bash
# Runs cache-restore's and cache-save's scripts, as each action.yml runs them,
# against a Zot of the release the homelab registry runs, started in Docker
# with a pull and a push account, and against tests/openbao-stub.py standing in
# for OpenBao. fixtures.yml runs it on a hosted runner, and it runs the same on
# a desk with Docker, Go, jq and zstd.
#
# Usage: tests/cache-actions-against-zot.sh round-trip | hanging-registry
#
# round-trip saves a Go build cache built from tests/fixtures/validate-stacks/go
# as the main scope's archive, and restores it into an empty directory. It
# checks the manifest's shape, which fleet's run pods read, that a save packed
# in one job pushes from another, that a changed lock file misses, that a
# module cache's save keeps the archive its job restored and a build cache's
# pushes again, that a pre-commit archive holding a binary built for another
# machine runs the job cold and the next save writes over it, and that
# OpenBao's refusal of a pull request's identity pushes nothing. hanging-registry points
# a restore at tests/hanging-registry.py, which never finishes sending the
# layer, and checks that the restore gives up at its deadline and runs cold.
set -euo pipefail

tests=$(cd "$(dirname "$0")" && pwd)
repo_root=$(dirname "$tests")
actions=$repo_root/.github/actions
export GITHUB_WORKSPACE=${GITHUB_WORKSPACE:-$repo_root}
export GITHUB_REPOSITORY=${GITHUB_REPOSITORY:-datapointchris/reusable-workflows}
repo=${GITHUB_REPOSITORY#*/}

ZOT_IMAGE=ghcr.io/project-zot/zot:v2.1.24@sha256:d8e106547699efc16c0267d7ff29efd7b17d93ecfc8c3b4d76437c2a690d9030
HTPASSWD_IMAGE=httpd:2.4.72-alpine@sha256:5f1037c652aeef1cba075073b478cccb3427c3926acf939f838f3eba33425b34

work=$(mktemp -d)
containers=()
servers=()
cleanup() {
  local id
  for id in "${containers[@]}"; do docker rm -f "$id" >/dev/null 2>&1 || true; done
  for id in "${servers[@]}"; do kill "$id" 2>/dev/null || true; done
  chmod -R u+w "$work" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

failures=0
check() {
  local what=$1
  shift
  if "$@"; then
    echo "ok: $what"
  else
    echo "::error::$what"
    failures=$((failures + 1))
  fi
}

# action <restore|save> <tool> <root> [VAR=value...] runs one action's script
# with the environment its action.yml gives it, and sets state to its output.
# Its GITHUB_ENV, GITHUB_OUTPUT and summary are kept as $work/last.*.
action() {
  local verb=$1 tool=$2 root=$3
  shift 3
  rm -f "$work/last.env" "$work/last.output" "$work/last.summary"
  touch "$work/last.env" "$work/last.output" "$work/last.summary"
  env "$@" CACHE_REGISTRY="$registry" CACHE_SCOPE=main CACHE_TOOL="$tool" CACHE_DIRECTORY="$root" \
    GITHUB_ENV="$work/last.env" GITHUB_OUTPUT="$work/last.output" GITHUB_STEP_SUMMARY="$work/last.summary" \
    bash "$actions/cache-$verb/$verb.sh"
  state=$(sed -n 's/^state=//p' "$work/last.output")
  sed 's/^/    summary: /' "$work/last.summary"
}

# wait_for_port <state directory> prints the port a stand-in wrote once it listens.
wait_for_port() {
  local _
  for _ in $(seq 50); do
    if [ -s "$1/port" ]; then
      cat "$1/port"
      return 0
    fi
    sleep 0.1
  done
  echo "::error::the stand-in in $1 wrote no port" >&2
  return 1
}

# restored <variable> prints the last action's NAME=value line for the
# variable a restore names its hit in, as GitHub hands it to the job's later
# steps.
restored() { grep "^$1=" "$work/last.env" | tail -n 1; }

empty_dir() { [ -d "$1" ] && [ ! -L "$1" ] && [ -z "$(ls -A "$1")" ]; }
env_names() { grep -qx "$1" "$work/last.env"; }
is() { [ "$1" = "$2" ]; }

hanging_registry() {
  mkdir "$work/hanging"
  python3 "$tests/hanging-registry.py" "$work/hanging" &
  servers+=($!)
  registry=127.0.0.1:$(wait_for_port "$work/hanging")
  local started=$SECONDS elapsed
  action restore go-build "$work/root"
  elapsed=$((SECONDS - started))
  echo "The restore against a registry that hangs ended after $elapsed s."
  check "the restore from a registry that hangs reports unreadable" is "$state" unreadable
  check "the restore gave up by its 180 s deadline, after $elapsed s" test "$elapsed" -le 200
  check "the job runs cold, in an empty go-build directory" empty_dir "$work/root/go-build"
  check "GOCACHE names that directory" env_names "GOCACHE=$work/root/go-build"
  check "no staging directory is left" test -z "$(find "$work/root" -maxdepth 1 -name '.go-build-restore.*')"
}

round_trip() {
  local pull=ci-cache-$repo-pull push=ci-cache-$repo-main-push
  local pull_password push_password
  pull_password=$(head -c 18 /dev/urandom | base64 | tr -d '/+=')
  push_password=$(head -c 18 /dev/urandom | base64 | tr -d '/+=')
  mkdir -p "$work/zot" "$work/login"
  {
    docker run --rm "$HTPASSWD_IMAGE" htpasswd -nbB "$pull" "$pull_password"
    docker run --rm "$HTPASSWD_IMAGE" htpasswd -nbB "$push" "$push_password"
  } | grep . >"$work/zot/htpasswd"
  jq -n --arg pull "$pull" --arg push "$push" --arg pattern "ci-cache/$repo/main/*" '{
    distSpecVersion: "1.1.1",
    storage: {rootDirectory: "/var/lib/registry"},
    http: {address: "0.0.0.0", port: "5000", auth: {htpasswd: {path: "/etc/zot/htpasswd"}},
      accessControl: {repositories: {($pattern): {policies: [
        {users: [$push], actions: ["read", "create", "update"]},
        {users: [$pull], actions: ["read"]}]}}}},
    log: {level: "warn"}}' >"$work/zot/config.json"
  chmod 0755 "$work/zot"
  chmod 0644 "$work/zot/config.json" "$work/zot/htpasswd"
  containers+=("$(docker run -d -p 127.0.0.1::5000 -v "$work/zot:/etc/zot:ro" "$ZOT_IMAGE")")
  registry=127.0.0.1:$(docker port "${containers[0]}" 5000/tcp | head -1 | sed 's/.*://')
  local _
  for _ in $(seq 100); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' "http://$registry/v2/")" = 401 ] && break
    sleep 0.2
  done

  mkdir "$work/openbao"
  jq -n --arg push "$push" --arg password "$push_password" --arg path "github/data/$repo/ci-cache-main/oci-artifacts" \
    '{($path): {username: $push, password: $password}}' >"$work/openbao/secrets.json"
  jq -n --arg role "$repo-ci-cache-main" --arg repository "$GITHUB_REPOSITORY" \
    '{($role): {repository: $repository, ref: "refs/heads/main"}}' >"$work/openbao/roles.json"
  python3 "$tests/openbao-stub.py" "$work/openbao" &
  servers+=($!)
  local bao
  bao=http://127.0.0.1:$(wait_for_port "$work/openbao")
  local openbao=(BAO_ADDR="$bao" ACTIONS_ID_TOKEN_REQUEST_URL="$bao/token?for=cache-save" ACTIONS_ID_TOKEN_REQUEST_TOKEN=request-token)
  printf '%s' "$pull" >"$work/login/username"
  printf '%s' "$pull_password" >"$work/login/password"
  local login=(CI_CACHE_PULL_USERNAME_FILE="$work/login/username" CI_CACHE_PULL_PASSWORD_FILE="$work/login/password")
  local main_push="{\"repository\": \"$GITHUB_REPOSITORY\", \"ref\": \"refs/heads/main\", \"event_name\": \"push\"}"
  local pull_request="{\"repository\": \"$GITHUB_REPOSITORY\", \"ref\": \"refs/pull/7/merge\", \"event_name\": \"pull_request\"}"

  # Before any save, as a runner pod finds it: the tool's path is a link into
  # a cache other jobs share.
  mkdir -p "$work/root" "$work/shared-go-build"
  touch "$work/shared-go-build/written-by-another-job"
  ln -s "$work/shared-go-build" "$work/root/go-build"
  action restore go-build "$work/root" "${login[@]}"
  check "a restore before any save finds no archive" is "$state" no-archive
  check "the link at go-build is replaced by an empty directory of the job's own" empty_dir "$work/root/go-build"
  check "the shared cache the link led to is untouched" test -f "$work/shared-go-build/written-by-another-job"
  check "GOCACHE names the job's own directory" env_names "GOCACHE=$work/root/go-build"

  (cd "$repo_root/tests/fixtures/validate-stacks/go" && GOCACHE=$work/root/go-build GOFLAGS=-trimpath go test -run '^$' ./... >/dev/null)

  echo "$main_push" >"$work/openbao/claims.json"
  action save go-build "$work/root" "${openbao[@]}"
  check "a save by a main push's identity is saved" is "$state" saved

  local manifest="$work/manifest.json" digest
  curl -fsS -u "$pull:$pull_password" -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
    -o "$manifest" "http://$registry/v2/ci-cache/$repo/main/go-build/manifests/main"
  check "the archive is an OCI image manifest with one zstd tar layer" \
    is "$(jq -r '[.mediaType, .artifactType, (.layers | length), .layers[0].mediaType] | join(" ")' "$manifest")" \
    "application/vnd.oci.image.manifest.v1+json application/vnd.ci-cache.archive.v1 1 application/vnd.oci.image.layer.v1.tar+zstd"
  digest=$(jq -r '.layers[0].digest' "$manifest")
  curl -fsS -u "$pull:$pull_password" -o "$work/layer" "http://$registry/v2/ci-cache/$repo/main/go-build/blobs/$digest"
  check "the layer holds Go's README at the archive's root" grep -qx './README' < <(tar --zstd -tf "$work/layer")

  action restore go-build "$work/fresh" "${login[@]}"
  check "a restore into an empty root is a hit" is "$state" hit
  check "the restored cache holds every file the saved one held" \
    diff <(cd "$work/root/go-build" && find . | sort) <(cd "$work/fresh/go-build" && find . | sort)
  action save go-build "$work/fresh" "${openbao[@]}" "$(restored CI_CACHE_RESTORED_GO_BUILD)"
  check "a build cache the job restored is pushed again" is "$state" saved

  # A module cache is tagged by its lock files' hash, and Go writes it
  # read-only. validate-stacks packs it in a job that holds no push login and
  # pushes it from one that does, so this save runs as those two stages.
  local workspace=$work/workspace
  git init -q "$workspace"
  echo 'example.com/m v1.0.0 h1:first=' >"$workspace/go.sum"
  git -C "$workspace" add go.sum
  mkdir -p "$work/root/go-mod/cache/download/example.com/m/@v"
  echo module >"$work/root/go-mod/cache/download/example.com/m/@v/v1.0.0.mod"
  chmod -R a-w "$work/root/go-mod"
  action save go-mod "$work/root" GITHUB_WORKSPACE="$workspace" CACHE_STAGE=pack
  check "the pack stage packs with no push login" is "$state" packed
  check "and leaves the archive and its tag for the push" test -s "$work/root/packed-archives/go-mod/archive" -a -s "$work/root/packed-archives/go-mod/tag"
  action save go-mod "$work/root" GITHUB_WORKSPACE="$workspace" CACHE_STAGE=push "${openbao[@]}"
  check "the push stage saves what the pack left" is "$state" saved
  check "and removes it" test ! -e "$work/root/packed-archives/go-mod"
  action save go-mod "$work/root" CACHE_STAGE=push "${openbao[@]}"
  check "a push with nothing packed pushes nothing" is "$state" empty
  action restore go-mod "$work/fresh" GITHUB_WORKSPACE="$workspace" "${login[@]}"
  check "the module cache restores under the same tag" is "$state" hit
  check "GOMODCACHE names it" env_names "GOMODCACHE=$work/fresh/go-mod"

  # The push below holds no OpenBao, so a keep that tried to log in would
  # report refused.
  local kept_mod
  kept_mod=$(restored CI_CACHE_RESTORED_GO_MOD)
  check "the restore names its hit for the save" test -n "${kept_mod#*=}"
  action save go-mod "$work/fresh" GITHUB_WORKSPACE="$workspace" CACHE_STAGE=pack "$kept_mod"
  check "a pack of the module cache the job restored keeps it" is "$state" kept
  check "and hands on a marker in place of an archive" \
    test -s "$work/fresh/packed-archives/go-mod/kept" -a ! -e "$work/fresh/packed-archives/go-mod/archive"
  action save go-mod "$work/fresh" CACHE_STAGE=push
  check "the push stage keeps it with no login" is "$state" kept
  check "and removes the marker" test ! -e "$work/fresh/packed-archives/go-mod"
  action restore go-mod "$work/after-keep" GITHUB_WORKSPACE="$workspace" "${login[@]}"
  check "the registry still holds the archive the job restored" is "$(restored CI_CACHE_RESTORED_GO_MOD)" "$kept_mod"

  echo 'example.com/m v1.0.1 h1:second=' >"$workspace/go.sum"
  action save go-mod "$work/fresh" GITHUB_WORKSPACE="$workspace" CACHE_STAGE=pack "$kept_mod"
  check "a job that changed go.sum since its restore packs the new lock's archive" is "$state" packed
  action restore go-mod "$work/changed-lock" GITHUB_WORKSPACE="$workspace" "${login[@]}"
  check "a changed go.sum finds no archive" is "$state" no-archive
  check "and names no hit" is "$(restored CI_CACHE_RESTORED_GO_MOD)" CI_CACHE_RESTORED_GO_MOD=

  # pre-commit's environments hold the binaries its hooks run, and an archive
  # packed on another machine once reached runners under their own tag.
  local hook_bin=$work/root/pre-commit/repo1/golangenv-default/bin foreign=b7
  [ "$(uname -m)" = x86_64 ] || foreign=3e
  mkdir -p "$hook_bin"
  cp "$(type -P true)" "$hook_bin/native-hook"
  action save pre-commit "$work/root" "${openbao[@]}"
  action restore pre-commit "$work/native" "${login[@]}"
  check "a pre-commit archive of this machine's binaries is a hit" is "$state" hit
  action save pre-commit "$work/native" "${openbao[@]}" "$(restored CI_CACHE_RESTORED_PRE_COMMIT)"
  check "a save in one step keeps the pre-commit archive the job restored" is "$state" kept
  { printf '\x7fELF\x02\x01\x01' && head -c 11 /dev/zero && printf '%b\0' "\\x$foreign" && head -c 2048 /dev/zero; } >"$hook_bin/foreign-hook"
  chmod +x "$hook_bin/foreign-hook"
  action save pre-commit "$work/root" "${openbao[@]}"
  action restore pre-commit "$work/foreign" "${login[@]}"
  check "one holding a binary built for another machine is foreign" is "$state" foreign
  check "and the job installs its hooks in an empty directory" empty_dir "$work/foreign/pre-commit"
  check "PRE_COMMIT_HOME names it" env_names "PRE_COMMIT_HOME=$work/foreign/pre-commit"
  local refused_hooks
  refused_hooks=$(restored CI_CACHE_RESTORED_PRE_COMMIT)
  mkdir -p "$work/foreign/pre-commit/repo1/golangenv-default/bin"
  cp "$(type -P true)" "$work/foreign/pre-commit/repo1/golangenv-default/bin/native-hook"
  action save pre-commit "$work/foreign" "${openbao[@]}" "$refused_hooks"
  check "the save after a foreign restore pushes the native archive over it" is "$state" saved
  action restore pre-commit "$work/native-again" "${login[@]}"
  check "which the next restore hits" is "$state" hit

  local before after
  before=$(curl -sS -u "$pull:$pull_password" -I -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
    "http://$registry/v2/ci-cache/$repo/main/go-build/manifests/main" | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest: //p' | tr -d '\r')
  echo extra >"$work/root/go-build/added-by-a-pull-request"
  echo "$pull_request" >"$work/openbao/claims.json"
  action save go-build "$work/root" "${openbao[@]}"
  check "a pull request's identity is refused its push login" is "$state" refused
  after=$(curl -sS -u "$pull:$pull_password" -I -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
    "http://$registry/v2/ci-cache/$repo/main/go-build/manifests/main" | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest: //p' | tr -d '\r')
  check "the refused save left main's archive at ${before:7:12}" is "$after" "$before"

  mkdir -p "$work/root/uv"
  action save uv "$work/root" "${openbao[@]}"
  check "an empty cache is not pushed" is "$state" empty

  echo "$main_push" >"$work/openbao/claims.json"
  action save go-build "$work/root" "${openbao[@]}" BAO_ADDR=http://127.0.0.1:9
  check "an OpenBao that never answers reads as unreadable, not refused" is "$state" unreadable

  printf 'not-the-password' >"$work/login/password"
  action restore go-build "$work/wrong-login" "${login[@]}"
  check "a refused pull login runs cold" is "$state" unreadable
  check "and leaves an empty directory" empty_dir "$work/wrong-login/go-build"
}

case ${1:-} in
  round-trip) round_trip ;;
  hanging-registry) hanging_registry ;;
  *)
    echo "usage: $0 round-trip | hanging-registry" >&2
    exit 2
    ;;
esac
if [ "$failures" -gt 0 ]; then
  echo "$failures checks failed"
  exit 1
fi
echo "every check passed"
