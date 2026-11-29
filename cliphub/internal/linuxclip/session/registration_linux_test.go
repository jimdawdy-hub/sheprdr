package session

import (
	"context"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestRelayChoosesRequestedGraphicalSession(t *testing.T) {
	runtime := t.TempDir()
	alice := registerForTest(t, runtime, X11, "c1")
	registerForTest(t, runtime, X11, "c2")
	registerForTest(t, runtime, Wayland, "c3")

	ctx, cancel := context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	fromRelay, err := Dial(ctx, runtime, X11, "c1")
	if err != nil {
		t.Fatal(err)
	}
	defer fromRelay.Close()
	fromOwner, err := alice.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer fromOwner.Close()
	if _, err := io.WriteString(fromRelay, "sentinel"); err != nil {
		t.Fatal(err)
	}
	body := make([]byte, len("sentinel"))
	if _, err := io.ReadFull(fromOwner, body); err != nil || string(body) != "sentinel" {
		t.Fatalf("the intended graphical owner did not receive the test message: %v", err)
	}
}

func TestRejectAmbiguousSession(t *testing.T) {
	runtime := t.TempDir()
	registerForTest(t, runtime, X11, "c1")
	registerForTest(t, runtime, X11, "c2")
	wayland := registerForTest(t, runtime, Wayland, "c3")

	if conn, err := Dial(t.Context(), runtime, X11, ""); !errors.Is(err, ErrAmbiguousSession) {
		if conn != nil {
			conn.Close()
		}
		t.Fatalf("two X11 owners did not fail closed: %v", err)
	}
	waylandConn, err := Dial(t.Context(), runtime, Wayland, "")
	if err != nil {
		t.Fatalf("X11 ambiguity affected the Wayland owner: %v", err)
	}
	waylandConn.Close()
	if err := wayland.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := Dial(t.Context(), runtime, Wayland, ""); !errors.Is(err, ErrNoSession) {
		t.Fatalf("logged-out session remained discoverable: %v", err)
	}
}

func TestStaleSocketNeverWins(t *testing.T) {
	runtime := t.TempDir()
	live := registerForTest(t, runtime, X11, "active")
	stalePath := filepath.Join(runtime, "sheprdr", "x11-old.sock")
	stale, err := net.ListenUnix("unix", &net.UnixAddr{Name: stalePath, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	stale.SetUnlinkOnClose(false)
	if err := stale.Close(); err != nil {
		t.Fatal(err)
	}
	conn, err := Dial(t.Context(), runtime, X11, "")
	if err != nil {
		t.Fatalf("a dead Unix socket made the only live registration ambiguous: %v", err)
	}
	defer conn.Close()
	request, err := live.Accept()
	if err != nil {
		t.Fatal(err)
	}
	request.Close()

	registerForTest(t, runtime, X11, "old")
	if _, err := Register(runtime, X11, "old"); !errors.Is(err, ErrAlreadyRegistered) {
		t.Fatalf("duplicate owner was allowed: %v", err)
	}
}

func TestRejectUnsafeRuntimeDirectory(t *testing.T) {
	runtime := t.TempDir()
	if err := os.Chmod(runtime, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := Register(runtime, X11, "c1"); err == nil {
		t.Fatal("graphical owner used a runtime directory accessible to other users")
	}
	if _, err := Dial(t.Context(), runtime, X11, ""); err == nil {
		t.Fatal("relay used a runtime directory accessible to other users")
	}
	if err := os.Chmod(runtime, 0o700); err != nil {
		t.Fatal(err)
	}
	target := t.TempDir()
	if err := os.Symlink(target, filepath.Join(runtime, "sheprdr")); err != nil {
		t.Fatal(err)
	}
	if _, err := Register(runtime, X11, "c1"); err == nil {
		t.Fatal("graphical owner followed a symlink at the socket directory")
	}
	if _, err := Register(target, X11, "../c1"); err == nil {
		t.Fatal("graphical owner accepted a path as a session ID")
	}
}

func registerForTest(t *testing.T, runtime string, kind Kind, id string) *Registration {
	t.Helper()
	if err := os.Chmod(runtime, 0o700); err != nil {
		t.Fatal(err)
	}
	owner, err := Register(runtime, kind, id)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { owner.Close() })
	return owner
}
