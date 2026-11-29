package remote

import (
	"context"
	"io"
	"net"
	"path/filepath"
	"testing"
	"time"
)

func TestRelayReturnsWhenSocketClosesDespiteOpenInput(t *testing.T) {
	path := filepath.Join(t.TempDir(), "relay.sock")
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	conn, err := net.DialUnix("unix", nil, listener.Addr().(*net.UnixAddr))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	server, err := listener.AcceptUnix()
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	reader, writer := io.Pipe()
	defer writer.Close()
	defer reader.Close()
	done := make(chan error, 1)
	go func() {
		done <- Relay(context.Background(), conn, RelayRequest{Origin: "mac", MaxBytes: 16}, reader, io.Discard)
	}()
	if _, err := ReadRelayRequest(server); err != nil {
		t.Fatal(err)
	}
	server.Close()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("relay waited on input after its registered owner disconnected")
	}
	if _, err := writer.Write([]byte("released")); err != nil {
		t.Fatalf("relay closed caller-owned input: %v", err)
	}
}
