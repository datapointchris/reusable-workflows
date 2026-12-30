#!/usr/bin/env bash
# Saves one tool's cache directory, <directory>/<tool>, as the scope's archive
# in the registry, in the shape cache-restore reads.
#
# CACHE_STAGE splits the save in two, so the tools that fill a cache run in a
# job that cannot mint the push login. pack writes the archive and its tag to
# cache_packed_directory, for the action to hand on as a run artifact. push
# reads them there in another job and pushes. Empty does both in one step.
#
# The push login comes from OpenBao. The job logs in as the scope's role with
# the OIDC token GitHub mints for it, and reads username and password from the
# scope's secret, both as cache_push_login names them. OpenBao binds that role
# to the one shared workflow job that writes the scope, on the repo's main, so
# any other job is refused there and pushes nothing.
#
# A module cache's archive that this job restored is kept, and nothing is
# pushed. Its tag hashes the lock files, so the same tag means the archive
# already holds what that lock fetches. A repack of the same tree is never
# byte-identical, so pushing it would upload a whole new layer and leave the
# last one untagged in the registry until its garbage collection. The restore
# names its hit in the variable cache_restored_variable prints. A restore that
# refused its archive, such as a pre-commit tree built for another machine,
# names nothing, so the save writes the native archive over it. A build cache
# gains what each build added, so it is always packed. A kept save's pack
# stage hands on a marker in place of the archive, so its push stage reports
# the keep too.
#
# A directory that is a link is never archived, because a link at a tool's
# path leads into a cache that other jobs wrote. An empty directory is not
# pushed, so a job that built nothing leaves the archive it found. None of
# these fails the step. Each stage stops once DEADLINE_SECONDS have passed
# since it started, and a save in one step counts the pack, the login and the
# push together.
set -uo pipefail
here=$(dirname "${BASH_SOURCE[0]}")
source "$here/../cache-archives.bash"

DEADLINE_SECONDS=120
tool=$CACHE_TOOL
scope=$CACHE_SCOPE
stage=${CACHE_STAGE:-}
root=${CACHE_DIRECTORY%/}

if ! cache_variable "$tool" >/dev/null; then
  echo "::error::tool is '$tool', where the cache actions save $CACHE_KNOWN_TOOLS"
  exit 2
fi
if ! cache_scope "$scope"; then
  echo "::error::scope is '$scope', which names no scope, such as main or release"
  exit 2
fi
case $stage in
  '' | pack | push) ;;
  *)
    echo "::error::stage is '$stage', where a save packs, pushes, or is empty to do both"
    exit 2
    ;;
esac
if [ -z "$CACHE_REGISTRY" ] && [ "$stage" != pack ]; then
  echo "::error::registry is empty, so there is nowhere to save"
  exit 2
fi

deadline=$((SECONDS + DEADLINE_SECONDS))
cache_dir=$root/$tool
packed_dir=$(cache_packed_directory "$root" "$tool")
work=''
{ read -r role && read -r secret; } < <(cache_push_login "$scope")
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

