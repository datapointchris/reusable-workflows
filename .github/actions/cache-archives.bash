# shellcheck shell=bash
#
# Sourced by cache-restore and cache-save, so both read one definition of each
# archive: its repository and tag in the registry, the directory the tool keeps
# under the cache root, and the variable that points the tool at it.
#
# An archive lives at ci-cache/<repo>/<scope>/<tool>:<tag>, as an OCI image
# manifest holding one layer. The layer is a zstd tar of the tool's directory,
# with the directory's own entries at the archive's root. fleet's run pods read
# ci-cache/<repo>/main/go-build:main in that shape.

# The layer's media type, and the manifest's artifact type. The config is OCI's
# empty descriptor, which an artifact type must accompany.
export CACHE_LAYER_MEDIA_TYPE=application/vnd.oci.image.layer.v1.tar+zstd
export CACHE_MANIFEST_MEDIA_TYPE=application/vnd.oci.image.manifest.v1+json
export CACHE_ARTIFACT_TYPE=application/vnd.ci-cache.archive.v1
export CACHE_EMPTY_CONFIG_MEDIA_TYPE=application/vnd.oci.empty.v1+json
export CACHE_EMPTY_CONFIG_DIGEST=sha256:44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a

export CACHE_KNOWN_TOOLS='go-build, go-mod, golangci-lint, uv and pre-commit'

# cache_variable <tool> prints the variable the tool reads its cache directory
# from, and fails for a tool the actions do not know.
cache_variable() {
  case $1 in
    go-build) echo GOCACHE ;;
    go-mod) echo GOMODCACHE ;;
    golangci-lint) echo GOLANGCI_LINT_CACHE ;;
    uv) echo UV_CACHE_DIR ;;
    pre-commit) echo PRE_COMMIT_HOME ;;
    *) return 1 ;;
  esac
}

# cache_lock_files <tool> prints the git pathspec of the files a module cache's
# tag hashes. A build cache prints nothing. Go and golangci-lint key each entry
# by its content, so a build cache keeps one tag per scope, and each save
# rewrites it with what the build added.
cache_lock_files() {
  case $1 in
    go-mod) echo ':(glob)**/go.sum' ;;
    uv) echo ':(glob)**/uv.lock' ;;
    pre-commit) echo ':(top).pre-commit-config.yaml' ;;
  esac
}

# cache_tag <tool> <scope> prints the archive's tag. A module cache's is the
# sha256 of each tracked lock file's path and content, so every job of a repo
# computes the same tag from one commit, whatever directory it runs in. A file
# a job writes, such as another checkout in the workspace, is not tracked and
# does not move the tag.
#
# pre-commit's environments hold binaries built for the runner that filled
# them, so a runner that is not X64 reads and writes a pre-commit archive of
# its own, its tag ending in the runner's architecture.
cache_tag() {
  local pathspec files tag
  pathspec=$(cache_lock_files "$1")
  if [ -z "$pathspec" ]; then
    tag=$2
  else
    files=$(git -C "$GITHUB_WORKSPACE" ls-files -- "$pathspec") || return 1
    tag=$(
      (
        cd "$GITHUB_WORKSPACE" || exit 1
        while IFS= read -r file; do
          [ -n "$file" ] || continue
          printf '%s  %s\n' "$(sha256sum <"$file" | cut -d' ' -f1)" "$file"
        done < <(LC_ALL=C sort <<<"$files")
      ) | sha256sum | cut -d' ' -f1
    ) || return 1
  fi
  if [ "$1" = pre-commit ] && [ "${RUNNER_ARCH:-X64}" != X64 ]; then
    tag+=-$(tr '[:upper:]' '[:lower:]' <<<"$RUNNER_ARCH")
  fi
  echo "$tag"
}

# cache_elf_machine prints this runner's ELF machine as od prints the header's
# two little-endian bytes at offset 18, high byte first. It prints nothing for
# a machine it does not name.
cache_elf_machine() {
  case $(uname -m) in
    x86_64 | amd64) echo 003e ;;
    aarch64 | arm64) echo 00b7 ;;
  esac
}

# cache_machine_name <machine> prints the name of an ELF machine as
# cache_elf_machine prints it.
cache_machine_name() {
  case $1 in
    003e) echo x86_64 ;;
    00b7) echo aarch64 ;;
    0028) echo arm ;;
    0003) echo i386 ;;
    *) echo "e_machine-0x$1" ;;
  esac
}

