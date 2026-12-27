package transport

import (
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip/session"
)

func TestSSHUsesFixedRelayAndSafeArguments(t *testing.T) {
	spec := RemoteSession{Target: "alex@desktop", Kind: session.X11, ID: "c12", Origin: "vm $(demo)", MaxBytes: 5000}
	args, err := SSHArguments(spec)
	if err != nil {
		t.Fatal(err)
	}
	final := []string{"--", "alex@desktop", `exec "$HOME/.local/bin/cliphub-linux" relay x11 c12 766d20242864656d6f29 5000`}
	if len(args) < len(final) || !reflect.DeepEqual(args[len(args)-len(final):], final) {
		t.Fatalf("unexpected ssh destination or remote command: %v", args)
	}
}

func TestSSHRejectsOptionsAndUnvalidatedRemoteArguments(t *testing.T) {
	tests := []RemoteSession{
		{Target: "-F", Kind: session.X11, Origin: "vm100", MaxBytes: 1},
		{Target: "alex@-oProxyCommand", Kind: session.X11, Origin: "vm100", MaxBytes: 1},
		{Target: "desktop other", Kind: session.X11, Origin: "vm100", MaxBytes: 1},
		{Target: "desktop", Kind: "wayland; printf hi", Origin: "vm100", MaxBytes: 1},
		{Target: "desktop", Kind: session.X11, ID: "../../x", Origin: "vm100", MaxBytes: 1},
		{Target: "desktop", Kind: session.X11, Origin: "vm100", MaxBytes: 1<<20 + 1},
		{Target: "desktop", Kind: session.X11, Origin: "", MaxBytes: 1},
	}
	for n, spec := range tests {
		if args, err := SSHArguments(spec); err == nil || len(args) != 0 {
			t.Errorf("unsafe destination or relay options were accepted for case %d", n)
		}
	}
}

func TestOpenSSHEffectiveHostKeyPolicy(t *testing.T) {
	ssh, err := exec.LookPath("ssh")
	if err != nil {
		t.Skip("OpenSSH is unavailable")
	}
	args, err := SSHArguments(RemoteSession{
		Target: "desktop", Kind: session.X11, Origin: "vm100", MaxBytes: 1,
	})
	if err != nil {
		t.Fatal(err)
	}
	config := filepath.Join(t.TempDir(), "ssh_config")
	if err := os.WriteFile(config, []byte("Host *\n  ForwardX11 yes\n  ForwardAgent yes\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	probe := exec.CommandContext(t.Context(), ssh, append([]string{"-G", "-F", config}, args...)...)
	out, err := probe.Output()
	if err != nil {
		t.Fatal(err)
	}
	settings := make(map[string]string)
	for _, line := range strings.Split(string(out), "\n") {
		key, value, present := strings.Cut(line, " ")
		if present {
			settings[key] = value
		}
	}
	for _, key := range []string{"stricthostkeychecking", "batchmode", "clearallforwardings"} {
		if settings[key] != "yes" && settings[key] != "true" {
			t.Errorf("effective OpenSSH setting %s = %q", key, settings[key])
		}
	}
	if settings["requesttty"] != "no" && settings["requesttty"] != "false" {
		t.Error("binary clipboard frames would pass through a tty")
	}
	for _, key := range []string{"forwardx11", "forwardagent"} {
		if settings[key] != "no" && settings[key] != "false" {
			t.Errorf("clipboard connection would use unrelated SSH forwarding %s = %q", key, settings[key])
		}
	}
}

func TestOpenSSHRejectsUntrustedLoopbackServer(t *testing.T) {
	port := os.Getenv("SHEPRDR_TEST_SSH_PORT")
	if port == "" {
		t.Skip("set SHEPRDR_TEST_SSH_PORT to a disposable loopback SSH server")
	}
	args, err := SSHArguments(RemoteSession{Target: "127.0.0.1", Kind: session.X11, Origin: "vm100", MaxBytes: 1})
	if err != nil {
		t.Fatal(err)
	}
	probe := exec.CommandContext(t.Context(), "/usr/bin/ssh", append([]string{
		"-F", os.DevNull, "-p", port,
		"-o", "UserKnownHostsFile=" + filepath.Join(t.TempDir(), "known_hosts"),
		"-o", "GlobalKnownHostsFile=" + os.DevNull,
	}, args...)...)
	probe.Env = append(os.Environ(), "LC_ALL=C")
	log, err := probe.CombinedOutput()
	if err == nil || !strings.Contains(string(log), "requested strict checking") ||
		!strings.Contains(string(log), "Host key verification failed") {
		t.Fatalf("expected host identity rejection before authentication: %v\n%s", err, log)
	}
}
