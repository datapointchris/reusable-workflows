#!/usr/bin/env bats
# validate-stacks.yml's find step, for a push to main that merged a pull
# request, against a stand-in curl. The pull request's run of validate.yml
# tested a merge holding the pushed tree. A release lists that run's jobs two
# calls deep, under release.yml's validate job and the repository's own.

load "$HOME/.local/lib/bats-support/load.bash"
load "$HOME/.local/lib/bats-assert/load.bash"

MERGE=1111111111111111111111111111111111111111
BASE=2222222222222222222222222222222222222222
HEAD=3333333333333333333333333333333333333333
TESTED=4444444444444444444444444444444444444444
TREE=5555555555555555555555555555555555555555

setup() {
  load helpers
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cp "$BATS_TEST_DIRNAME/github-api-curl" "$BATS_TEST_TMPDIR/bin/curl"
  chmod +x "$BATS_TEST_TMPDIR/bin/curl"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export GITHUB_API_URL=https://api.github.com GITHUB_SERVER_URL=https://github.com
  export GITHUB_REPOSITORY=datapointchris/fixture GITHUB_SHA=$MERGE GH_TOKEN=a-token
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output" GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary"
  export FAKE_GITHUB_API="$BATS_TEST_TMPDIR/api.json"
  # A self-hosted caller, whose runner keeps its caches, so no changed file
  # makes every job run.
  export CACHE_KEY_FILES=
  for name in OWN_JOB WORKFLOW_FILE CANCEL_JOBS; do
    export "$name=$(NAME=$name yq '.jobs["already-passed"].steps[] | select(.id == "find") | .env[strenv(NAME)]' "$WORKFLOWS/validate-stacks.yml")"
  done
}

# Writes the API's answers, with the pull request's run listing the jobs given
# as a JSON array of [name, conclusion] pairs.
#
# Usage: answer_with_jobs <jobs>
answer_with_jobs() {
  jq -n --arg merge "$MERGE" --arg base "$BASE" --arg head "$HEAD" --arg tested "$TESTED" \
    --arg tree "$TREE" --argjson jobs "$1" '{
      "git/commits/\($merge)": {tree: {sha: $tree}, parents: [{sha: $base}, {sha: $head}]},
      "commits/\($merge)/pulls": [{head: {sha: $head}}],
      "actions/workflows/validate.yml/runs?head_sha=\($head)&status=success&per_page=100":
        {workflow_runs: [{id: 7, display_title: "feat: a change (tests \($tested))"}]},
      "git/commits/\($tested)": {tree: {sha: $tree}},
      "actions/runs/7/jobs?per_page=100":
        {jobs: [$jobs[] | {name: ("validate / validate / " + .[0]), conclusion: .[1]}]}
    }' >"$FAKE_GITHUB_API"
}

passed() {
  sed -n 's/^passed=//p' "$GITHUB_OUTPUT"
}

@test "a run whose every job passed under the caller's prefix skips every job" {
  answer_with_jobs "$(jq -n --arg own "$OWN_JOB" --arg cancel "${CANCEL_JOBS}go fails" \
    '[["Go tests and vulnerabilities", "success"], ["Pre-commit hooks", "success"], [$own, "skipped"], [$cancel, "skipped"]]')"
  run run_step validate-stacks.yml already-passed find
  assert_success
  assert_output --partial "so every other job skips"
  assert_equal "$(passed)" true
}

@test "a draft's run, whose every job skipped, skips nothing" {
  answer_with_jobs "$(jq -n --arg own "$OWN_JOB" '[["Go tests and vulnerabilities", "skipped"], [$own, "skipped"]]')"
  run run_step validate-stacks.yml already-passed find
  assert_success
  assert_output --partial "a job in it did not pass"
  assert_equal "$(passed)" false
}
