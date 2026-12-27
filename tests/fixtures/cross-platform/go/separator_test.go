package crossplatform

import (
	"os"
	"testing"
)

func TestTheSeparatorIsThisPlatformsPathListSeparator(t *testing.T) {
	if listSeparator != os.PathListSeparator {
		t.Fatalf("listSeparator is %q, and this platform separates PATH with %q", listSeparator, os.PathListSeparator)
	}
}
