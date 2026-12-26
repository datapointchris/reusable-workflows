#!/usr/bin/env bats
# webapp-deploy.yml's redeploy steps, against tests/github-api-stub.py standing
# in for both the Actions API and the deploy webhook. fixtures.yml cannot run
# this mode, because a called workflow's job reaches no stub.
#
# The signature is checked against Python's hmac, the way a receiver checks it,
# rather than against the step's own openssl.

load "$HOME/.local/lib/bats-support/load.bash"
load "$HOME/.local/lib/bats-assert/load.bash"

COMMIT=1111111111111111111111111111111111111111
EARLIER=2222222222222222222222222222222222222222

setup() {
  load helpers
  start_api_stub
  mkdir -p "$API_STATE/runs" "$API_STATE/jobs"

  export GITHUB_REPOSITORY=owner/demo
  export GITHUB_SHA=$COMMIT
  export GH_TOKEN=test-token
  export RELEASE_WORKFLOW=release.yml
  export BUILT_BY='[]'
  export WEBHOOK_URL="$GITHUB_API_URL/hooks/demo"
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/github-output"
  touch "$GITHUB_OUTPUT"
}

teardown() {
  stop_api_stub
}

redeploy() {
  run_step webapp-deploy.yml redeploy release || return 1
  RELEASE_RUN=$(sed -n 's/^run=//p' "$GITHUB_OUTPUT") run_step webapp-deploy.yml redeploy deliver
}

signature_a_receiver_expects() {
  python3 -I -c 'import hashlib, hmac, os, sys
print("sha256=" + hmac.new(os.environb[b"WEBHOOK_SECRET"], sys.stdin.buffer.read(), hashlib.sha256).hexdigest())' \
    <"$API_STATE/delivered"
}

@test "sends this commit's release run, signed under a key longer than SHA-256's block" {
  cat >"$API_STATE/runs/release.yml" <<EOF
[
  {"id": 90, "run_number": 9, "status": "completed", "conclusion": "success", "head_branch": "main", "head_sha": "$COMMIT"},
  {"id": 80, "run_number": 8, "status": "completed", "conclusion": "success", "head_branch": "main", "head_sha": "$EARLIER"}
]
EOF
  local secret
  secret=$(printf 'k%.0s' {1..100})
  WEBHOOK_SECRET=$secret run redeploy
  assert_success

  run cat "$API_STATE/delivered"
  assert_output "{\"action\":\"completed\",\"workflow_run\":{\"id\":90,\"conclusion\":\"success\",\"head_branch\":\"main\",\"head_sha\":\"$COMMIT\",\"path\":\".github/workflows/release.yml\"},\"repository\":{\"full_name\":\"owner/demo\",\"name\":\"demo\"}}"
  assert_equal "$(cat "$API_STATE/signature")" "$(WEBHOOK_SECRET=$secret signature_a_receiver_expects)"
  run grep -c '^GET .* Bearer test-token$' "$API_STATE/requests"
  assert_output 1
}

@test "walks back past a run that skipped the jobs that build the release" {
  cat >"$API_STATE/runs/release.yml" <<EOF
[
  {"id": 90, "run_number": 9, "status": "completed", "conclusion": "success", "head_branch": "main", "head_sha": "$COMMIT"},
  {"id": 80, "run_number": 8, "status": "completed", "conclusion": "success", "head_branch": "main", "head_sha": "$EARLIER"},
  {"id": 70, "run_number": 7, "status": "completed", "conclusion": "success", "head_branch": "main", "head_sha": "$EARLIER"}
]
EOF
  echo '[{"name": "deploy / Push the deploy directory", "conclusion": "skipped"}]' >"$API_STATE/jobs/90"
  echo '[{"name": "deploy / Push the deploy directory", "conclusion": "success"}]' >"$API_STATE/jobs/80"
  BUILT_BY='["deploy / Push the deploy directory"]' WEBHOOK_SECRET=short run redeploy
  assert_success

  run jq -c '.workflow_run | {id, head_sha}' "$API_STATE/delivered"
  assert_output "{\"id\":80,\"head_sha\":\"$EARLIER\"}"
  assert_equal "$(cat "$API_STATE/signature")" "$(WEBHOOK_SECRET=short signature_a_receiver_expects)"
}
