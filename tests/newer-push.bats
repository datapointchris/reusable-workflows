#!/usr/bin/env bats
# Each workflow's `tip` step, against a bare repository as origin, then the
# line its `outcome` step prints for what the run did.
#
# The repository has two commits. FIRST is an earlier push, and SECOND is the
# one after it, which is where origin's main sits. Each test names the commit
# the run was started for.

load "$HOME/.local/lib/bats-support/load.bash"
load "$HOME/.local/lib/bats-assert/load.bash"

setup() {
  load helpers
  clear_git_environment

  ORIGIN="$BATS_TEST_TMPDIR/origin.git"
  REPO="$BATS_TEST_TMPDIR/repo"
  git init --quiet --bare "$ORIGIN"
  git init --quiet --initial-branch=main "$REPO"
  git -C "$REPO" remote add origin "$ORIGIN"
  FIRST=$(commit "$REPO" "feat: first")
  SECOND=$(commit "$REPO" "fix: second")
  git -C "$REPO" push --quiet origin main
  cd "$REPO" || return 1

  export GITHUB_REF=refs/heads/main
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/github-output"
  touch "$GITHUB_OUTPUT"

  # A caller whose version is the tag. A test of one that writes its version
  # into a file replaces this.
  export PYPROJECT="$BATS_TEST_TMPDIR/pyproject.toml"
  export CONFIG="$BATS_TEST_TMPDIR/semantic-release.json"
  echo '[tool.semantic_release]' >"$PYPROJECT"
  stub_uv
}

# Usage: step_output <name>
step_output() {
  sed -n "s/^$1=//p" "$GITHUB_OUTPUT"
}

# Prints what a run's outcome step does. semantic-release cuts the version only
# where the tip step lets it, and an empty one stands for finding none to cut.
#
# Usage: go_run <run's commit> [version semantic-release cuts]
go_run() {
  export GITHUB_SHA=$1
  run_step go-semantic-release.yml semver tip >/dev/null || return 1
  local superseded version=${2:-}
  superseded=$(step_output superseded)
  [ -z "$superseded" ] || version=
  SUPERSEDED=$superseded VERSION=$version run_step go-semantic-release.yml semver outcome
}

# The same for the Python workflow. python-semantic-release names the last
# release's tag where it cuts none.
#
# Usage: python_run <run's commit> <tag python-semantic-release names>
python_run() {
  export GITHUB_SHA=$1
  run_step python-semantic-release.yml release config || return 1
  VERSION_COMMIT=$(step_output version_commit) TAG_PATTERN=$(step_output tag_pattern) \
    run_step python-semantic-release.yml release tip >/dev/null || return 1
  local superseded tag=$2
  superseded=$(step_output superseded)
  if [ -n "$superseded" ]; then
    tag=
  elif ! git rev-parse --quiet --verify "refs/tags/$tag" >/dev/null; then
    annotated_tag "$REPO" "$tag" "$1"
  fi
  SUPERSEDED=$superseded TAG=$tag run_step python-semantic-release.yml release outcome
}

# The same for go-release-assets.yml, whose caller worked out the tag.
#
# Usage: assets_run <run's commit> <tag>
assets_run() {
  export GITHUB_SHA=$1
  TAG=$2 run_step go-release-assets.yml publish tip >/dev/null || return 1
  SUPERSEDED=$(step_output superseded) TAG=$2 run_step go-release-assets.yml publish outcome
}

# Usage: assert_outcome <what the run did>
assert_outcome() {
  assert_success
  assert_output "release-outcome: $1
::notice::release-outcome: $1"
}

# Pushes a commit that changes a workflow file, which GitHub refuses
# GITHUB_TOKEN a tag behind.
push_workflow_change() {
  mkdir -p "$REPO/.github/workflows"
  echo "name: changed" >"$REPO/.github/workflows/changed.yml"
  git -C "$REPO" add .github/workflows/changed.yml
  commit "$REPO" "ci: change a workflow" >/dev/null
  git -C "$REPO" push --quiet origin main
}

# Whether a step runs, from its own if: and the values handed here. A name not
# given is empty, as an unset output is.
#
# Usage: step_runs <workflow file> <job> <step id> [<name>=<value>]...
step_runs() {
  local condition
  condition=$(JOB="$2" ID="$3" yq '.jobs[strenv(JOB)].steps[] | select(.id == strenv(ID)) | .if' "$WORKFLOWS/$1")
  python3 - "$condition" "${@:4}" <<'EOF'
import re, sys

values = dict(pair.split("=", 1) for pair in sys.argv[2:])
condition = sys.argv[1].strip().removeprefix("${{").removesuffix("}}")
condition = re.sub(r"\b(?:inputs|steps|needs)\.[\w.-]+", lambda name: repr(values.get(name[0], "")), condition)
condition = re.sub(r"!(?!=)", " not ", condition.replace("||", " or ").replace("&&", " and "))
sys.exit(not eval(condition.strip()))
EOF
}

@test "go: a run the branch has moved past releases its own commit where no workflow changed" {
  run go_run "$FIRST" 0.1.0
  assert_outcome "published v0.1.0"
}

@test "go: a run past a workflow change leaves the release to the newer push" {
  # A major tag names no version, so it does not hold the run.
  lightweight_tag "$REPO" v1 "$FIRST"
  push_workflow_change
  run go_run "$FIRST" 0.1.0
  assert_outcome "left to a newer push"
}

