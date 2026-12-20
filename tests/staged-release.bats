#!/usr/bin/env bats
# The steps go-semantic-release.yml's staged release adds to its semver job,
# against a scratch repository whose one commit the run was started for.

load "$HOME/.local/lib/bats-support/load.bash"
load "$HOME/.local/lib/bats-assert/load.bash"

setup() {
  load helpers
  clear_git_environment

  REPO="$BATS_TEST_TMPDIR/repo"
  git init --quiet --initial-branch=main "$REPO"
  export GITHUB_SHA
  GITHUB_SHA=$(commit "$REPO" "fix: first")
  cd "$REPO" || return 1

  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/github-output"
  touch "$GITHUB_OUTPUT"
}

@test "version: a re-run on a released commit builds that release's version" {
  lightweight_tag "$REPO" v1 "$GITHUB_SHA"
  lightweight_tag "$REPO" v1.4.0 "$GITHUB_SHA"
  run run_step go-semantic-release.yml semver tagged
  assert_success
  run cat "$GITHUB_OUTPUT"
  assert_output "version=1.4.0"
}

@test "publish: a release under a version other than the one built fails the step" {
  BUILT=1.4.0 CUT=1.5.0 DRY=false run run_step go-semantic-release.yml semver released
  assert_failure
  assert_output --partial "this run released v1.5.0, and stage build built v1.4.0"
  run cat "$GITHUB_OUTPUT"
  assert_output ""
}

@test "publish: a release an earlier attempt cut is read from its tag" {
  lightweight_tag "$REPO" v1.4.0 "$GITHUB_SHA"
  BUILT=1.4.0 CUT='' DRY=false run run_step go-semantic-release.yml semver released
  assert_success
  run cat "$GITHUB_OUTPUT"
  assert_output "version=1.4.0"
}
