#!/usr/bin/env bats
# image-build.yml's plan, OpenBao and cleanup steps, against tests/openbao-stub.py
# standing in for both GitHub's OIDC token endpoint and OpenBao. fixtures.yml
# runs the builds themselves on GitHub.

load "$HOME/.local/lib/bats-support/load.bash"
load "$HOME/.local/lib/bats-assert/load.bash"

setup() {
  load helpers
  STATE="$BATS_TEST_TMPDIR/openbao"
  mkdir -p "$STATE"
  echo '{}' >"$STATE/secrets.json"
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
  export DOCKER_CONFIG="$RUNNER_TEMP/docker"
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/github-output"
  mkdir -p "$DOCKER_CONFIG"
  touch "$GITHUB_OUTPUT"
  # The step the openbao step follows fetches this, at the workflow's commit.
  cp "$BATS_TEST_DIRNAME/../release/with-openbao-login" "$RUNNER_TEMP/with-openbao-login"
}

teardown() {
  kill "$STUB_PID" 2>/dev/null || true
}

# Each step reads its inputs from its env block. These take a variable set on
# the call, and an input's default otherwise.

# Usage: [PUSH=…] [UPLOAD_IMAGE=…] [REGISTRY=…] [OPENBAO_ROLE=…] plan <runner environment> <driver input>
plan() {
  IMAGE=ghcr.io/owner/demo PUSH=${PUSH:-false} UPLOAD_IMAGE=${UPLOAD_IMAGE:-false} CACHE_REF='' CHECK_RUN_ID=42 \
    REGISTRY=${REGISTRY:-} REGISTRY_USERNAME='' REGISTRY_PASSWORD_LOCATION='' \
    OPENBAO_ROLE=${OPENBAO_ROLE:-} BUILD_SECRETS='{}' \
    RUNNER_ENVIRONMENT=$1 DRIVER=$2 run_step image-build.yml build plan
}

# Usage: [BUILD_SECRETS=…] [REGISTRY_LOGIN=true REGISTRY=… REGISTRY_USERNAME=… REGISTRY_PASSWORD_LOCATION=…] openbao
openbao() {
  OPENBAO_ROLE=demo BUILD_SECRETS=${BUILD_SECRETS:-'{}'} REGISTRY_LOGIN=${REGISTRY_LOGIN:-false} \
    REGISTRY=${REGISTRY:-} REGISTRY_USERNAME=${REGISTRY_USERNAME:-} \
    REGISTRY_PASSWORD_LOCATION=${REGISTRY_PASSWORD_LOCATION:-} run_step image-build.yml build openbao
}

@test "plan: an empty driver takes docker on a self-hosted runner and docker-container on a GitHub-hosted one, and only upload-image names an artifact" {
  UPLOAD_IMAGE=true run plan self-hosted ''
  assert_success
  run plan github-hosted ''
  assert_success

  run grep -E '^(driver|cache-ref|artifact)=' "$GITHUB_OUTPUT"
  assert_output "driver=docker
cache-ref=ghcr.io/owner/demo:buildcache
artifact=image-42
driver=docker-container
cache-ref=ghcr.io/owner/demo:buildcache
artifact="
}

@test "plan: a push to a registry names each input it lacks before anything is built" {
  REGISTRY=10.0.0.1:5000 PUSH=true UPLOAD_IMAGE=true run plan self-hosted docker
  assert_failure
  assert_output "::error::a push to 10.0.0.1:5000 needs registry-username
::error::a push to 10.0.0.1:5000 needs openbao-registry-password as <path>#<field>
::error::reading from OpenBao needs openbao-role
::error::upload-image is for a build that does not push"
  [ ! -s "$GITHUB_OUTPUT" ]
}

@test "openbao: each build secret becomes a file the build mounts, and the registry login lands in the Docker config" {
  cat >"$STATE/secrets.json" <<'EOF'
{
  "github/data/demo/profiles": {"password": "profile-secret"},
  "github/data/demo/signing": {"key": "-----BEGIN KEY-----\nline-two\n-----END KEY-----"},
  "github/data/demo/registry": {"password": "registry-secret"}
}
EOF
  echo '{"auths": {"ghcr.io": {"auth": "Z2hjcg=="}}}' >"$DOCKER_CONFIG/config.json"
  BUILD_SECRETS='{"profiles_password": "github/data/demo/profiles#password", "signing_key": "github/data/demo/signing#key"}' \
    REGISTRY_LOGIN=true REGISTRY=10.0.0.1:5000 REGISTRY_USERNAME=demo-push \
    REGISTRY_PASSWORD_LOCATION=github/data/demo/registry#password run openbao
  assert_success
  auth=$(printf 'demo-push:registry-secret' | base64 -w0)
  for value in the-jwt the-openbao-token profile-secret -----BEGIN\ KEY----- line-two registry-secret "$auth"; do
    assert_line "::add-mask::$value"
  done

  secrets="$RUNNER_TEMP/image-build-secrets"
  run cat "$GITHUB_OUTPUT"
  assert_output "secret-files<<SECRET_FILES_END
profiles_password=$secrets/profiles_password
signing_key=$secrets/signing_key
SECRET_FILES_END"
  [ "$(cat "$secrets/profiles_password")" = profile-secret ]
  [ "$(cat "$secrets/signing_key")" = "$(printf -- '-----BEGIN KEY-----\nline-two\n-----END KEY-----')" ]
  [ "$(stat -c %a "$secrets/profiles_password")" = 600 ]
  run ls -A "$secrets"
  assert_output "profiles_password
signing_key"

  run jq -cS . "$DOCKER_CONFIG/config.json"
  assert_output "{\"auths\":{\"10.0.0.1:5000\":{\"auth\":\"$auth\"},\"ghcr.io\":{\"auth\":\"Z2hjcg==\"}}}"

  run jq -c . "$STATE/logins"
  assert_output '{"role":"demo","jwt":"the-jwt"}'
  run cat "$STATE/requests"
  assert_output "GET /token?api-version=2.0&audience=openbao bearer request-token
POST /v1/auth/github-actions/login None
GET /v1/github/data/demo/profiles the-openbao-token
GET /v1/github/data/demo/signing the-openbao-token
GET /v1/github/data/demo/registry the-openbao-token
POST /v1/auth/token/revoke-self the-openbao-token"
}

@test "openbao: a path the role cannot read fails the step and names it, and the token is still revoked" {
  BUILD_SECRETS='{"profiles_password": "github/data/other/profiles#password"}' run openbao
  assert_failure
  assert_line --partial "with-openbao-login: OpenBao did not read github/data/other/profiles as role demo"
  run tail -n 1 "$STATE/requests"
  assert_output "POST /v1/auth/token/revoke-self the-openbao-token"
}

@test "remove-secrets: the secret files and the registry's login go, and ghcr.io's login stays for its own logout" {
  mkdir -p "$RUNNER_TEMP/image-build-secrets"
  echo secret >"$RUNNER_TEMP/image-build-secrets/profiles_password"
  echo '{"auths": {"ghcr.io": {"auth": "Z2hjcg=="}, "10.0.0.1:5000": {"auth": "cmVn"}}}' >"$DOCKER_CONFIG/config.json"

  REGISTRY=10.0.0.1:5000 run run_step image-build.yml build remove-secrets
  assert_success
  [ ! -e "$RUNNER_TEMP/image-build-secrets" ]
  run jq -c . "$DOCKER_CONFIG/config.json"
  assert_output '{"auths":{"ghcr.io":{"auth":"Z2hjcg=="}}}'
}
