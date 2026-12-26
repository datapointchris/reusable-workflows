#!/usr/bin/env bats
# webapp-deploy.yml's OpenBao login step, against tests/openbao-stub.py standing
# in for both GitHub's OIDC token endpoint and OpenBao. fixtures.yml pushes to
# ghcr.io, which takes the job's token, so it never runs this step.

load "$HOME/.local/lib/bats-support/load.bash"
load "$HOME/.local/lib/bats-assert/load.bash"

setup() {
  load helpers
  STATE="$BATS_TEST_TMPDIR/openbao"
  mkdir -p "$STATE"
  python3 "$BATS_TEST_DIRNAME/openbao-stub.py" "$STATE" 3>&- &
  STUB_PID=$!
  local waited=0
  until [ -s "$STATE/port" ]; do
    [ "$waited" -lt 50 ] || return 1
    sleep 0.1
    waited=$((waited + 1))
  done
  local address
  address="http://127.0.0.1:$(cat "$STATE/port")"

  export BAO_ADDR=$address
  export ACTIONS_ID_TOKEN_REQUEST_URL="$address/token?api-version=2.0"
  export ACTIONS_ID_TOKEN_REQUEST_TOKEN=request-token
  export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner-temp"
  export DOCKER_CONFIG="$RUNNER_TEMP/webapp-deploy-docker"
  mkdir -p "$DOCKER_CONFIG"
  echo '{}' >"$DOCKER_CONFIG/config.json"
  # The step before this one fetches the script, at the workflow's commit.
  cp "$BATS_TEST_DIRNAME/../release/with-openbao-login" "$RUNNER_TEMP/with-openbao-login"
}

teardown() {
  kill "$STUB_PID" 2>/dev/null || true
}

@test "a push account's password from OpenBao, as budget and nomad read theirs, lands in the Docker config masked" {
  echo '{"github/data/demo/oci-artifacts": {"password": "registry-secret"}}' >"$STATE/secrets.json"
  OPENBAO_ROLE=demo REGISTRY=10.0.0.1:5000 REGISTRY_USERNAME=demo-push \
    REGISTRY_PASSWORD_LOCATION='github/data/demo/oci-artifacts#password' \
    run run_step webapp-deploy.yml deploy openbao
  assert_success
  auth=$(printf 'demo-push:registry-secret' | base64 -w0)
  for value in the-jwt the-openbao-token registry-secret "$auth"; do
    assert_line "::add-mask::$value"
  done

  run jq -c . "$DOCKER_CONFIG/config.json"
  assert_output "{\"auths\":{\"10.0.0.1:5000\":{\"auth\":\"$auth\"}}}"
  run tail -n 1 "$STATE/requests"
  assert_output "POST /v1/auth/token/revoke-self the-openbao-token"
}
