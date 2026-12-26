//go:build !windows

// Package crossplatform is what fixtures.yml runs cross-platform.yml's go stack
// against. Each operating system compiles its own separator file, so a leg
// that ran another leg's code fails its test.
package crossplatform

const listSeparator = ':'
