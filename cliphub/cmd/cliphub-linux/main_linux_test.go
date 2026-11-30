package main

import (
	"testing"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip/session"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/remote"
)

func TestSSHRelayArguments(t *testing.T) {
	base := []string{"x11", "xrdp-12", "766d313030", "1048576"}
	kind, id, request, err := relayOptions(base)
	if err != nil || kind != session.X11 || id != "xrdp-12" ||
		request != (remote.RelayRequest{Origin: "vm100", MaxBytes: 1048576}) {
		t.Fatalf("relay arguments: %v %q %+v %v", kind, id, request, err)
	}
	_, id, _, err = relayOptions([]string{"wayland", "-", "766d313033", "1"})
	if err != nil || id != "" {
		t.Fatalf("single-owner selection: %q %v", id, err)
	}
	for index, bad := range []string{"unknown", "../other", "00", "1048577"} {
		args := append([]string(nil), base...)
		args[index] = bad
		if _, _, _, err := relayOptions(args); err == nil {
			t.Fatalf("accepted invalid relay field %d", index)
		}
	}
}
