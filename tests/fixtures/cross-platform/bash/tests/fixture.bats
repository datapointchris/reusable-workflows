#!/usr/bin/env bats
# fixtures.yml runs cross-platform.yml's bash stack against this suite. It
# loads both helpers from where the stack installs them, so a helper missing
# there fails it.

load "$HOME/.local/lib/bats-support/load.bash"
load "$HOME/.local/lib/bats-assert/load.bash"

@test "date prints the epoch the same way under GNU and BSD" {
  run date -u +%s
  assert_success
  assert_output --regexp '^[0-9]+$'
}
