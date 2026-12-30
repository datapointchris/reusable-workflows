#!/usr/bin/env bash
# Restores one tool's cache archive from the registry into <directory>/<tool>,
# then points the tool's variable at that directory for the rest of the job.
#
# The archive's one layer downloads whole into a staging directory beside the
# tool's, and its digest is checked, before anything unpacks. A registry that
# cuts a long send therefore never cuts the unpack. The tree unpacks inside the
# staging directory and renames into place only once whole. A link left at the
# tool's path, such as one into a node's shared cache, is removed first,
# because a rename refuses a directory over a link.
#
# Every failure leaves the tool a directory of the job's own and fails no step.
# A link at the tool's path goes, and the directory is made where it is
# missing. One already there holds only what this job wrote, so it keeps that,
# and otherwise the job runs cold. Nothing the job writes reaches another
# job's cache. The restore stops once DEADLINE_SECONDS have passed since it
# started, counting the download and the unpack together.
#
# A whole archive can still hold the wrong tree. A pre-commit archive holding
# an ELF binary built for another machine than this runner's runs the job cold
# too. Its tree never reaches the tool's directory, so the save packs only what
# this runner built and writes a native archive over it under the same tag.
#
# A hit names its archive in the variable cache_restored_variable prints, so
# the save keeps a module cache's archive that this job restored. Every other
# outcome sets that variable empty.
#
# The pull login is the two files CI_CACHE_PULL_USERNAME_FILE and
# CI_CACHE_PULL_PASSWORD_FILE name. Where either is not a regular file, the
# registry is read with no login.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../cache-archives.bash"

DEADLINE_SECONDS=180
tool=$CACHE_TOOL
scope=$CACHE_SCOPE
root=${CACHE_DIRECTORY%/}

if ! variable=$(cache_variable "$tool"); then
  echo "::error::tool is '$tool', where the cache actions restore $CACHE_KNOWN_TOOLS"
  exit 2
fi
if ! cache_scope "$scope"; then
  echo "::error::scope is '$scope', which names no scope, such as main or release"
  exit 2
fi
if [ -z "$CACHE_REGISTRY" ]; then
  echo "::error::registry is empty, so there is no archive to restore"
  exit 2
fi

deadline=$((SECONDS + DEADLINE_SECONDS))
cache_dir=$root/$tool
staging=''
repository=$(cache_repository "$scope" "$tool")
base=$(cache_registry_url "$CACHE_REGISTRY")/v2/$repository

# finish <state> <detail> removes the staging directory, leaves the tool its
# directory, points its variable there, names the archive it hit for the save,
# and reports how the restore went.
finish() {
  local state=$1 detail=$2 restored=''
  if [ -n "$staging" ]; then cache_remove_tree "$staging"; fi
  if [ -L "$cache_dir" ]; then rm -f "$cache_dir"; fi
  if mkdir -p "$cache_dir" 2>/dev/null; then
    echo "$variable=$cache_dir" >>"$GITHUB_ENV"
    echo "directory=$cache_dir" >>"$GITHUB_OUTPUT"
  else
    state=unreadable
    detail="$detail $cache_dir could not be made, so $variable stays ${!variable:-unset}."
  fi
  if [ "$state" = hit ]; then restored=$reference@$digest; fi
  echo "$(cache_restored_variable "$tool")=$restored" >>"$GITHUB_ENV"
  cache_report restore "$tool" "$scope" "$state" "$detail"
  exit 0
}

# remaining sets left to the seconds before the deadline, or ends the restore.
remaining() {
  left=$((deadline - SECONDS))
  if [ "$left" -le 0 ]; then
    finish unreadable "The restore ran past its $DEADLINE_SECONDS s, so the job runs cold."
  fi
}

login=''
if [ -f "${CI_CACHE_PULL_USERNAME_FILE:-}" ] && [ -f "${CI_CACHE_PULL_PASSWORD_FILE:-}" ]; then
  login=$(<"$CI_CACHE_PULL_USERNAME_FILE")