# cache_foreign_binaries <tree> fails where an ELF file in a pre-commit
# environment under <tree> was built for another machine than this runner's,
# and prints how many were, the first one's machine, and its path under <tree>.
# A runner whose machine it does not name passes every tree.
#
# A pre-commit environment holds binaries built for the runner that filled it,
# and pre-commit reuses an installed environment without running it. So an
# archive packed on another machine fails each hook it serves with an exec
# format error, and every save packs it again under the same tag. Only the
# environments, <lang>env-* and <lang>_env-*, are read, because a hook repo's
# clone is the same source on every machine.
cache_foreign_binaries() {
  local tree=$1 want list count row machine path
  want=$(cache_elf_machine)
  [ -n "$want" ] || return 0
  list=$(mktemp) || return 0
  find "$tree" -type f -path '*env-*/*' -readable -size +1k \
    \( -perm -u+x -o -name '*.so' -o -name '*.so.*' -o -name '*.node' \) -print0 >"$list"
  # head -q writes each file's first 20 bytes with no header between files, so
  # od prints one row per file.
  read -r count row machine < <(xargs -0 -r head -qc 20 <"$list" | od -An -v -tx1 -w20 \
    | awk -v want="$want" '$1 == "7f" && $2 == "45" && $3 == "4c" && $4 == "46" && $20 $19 != want {
      n++; if (!row) { row = NR; machine = $20 $19 } } END { print n + 0, row + 0, machine }')
  if [ "${count:-0}" -eq 0 ]; then
    rm -f "$list"
    return 0
  fi
  path=$(sed -z -n "${row}p" "$list" | tr -d '\0')
  rm -f "$list"
  echo "$count $(cache_machine_name "$machine") ${path#"$tree"/}"
  return 1
}

# cache_scope <scope> fails for a word that cannot name a scope. homelab's
# host-deploys/ci_cache_scopes.py owns the scopes, and Zot and OpenBao refuse
# one it does not list, so this checks only that the word can sit in a path.
cache_scope() {
  [[ $1 =~ ^[a-z][a-z0-9-]*$ ]]
}

# cache_push_login <scope> prints the OpenBao role a save of the scope logs in
# as, then the secret holding its push login, one per line. homelab's
# host-deploys/ci_cache_scopes.py and openbao_configuration.github_cache_role
# own both names, so a change to either changes this.
cache_push_login() {
  local repo=${GITHUB_REPOSITORY#*/}
  echo "${repo,,}-ci-cache-$1"
  echo "github/data/${repo,,}/ci-cache-$1/oci-artifacts"
}

# cache_restored_variable <tool> prints the variable a restore names its hit
# in for the rest of the job, as <repository>:<tag>@<digest>. A restore that
# hit nothing sets it empty. The save reads it to keep a module cache's
# archive that its job restored.
cache_restored_variable() {
  local name=${1^^}
  echo "CI_CACHE_RESTORED_${name//-/_}"
}

# cache_packed_directory <root> <tool> prints where a save's pack stage leaves
# the archive and its tag, for its push stage to read. The name is no tool's,
# so it sits beside the tools' directories.
cache_packed_directory() {
  echo "$1/packed-archives/$2"
}

# cache_repository <scope> <tool> prints the archive's repository. OCI names
# are lowercase, so the repo's name is too.
cache_repository() {
  local repo=${GITHUB_REPOSITORY#*/}
  echo "ci-cache/${repo,,}/$1/$2"
}

# cache_registry_url <registry> prints the registry's base URL. A bare
# host:port is read over plain HTTP, as a registry on a private network is
# served. A registry behind TLS is named with https://.
cache_registry_url() {
  case $1 in
    http://* | https://*) echo "${1%/}" ;;
    *) echo "http://${1%/}" ;;
  esac
}

# cache_mib <bytes> prints the size in MiB, to one place.
cache_mib() {
  awk -v bytes="$1" 'BEGIN { printf "%.1f", bytes / 1048576 }'
}

# cache_remove_tree <path> removes a directory a tool wrote. Go writes its
# module cache read-only, so the tree is made writable first.
cache_remove_tree() {
  [ -e "$1" ] || [ -L "$1" ] || return 0
  chmod -R u+w "$1" 2>/dev/null
  rm -rf "$1"
}

# cache_report <verb> <tool> <scope> <state> <detail> writes the outcome as the
# step's outputs, one line of the job's summary and one line of its log.
cache_report() {
  local verb=$1 tool=$2 scope=$3 state=$4 detail=$5 level=notice
  case $state in
    hit | saved | packed | kept) level='' ;;
    unreadable | refused | foreign) level=warning ;;
  esac
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "state=$state" >>"$GITHUB_OUTPUT"
  fi
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf -- "- CI cache %s, \`%s\` in the %s scope: **%s**. %s\n" "$verb" "$tool" "$scope" "$state" "$detail" >>"$GITHUB_STEP_SUMMARY"
  fi
  if [ -n "$level" ]; then
    printf '::%s title=CI cache %s %s::%s: %s\n' "$level" "$verb" "$tool" "$state" "$detail"
  else
    printf 'CI cache %s %s: %s. %s\n' "$verb" "$tool" "$state" "$detail"
  fi
}
