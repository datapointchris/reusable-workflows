//go:build !windows

// Package crossplatform is what fixtures.yml runs cross-platform.yml's go stack
// against. Windows compiles its own separator file, so a Windows leg that built
// the Unix file fails its test.
package crossplatform

const listSeparator = ':'
