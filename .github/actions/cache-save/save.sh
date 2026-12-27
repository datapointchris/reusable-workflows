#!/usr/bin/env bash
# Saves one tool's cache directory, <directory>/<tool>, as the scope's archive
# in the registry, in the shape cache-restore reads.
#
# The push login comes from OpenBao. The job logs in as <repo>-ci-cache-<scope>
# with the OIDC token GitHub mints for it, and reads username and password at
# github/<repo>/ci-cache-<scope>/oci-artifacts. OpenBao binds that role to the
# one shared workflow job that writes the scope, on the repo's main, so any
# other job is refused there and pushes nothing.
#
# A directory that is a link is never archived, because a link at a tool's
# path leads into a cache that other jobs wrote. An empty directory is not
# pushed, so a job that built nothing leaves the archive it found. None of
# these fails the step. The save stops once DEADLINE_SECONDS have passed
# since it started, counting the pack, the login and the push together.
set -uo pipefail
here=$(dirname "${BASH_SOURCE[0]}")
source "$here/../cache-archives.bash"

DEADLINE_SECONDS=120
tool=$CACHE_TOOL
scope=$CACHE_SCOPE
root=${CACHE_DIRECTORY%/}

if ! cache_variable "$tool" >/dev/null; then
  echo "::error::tool is '$tool', where the cache actions save $CACHE_KNOWN_TOOLS"
  exit 2
fi
case $scope in
  main | release) ;;
  *)
    echo "::error::scope is '$scope', where an archive is in the main or the release scope"
    exit 2
    ;;
esac
if [ -z "$CACHE_REGISTRY" ]; then
  echo "::error::registry is empty, so there is nowhere to save"
  exit 2
fi

deadline=$((SECONDS + DEADLINE_SECONDS))
cache_dir=$root/$tool
work=''
repo=${GITHUB_REPOSITORY#*/}
role=${repo,,}-ci-cache-$scope
secret=github/data/${repo,,}/ci-cache-$scope/oci-artifacts
repository=$(cache_repository "$scope" "$tool")

# finish <state> <detail> removes what the save wrote and reports.
finish() {
  if [ -n "$work" ]; then rm -rf "$work"; fi
  cache_report save "$tool" "$scope" "$1" "$2"
  exit 0
}

# remaining sets left to the seconds before the deadline, or ends the save.
remaining() {
  left=$((deadline - SECONDS))
  if [ "$left" -le 0 ]; then
    finish unreadable "The save ran past its $DEADLINE_SECONDS s, so the archive in the registry stays as it was."
  fi
}

if [ -L "$cache_dir" ]; then
  finish unreadable "$cache_dir is a link, which holds what other jobs wrote, so it is not archived."
fi
if [ ! -d "$cache_dir" ]; then
  finish unreadable "$cache_dir is no directory, so there is nothing to archive."
fi
if [ -z "$(ls -A "$cache_dir")" ]; then
  finish empty "$cache_dir holds nothing, so the archive in the registry stays as it was."
fi
if ! command -v zstd >/dev/null; then
  finish unreadable "zstd is not on PATH, so no archive can be packed."
fi
if [ -z "${BAO_ADDR:-}" ]; then
  finish refused "BAO_ADDR is unset, so no OpenBao hands this job a push login."
fi
if [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
  finish refused "The job holds no id-token: write, so it cannot log in to OpenBao."
fi
if ! tag=$(cache_tag "$tool" "$scope"); then
  finish unreadable "The workspace's tracked files went unread, so the archive's tag is unknown."
fi
reference="$repository:$tag"

if ! work=$(mktemp -d "$root/.$tool-save.XXXXXX" 2>/dev/null); then
  work=''
  finish unreadable "$root could not hold the archive while it is pushed."
fi

started=$SECONDS
remaining
if ! timeout "$left" tar -C "$cache_dir" -I 'zstd -3 -T0 -q' -cf "$work/archive" . 2>"$work/tar.err"; then
  finish unreadable "$cache_dir did not pack within the save's $DEADLINE_SECONDS s: $(head -c 300 "$work/tar.err" | tr '\n' ' ')"
fi
packed=$((SECONDS - started))
bytes=$(stat -c %s "$work/archive")
digest=sha256:$(sha256sum "$work/archive" | cut -d' ' -f1)

started=$SECONDS
remaining
CACHE_ARCHIVE=$work/archive CACHE_DIGEST=$digest CACHE_BYTES=$bytes CACHE_TAG=$tag \
  CACHE_BASE=$(cache_registry_url "$CACHE_REGISTRY")/v2/$repository CACHE_OUTCOME=$work/outcome \
  timeout "$left" bash "$here/../../../release/with-openbao-login" --role "$role" \
  --secret "CACHE_PUSH_USERNAME=$secret#username" --secret "CACHE_PUSH_PASSWORD=$secret#password" \
  -- bash "$here/push-archive.sh" 2>"$work/login.err"
code=$?
pushed=$((SECONDS - started))
if [ ! -s "$work/outcome" ]; then
  if [ "$code" -eq 124 ]; then
    finish unreadable "The login and push ran past the save's $DEADLINE_SECONDS s."
  fi
  finish refused "OpenBao handed no push login as role $role: $(grep -v '^::' "$work/login.err" | tail -n 3 | tr '\n' ' ')"
fi
read -r state detail <"$work/outcome"
if [ "$state" = saved ]; then
  detail="$(cache_mib "$bytes") MiB as $reference, ${digest:7:12}, packed in $packed s and pushed in $pushed s."
fi
finish "$state" "$detail"