# can_log_in ends the save where this job cannot reach a push login.
can_log_in() {
  if [ -z "${BAO_ADDR:-}" ]; then
    finish refused "BAO_ADDR is unset, so no OpenBao hands this job a push login."
  fi
  if [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
    finish refused "The job holds no id-token: write, so it cannot log in to OpenBao."
  fi
}

# can_pack ends the save where the tool's directory holds nothing to archive,
# and sets tag to the archive's tag.
can_pack() {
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
  if ! tag=$(cache_tag "$tool" "$scope"); then
    finish unreadable "The workspace's tracked files went unread, so the archive's tag is unknown."
  fi
}

# kept_archive prints the archive this job restored under the tag the save
# would write, as <repository>:<tag>@<digest>. It fails for a build cache, and
# where the job restored no archive of that tag.
kept_archive() {
  local name restored
  [ -n "$(cache_lock_files "$tool")" ] || return 1
  name=$(cache_restored_variable "$tool")
  restored=${!name:-}
  [ -n "$restored" ] && [ "${restored%@*}" = "$repository:$tag" ] || return 1
  echo "$restored"
}

# kept_detail <restored> says why the save keeps the archive kept_archive printed.
kept_detail() {
  local digest=${1##*@}
  echo "The packing job restored ${1%@*}, ${digest:7:12}, under the tag its lock files still hash to, so that archive stays and nothing is pushed."
}

# pack <into> writes the tool's archive to <into>/archive and its tag to
# <into>/tag, or ends the save.
pack() {
  started=$SECONDS
  remaining
  timeout "$left" tar -C "$cache_dir" -I 'zstd -3 -T0 -q' -cf "$1/archive" . 2>"$1/tar.err"
  local code=$?
  if [ "$code" -eq 124 ]; then
    finish unreadable "$cache_dir did not pack within the save's $DEADLINE_SECONDS s."
  elif [ "$code" -ne 0 ]; then
    finish unreadable "$cache_dir did not pack: $(head -c 300 "$1/tar.err" | tr '\n' ' ')"
  fi
  rm -f "$1/tar.err"
  echo "$tag" >"$1/tag"
  packed=$((SECONDS - started))
}

# push <from> pushes <from>/archive under the tag in <from>/tag, and ends the
# save with how it went.
push() {
  tag=$(<"$1/tag")
  reference="$repository:$tag"
  bytes=$(stat -c %s "$1/archive")
  digest=sha256:$(sha256sum "$1/archive" | cut -d' ' -f1)
  started=$SECONDS
  remaining
  CACHE_ARCHIVE=$1/archive CACHE_DIGEST=$digest CACHE_BYTES=$bytes CACHE_TAG=$tag \
    CACHE_BASE=$(cache_registry_url "$CACHE_REGISTRY")/v2/$repository CACHE_OUTCOME=$1/outcome \
    timeout "$left" bash "$here/../../../release/with-openbao-login" --role "$role" \
    --secret "CACHE_PUSH_USERNAME=$secret#username" --secret "CACHE_PUSH_PASSWORD=$secret#password" \
    -- bash "$here/push-archive.sh" 2>"$1/login.err"
  local code=$?
  pushed=$((SECONDS - started))
  if [ ! -s "$1/outcome" ]; then
    local why
    why=$(grep -v '^::' "$1/login.err" | tail -n 3 | tr '\n' ' ')
    if [ "$code" -eq 124 ]; then
      finish unreadable "The login and push ran past the save's $DEADLINE_SECONDS s."
    fi
    # The login's curl fails with an HTTP status only where a server answered
    # and refused. Any other failure is a server that never answered.
    if grep -q 'curl: (22)' "$1/login.err"; then
      finish refused "OpenBao handed no push login as role $role: $why"
    fi
    finish unreadable "The job got no push login as role $role, because a server did not answer: $why"
  fi
  local state detail
  read -r state detail <"$1/outcome"
  if [ "$state" = saved ]; then
    detail="$(cache_mib "$bytes") MiB as $reference, ${digest:7:12}, ${packed:+packed in $packed s and }pushed in $pushed s."
  fi
  finish "$state" "$detail"
}

packed=''
case $stage in
  pack)
    can_pack
    cache_remove_tree "$packed_dir"
    if ! mkdir -p "$packed_dir" 2>/dev/null; then
      finish unreadable "$packed_dir could not be made to hold the archive."
    fi
    if restored=$(kept_archive); then
      detail=$(kept_detail "$restored")
      echo "$detail" >"$packed_dir/kept"
      finish kept "$detail"
    fi
    work=$packed_dir
    pack "$packed_dir"
    work=''
    finish packed "$(cache_mib "$(stat -c %s "$packed_dir/archive")") MiB as $repository:$tag, packed in $packed s, for a job holding the push login to push."
    ;;
  push)
    if [ -f "$packed_dir/kept" ]; then
      work=$packed_dir
      finish kept "$(<"$packed_dir/kept")"
    fi
    if [ ! -f "$packed_dir/archive" ] || [ ! -f "$packed_dir/tag" ]; then
      finish empty "No packed archive reached $packed_dir, so the archive in the registry stays as it was."
    fi
    work=$packed_dir
    can_log_in
    push "$packed_dir"
    ;;
  '')
    can_pack
    if restored=$(kept_archive); then
      finish kept "$(kept_detail "$restored")"
    fi
    can_log_in
    if ! work=$(mktemp -d "$root/.$tool-save.XXXXXX" 2>/dev/null); then
      work=''
      finish unreadable "$root could not hold the archive while it is pushed."
    fi
    pack "$work"
    push "$work"
    ;;
esac