@test "go: a re-run finishing its own tag goes on after a workflow change" {
  lightweight_tag "$REPO" v0.1.0 "$FIRST"
  push_workflow_change
  run go_run "$FIRST"
  assert_outcome "published v0.1.0"
}

@test "go: a re-run of a commit a newer release holds leaves that release alone" {
  lightweight_tag "$REPO" v0.1.0 "$SECOND"
  run go_run "$FIRST" 0.1.1
  assert_outcome "left to a newer push"
}

@test "go: one job of each release says what it did, staged or whole" {
  export GITHUB_SHA=$SECOND
  semver=(go-semantic-release.yml semver outcome)
  cut=steps.semrel.outputs.version=0.1.0

  run step_runs "${semver[@]}" inputs.stage=version
  assert_success
  SUPERSEDED='' VERSION='' run run_step "${semver[@]}"
  assert_outcome "nothing to release"

  run step_runs "${semver[@]}" inputs.stage=version "$cut"
  assert_failure
  run step_runs "${semver[@]}" inputs.stage=version steps.tagged.outputs.version=0.1.0
  assert_failure

  run step_runs "${semver[@]}" inputs.stage=publish inputs.goreleaser=true "$cut"
  assert_success
  SUPERSEDED='' VERSION=0.1.0 run run_step "${semver[@]}"
  assert_outcome "published v0.1.0"

  run step_runs "${semver[@]}" inputs.stage=publish inputs.goreleaser=true
  assert_success
  SUPERSEDED=true VERSION='' run run_step "${semver[@]}"
  assert_outcome "left to a newer push"

  run step_runs "${semver[@]}" "$cut"
  assert_success
  run step_runs "${semver[@]}" inputs.goreleaser=true
  assert_success
  run step_runs "${semver[@]}" inputs.goreleaser=true "$cut"
  assert_failure
  VERSION=0.1.0 run run_step go-semantic-release.yml goreleaser outcome
  assert_outcome "published v0.1.0"
}

@test "python: a run the branch has moved past releases its own commit where no workflow changed" {
  run python_run "$FIRST" v0.1.0
  assert_outcome "published v0.1.0"
}

@test "python: a run past a workflow change leaves the release to the newer push" {
  push_workflow_change
  run python_run "$FIRST" v0.1.0
  assert_outcome "left to a newer push"
}

@test "python: a run the branch has moved past leaves a version file's release to the newer push" {
  echo 'version_variables = ["README.md:rev:tf"]' >>"$PYPROJECT"
  run python_run "$FIRST" v0.1.0
  assert_outcome "left to a newer push"
}

@test "python: a re-run finishing the tag on its version commit goes on" {
  # The failed attempt committed the version onto FIRST and tagged that.
  echo 'version_variables = ["README.md:rev:tf"]' >>"$PYPROJECT"
  annotated_tag "$REPO" v0.1.0 "$SECOND"
  run python_run "$FIRST" v0.1.0
  assert_outcome "published v0.1.0"
}

@test "python: a re-run finishing a tag at its own commit goes on after a workflow change" {
  annotated_tag "$REPO" v0.1.0 "$FIRST"
  push_workflow_change
  run python_run "$FIRST" v0.1.0
  assert_outcome "published v0.1.0"
}

@test "python: a re-run of a commit a newer release holds leaves that release alone" {
  # SECOND sits directly on FIRST, where a version commit would. This caller
  # writes none, so SECOND is a newer push.
  annotated_tag "$REPO" v0.1.0 "$SECOND"
  run python_run "$FIRST" v0.1.1
  assert_outcome "left to a newer push"
}

@test "python: a run whose commits call for no version says so" {
  annotated_tag "$REPO" v0.1.0 "$FIRST"
  run python_run "$SECOND" v0.1.0
  assert_outcome "nothing to release"
}

@test "assets: a run the branch has moved past releases its own commit, whatever another stream tagged" {
  lightweight_tag "$REPO" v0.4.0 "$SECOND"
  run assets_run "$FIRST" cli/v0.1.0
  assert_outcome "published cli/v0.1.0"
}

@test "assets: a run past a workflow change leaves the release to the newer push" {
  push_workflow_change
  run assets_run "$FIRST" cli/v0.1.0
  assert_outcome "left to a newer push"
}

@test "assets: a re-run finishing its own tag goes on after a workflow change" {
  lightweight_tag "$REPO" cli/v0.1.0 "$FIRST"
  push_workflow_change
  run assets_run "$FIRST" cli/v0.1.0
  assert_outcome "published cli/v0.1.0"
}

@test "assets: a re-run of a commit a newer release of its stream holds leaves that release alone" {
  lightweight_tag "$REPO" cli/v0.1.0 "$SECOND"
  run assets_run "$FIRST" cli/v0.1.1
  assert_outcome "left to a newer push"
}

@test "the release and finish steps skip a superseded run" {
  run step_runs go-release-assets.yml publish publish steps.tip.outputs.superseded=true
  assert_failure
  superseded=steps.tip.outputs.superseded=true
  run step_runs go-semantic-release.yml semver semrel "$superseded"
  assert_failure
  run step_runs go-semantic-release.yml semver finish "$superseded"
  assert_failure
  run step_runs python-semantic-release.yml release release "$superseded"
  assert_failure
  run step_runs python-semantic-release.yml release finish "$superseded" steps.release.outputs.released=false
  assert_failure
}
