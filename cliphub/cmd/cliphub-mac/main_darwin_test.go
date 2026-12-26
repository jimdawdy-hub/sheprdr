package main

import (
	"context"
	"io"
	"strings"
	"testing"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/host"
)

func TestExplicitPushRequiresClickRevision(t *testing.T) {
	for input, valid := range map[string]bool{
		`{"kind":"send_at","target":"guest","revision":42}`: true,
		`{"kind":"send_at","target":"guest"}`:               false,
		`{"kind":"send","target":"guest"}`:                  false,
	} {
		ctx, cancel := context.WithCancel(t.Context())
		commands := make(chan host.Command, 1)
		readCommands(ctx, cancel, strings.NewReader(input), []string{"guest"}, commands)
		command, ok := <-commands
		cancel()
		if ok != valid || ok && (command.Revision == nil || *command.Revision != 42) {
			t.Errorf("unexpected clipboard push authorization for %s", input)
		}
	}
}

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
