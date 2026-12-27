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
OLDEST=3333333333333333333333333333333333333333

setup() {
  load helpers
  start_api_stub
  mkdir -p "$API_STATE/runs" "$API_STATE/jobs"

  export GITHUB_REPOSITORY=owner/demo
  export GITHUB_SHA=$COMMIT
  export GH_TOKEN=test-token
  export RELEASE_WORKFLOW=release.yml
  export ALSO_REQUIRED='[]'
  export WEBHOOK_URL="$GITHUB_API_URL/hooks/demo"
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/github-output"
  touch "$GITHUB_OUTPUT"

  # The walk's name comes from its step, and the stub's job names from the
  # deploy job's own, so renaming one without the other fails here.
  DEPLOY_JOB_NAME=$(yq '.jobs.redeploy.steps[] | select(.id == "release") | .env.DEPLOY_JOB_NAME' "$WORKFLOWS/webapp-deploy.yml")
  export DEPLOY_JOB_NAME
  deploy_job=$(yq '.jobs.deploy.name' "$WORKFLOWS/webapp-deploy.yml")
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
  echo "[{\"name\": \"$deploy_job / $deploy_job\", \"conclusion\": \"success\"}]" >"$API_STATE/jobs/90"
  local secret
  secret=$(printf 'k%.0s' {1..100})
  WEBHOOK_SECRET=$secret run redeploy
  assert_success

  run cat "$API_STATE/delivered"
  assert_output "{\"action\":\"completed\",\"workflow_run\":{\"id\":90,\"conclusion\":\"success\",\"head_branch\":\"main\",\"head_sha\":\"$COMMIT\",\"path\":\".github/workflows/release.yml\"},\"repository\":{\"full_name\":\"owner/demo\",\"name\":\"demo\"}}"
  assert_equal "$(cat "$API_STATE/signature")" "$(WEBHOOK_SECRET=$secret signature_a_receiver_expects)"
  assert_equal "$(grep -c '^GET .* Bearer test-token$' "$API_STATE/requests")" "$(grep -c '^GET ' "$API_STATE/requests")"
}

# Run 90 is nomad's no-image push: GitHub lists a skipped calling job under its
# own name, with no called job. Run 80 pushed a deploy directory and failed the
# browser test nomad's receiver also requires. Run 70 is from before the switch.
@test "walks back past a skipped deploy and a failed required job to the run a receiver deployed" {
  cat >"$API_STATE/runs/release.yml" <<EOF
[
  {"id": 90, "run_number": 9, "status": "completed", "conclusion": "success", "head_branch": "main", "head_sha": "$COMMIT"},
  {"id": 80, "run_number": 8, "status": "completed", "conclusion": "failure", "head_branch": "main", "head_sha": "$EARLIER"},
  {"id": 70, "run_number": 7, "status": "completed", "conclusion": "success", "head_branch": "main", "head_sha": "$OLDEST"}
]
EOF
  echo "[{\"name\": \"$deploy_job\", \"conclusion\": \"skipped\"}]" >"$API_STATE/jobs/90"
  echo "[{\"name\": \"$deploy_job / $deploy_job\", \"conclusion\": \"success\"}, {\"name\": \"E2E Tests\", \"conclusion\": \"failure\"}]" >"$API_STATE/jobs/80"
  echo "[{\"name\": \"$deploy_job\", \"conclusion\": \"success\"}, {\"name\": \"E2E Tests\", \"conclusion\": \"success\"}]" >"$API_STATE/jobs/70"
  ALSO_REQUIRED='["E2E Tests"]' WEBHOOK_SECRET=short run redeploy
  assert_success

  run jq -c '.workflow_run | {id, head_sha}' "$API_STATE/delivered"
  assert_output "{\"id\":70,\"head_sha\":\"$OLDEST\"}"
  assert_equal "$(cat "$API_STATE/signature")" "$(WEBHOOK_SECRET=short signature_a_receiver_expects)"
}
