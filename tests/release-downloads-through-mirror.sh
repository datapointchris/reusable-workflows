#!/usr/bin/env bash
# Runs every workflow step that downloads a release asset from github.com, with
# github.com's release URLs refused and tests/release-mirror-stub.py standing in
# for the runner's mirror in DOWNLOAD_MIRROR. A step passes where it exits 0,
# where the mirror served at least one asset, and where each one it served is
# this runner's architecture's build. The step's own sha256 check then holds
# what the mirror served to the pin. fixtures.yml runs this on an X64 and an
# ARM64 runner.
#
# A curl on PATH refuses each github.com release URL, and passes every other
# call to the real curl. So a step's git clones and its tools' own fetches still
# reach github.com, and only the downloads under test meet the refusal.
#
# validate.yml is this repository's own CI. forge renders its steps from the
# blocks validate-stacks.yml is rendered from, so it is left out.
#
# A step whose `if:` names runner.os == 'macOS' runs on the hosted macOS image
# alone, as the swift job's XcodeGen install does. No macOS runner names a
# mirror, and a Linux runner cannot run the macOS binary the step installs. So
# the fixture passes over that step and says so in a notice.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/release-downloads.XXXXXX")
stub=
cleanup() {
  [ -z "$stub" ] || kill "$stub" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

case "${RUNNER_ARCH:-}" in
  X64) arch_pattern='amd64|x86_64|64bit' ;;
  ARM64) arch_pattern='arm64|aarch64|ARM64' ;;
  *)
    echo "::error::RUNNER_ARCH is ${RUNNER_ARCH:-unset}, and this fixture knows X64 and ARM64"
    exit 1
    ;;
esac
command -v yq >/dev/null || {
  echo "::error::the fixture reads each workflow with mikefarah's yq, and this runner has none"
  exit 1
}

python3 "$root/tests/release-mirror-stub.py" "$work/port" "$work/served" &
stub=$!
for _ in $(seq 50); do
  [ -s "$work/port" ] && break
  sleep 0.2
done
[ -s "$work/port" ] || {
  echo "::error::the stand-in mirror did not start"
  exit 1
}
touch "$work/served" "$work/refused"
mirror="http://127.0.0.1:$(cat "$work/port")"

real_curl=$(command -v curl)
mkdir "$work/bin"
cat >"$work/bin/curl" <<EOF
#!/usr/bin/env bash
for arg; do
  case "\$arg" in
    https://github.com/*/releases/download/*)
      printf '%s\n' "\$arg" >>"$work/refused"
      echo "curl: (7) Failed to connect to github.com port 443: Connection refused" >&2
      exit 7
      ;;
  esac
done
exec "$real_curl" "\$@"
EOF
chmod +x "$work/bin/curl"

# A checkout holding what each step looks for before it downloads: a compose
# file, a bats suite at tests/, and a Cargo.lock for cargo-audit to read.
repo="$work/repo"
mkdir -p "$repo/tests"
git -C "$repo" init --quiet
printf 'services:\n  fixture:\n    image: busybox\n' >"$repo/compose.yaml"
printf '@test "fixture" { true; }\n' >"$repo/tests/fixture.bats"
printf 'version = 3\n' >"$repo/Cargo.lock"
git -C "$repo" add compose.yaml tests/fixture.bats Cargo.lock

steps=0
failed=0
for workflow in "$root"/.github/workflows/*.yml; do
  [ "${workflow##*/}" != validate.yml ] || continue
  while read -r job index; do
    [ -n "$job" ] || continue
    export JOB=$job INDEX=$index
    label="${workflow##*/} $job: $(yq '.jobs[strenv(JOB)].steps[env(INDEX)] | .name // .id' "$workflow")"
    case "$(yq '.jobs[strenv(JOB)].steps[env(INDEX)].if // ""' "$workflow")" in
      *"runner.os == 'macOS'"*)
        echo "::notice::$label runs on macOS alone, so this fixture passes over it"
        continue
        ;;
    esac
    steps=$((steps + 1))
    step="$work/step-$steps"
    mkdir -p "$step/temp" "$step/home"
    yq '.jobs[strenv(JOB)].steps[env(INDEX)].run' "$workflow" >"$step/run.sh"
    yq '.jobs[strenv(JOB)].steps[env(INDEX)].env // {} | to_entries[] | "export " + .key + "=" + (.value | tostring | @sh)' \
      "$workflow" >"$step/env.sh"
    if grep -qF "\${{" "$step/run.sh" "$step/env.sh"; then
      echo "::error::$label reads a workflow expression, which this fixture cannot fill"
      failed=$((failed + 1))
      continue
    fi

    served_before=$(wc -l <"$work/served")
    echo "::group::$label"
    if (
      cd "$repo"
      unset CARGO_HOME
      export DOWNLOAD_MIRROR=$mirror RUNNER_TEMP="$step/temp" HOME="$step/home" PATH="$work/bin:$PATH"
      export GITHUB_PATH="$step/path" GITHUB_OUTPUT="$step/output" GITHUB_ENV="$step/env"
      # shellcheck source=/dev/null
      . "$step/env.sh"
      bash --noprofile --norc -eo pipefail "$step/run.sh"
    ); then
      status=0
    else
      status=$?
    fi
    echo "::endgroup::"

    served=$(tail -n +"$((served_before + 1))" "$work/served")
    if [ "$status" -ne 0 ]; then
      echo "::error::$label exited $status"
      failed=$((failed + 1))
    elif [ -s "$work/refused" ]; then
      echo "::error::$label asked github.com for $(paste -sd ' ' "$work/refused") instead of the mirror"
      failed=$((failed + 1))
    elif [ -z "$served" ]; then
      echo "::error::$label downloaded nothing through the mirror"
      failed=$((failed + 1))
    elif wrong=$(grep -Ev "$arch_pattern" <<<"$served"); then
      echo "::error::$label downloaded another architecture's build on $RUNNER_ARCH: $wrong"
      failed=$((failed + 1))
    else
      echo "$label read through the mirror:"
      while read -r path; do
        echo "  $path"
      done <<<"$served"
    fi
    : >"$work/refused"
  done < <(
    yq '.jobs | keys | .[]' "$workflow" | while read -r job; do
      JOB=$job yq '.jobs[strenv(JOB)].steps // [] | to_entries[] | select((.value.run // "") | test("releases/download")) | .key' "$workflow" \
        | while read -r index; do echo "$job $index"; done
    done
  )
done

if [ "$steps" -eq 0 ]; then
  echo "::error::no workflow step downloads a release asset, so the fixture proved nothing"
  exit 1
fi
echo "$((steps - failed)) of $steps release download steps read through the mirror on $RUNNER_ARCH"
[ "$failed" -eq 0 ]