fi
# The login reaches curl as a config file on a descriptor, so the password is
# on no argv.
curl_login() {
  local user pass
  [ -n "$login" ] || return 0
  user=$login
  pass=$(<"$CI_CACHE_PULL_PASSWORD_FILE")
  user=${user//\\/\\\\} pass=${pass//\\/\\\\}
  printf 'user = "%s:%s"\n' "${user//\"/\\\"}" "${pass//\"/\\\"}"
}
who() {
  if [ -n "$login" ]; then echo "the pull login $login"; else echo "no login"; fi
}

# get <path> <file> <seconds> downloads a path under the archive's repository.
# It sets status to the HTTP status, and why to curl's reason. A transfer curl
# gave up on is 000 whatever status it began with, because its file is partial.
get() {
  local answer
  answer=$(curl -sS -L --connect-timeout 10 --max-time "$3" -K <(curl_login) \
    -H "Accept: $CACHE_MANIFEST_MEDIA_TYPE" -o "$2" -w '%{http_code}' "$base/$1" 2>"$staging/curl.err")
  local code=$?
  status=${answer:-000}
  [ "$code" -eq 0 ] || status=000
  why=$(tr '\n' ' ' <"$staging/curl.err")
}

if ! mkdir -p "$root" 2>/dev/null || ! staging=$(mktemp -d "$root/.$tool-restore.XXXXXX" 2>/dev/null); then
  staging=''
  finish unreadable "$root could not hold a staging directory, so nothing was read."
fi
if ! command -v zstd >/dev/null; then
  finish unreadable "zstd is not on PATH, so no archive can unpack."
fi
if ! tag=$(cache_tag "$tool" "$scope"); then
  finish unreadable "The workspace's tracked files went unread, so the archive's tag is unknown."
fi
reference="$repository:$tag"

remaining
get "manifests/$tag" "$staging/manifest" "$((left < 30 ? left : 30))"
case $status in
  200) ;;
  404) finish no-archive "The registry holds no $reference, so the job runs cold." ;;
  401 | 403) finish unreadable "The registry refused $(who) for $reference with HTTP $status, so the job runs cold." ;;
  000) finish unreadable "The registry did not answer for $reference: $why" ;;
  *) finish unreadable "The registry answered HTTP $status for $reference, so the job runs cold." ;;
esac
read -r digest bytes < <(jq -r 'if (.layers | length) == 1 then "\(.layers[0].digest) \(.layers[0].size)" else empty end' "$staging/manifest" 2>/dev/null)
if [[ ! ${digest:-} =~ ^sha256:[0-9a-f]{64}$ ]]; then
  finish unreadable "$reference names no single sha256 layer, so it is no cache archive."
fi

started=$SECONDS
remaining
get "blobs/$digest" "$staging/archive" "$left"
if [ "$status" != 200 ]; then
  finish unreadable "The download of $reference's layer stopped after $((SECONDS - started)) s, at HTTP $status. $why"
fi
if ! sha256sum --check --status <<<"${digest#sha256:}  $staging/archive"; then
  finish unreadable "The download of $reference does not match its digest $digest."
fi
downloaded=$((SECONDS - started))

started=$SECONDS
mkdir "$staging/tree"
remaining
timeout "$left" tar --zstd -xf "$staging/archive" -C "$staging/tree" 2>"$staging/tar.err"
code=$?
if [ "$code" -eq 124 ]; then
  finish unreadable "$reference did not unpack within the restore's $DEADLINE_SECONDS s."
elif [ "$code" -ne 0 ]; then
  finish unreadable "$reference did not unpack: $(head -c 300 "$staging/tar.err" | tr '\n' ' ')"
fi
rm -f "$staging/archive"
if [ "$tool" = go-build ] && [ ! -f "$staging/tree/README" ]; then
  finish unreadable "$reference holds no Go build cache at its root."
fi
if [ "$tool" = pre-commit ] && ! foreign=$(cache_foreign_binaries "$staging/tree"); then
  read -r count machine path <<<"$foreign"
  finish foreign "$reference holds $count binaries built for $machine, such as $path, where this runner is $(uname -m), so the job runs cold and builds its own."
fi
unpacked=$((SECONDS - started))

# A rename into another directory rewrites the moved directory's own entry for
# its parent, so the tree's top must be writable. Go writes its module cache
# read-only, and the archive keeps that mode.
chmod u+w "$staging/tree"
if [ -L "$cache_dir" ]; then
  rm -f "$cache_dir"
elif [ -e "$cache_dir" ]; then
  mv -T "$cache_dir" "$staging/replaced"
fi
if ! mv -T "$staging/tree" "$cache_dir"; then
  finish unreadable "The unpacked tree could not move to $cache_dir."
fi
finish hit "$(cache_mib "$bytes") MiB from $reference, ${digest:7:12}, downloaded in $downloaded s and unpacked in $unpacked s, read with $(who)."
