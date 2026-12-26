// Command fixture is what fixtures.yml builds: a goreleaser snapshot through
// go-semantic-release.yml, and release assets through go-release-assets.yml,
// whose check runs it for the version the linker set.
package main

import "fmt"

var version = "dev"

func main() {
	fmt.Println(version)
}
