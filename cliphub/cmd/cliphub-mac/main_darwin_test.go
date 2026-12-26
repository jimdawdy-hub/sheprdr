package main

import (
	"io"
	"strings"
	"testing"
)

func TestHelperAcceptsOneWayModeAndRejectsDisabledBeforeOpeningClipboard(t *testing.T) {
	for mode, want := range map[string]string{
		"mac_to_guest": "invalid clipboard peer ID",
		"none":         "invalid clipboard helper configuration",
	} {
		// A duplicate ID stops validation before any pasteboard or SSH access.
		err := run(t.Context(), []string{"--mode", mode, "--local", "mac", "--peer", `{"id":"mac"}`},
			strings.NewReader(""), io.Discard)
		if err == nil || err.Error() != want {
			t.Errorf("mode %q reached wrong validation step: %v", mode, err)
		}
	}
}
