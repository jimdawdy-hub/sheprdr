//go:build linux

package wayland

import (
	"bytes"
	"context"
	"encoding/base64"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip"
)

func TestWaylandClipboardOnDisposableCompositor(t *testing.T) {
	display := filepath.Clean(os.Getenv("SHEPRDR_WAYLAND_TEST_DISPLAY"))
	if !strings.HasPrefix(display, "/tmp/") {
		t.Skip("set SHEPRDR_WAYLAND_TEST_DISPLAY to a disposable absolute socket under /tmp")
	}
	copyPath, err := exec.LookPath("wl-copy")
	if err != nil {
		t.Fatal(err)
	}
	pastePath, err := exec.LookPath("wl-paste")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()

	paste := func(args ...string) ([]byte, error) {
		cmd := exec.CommandContext(ctx, pastePath, args...)
		cmd.Env = append(os.Environ(), "WAYLAND_DISPLAY="+display)
		return cmd.Output()
	}
	copyText := func(mime string, data []byte) {
		t.Helper()
		copyCtx, cancelCopy := context.WithCancel(ctx)
		cmd := exec.CommandContext(copyCtx, copyPath, "--foreground", "--type", mime)
		cmd.Env = append(os.Environ(), "WAYLAND_DISPLAY="+display)
		cmd.Stdin = bytes.NewReader(data)
		if err := cmd.Start(); err != nil {
			cancelCopy()
			t.Fatal(err)
		}
		t.Cleanup(func() {
			cancelCopy()
			cmd.Wait()
		})
	}
	waitForText := func(expected []byte) {
		t.Helper()
		for ctx.Err() == nil {
			actual, err := paste("--no-newline")
			if err == nil && bytes.Equal(actual, expected) {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Fatal("the compositor did not serve the expected clipboard bytes")
	}

	copyText("text/plain;charset=utf-8", []byte("baseline"))
	waitForText([]byte("baseline"))
	board, err := Open(ctx, display, 1<<20)
	if err != nil {
		t.Fatal(err)
	}
	defer board.Close()
	expectNoWaylandChange(t, board)
	read := func(expected linuxclip.Change) {
		t.Helper()
		select {
		case change, open := <-board.Changes():
			if !open || change != expected {
				t.Fatal("unexpected Wayland clipboard revision or contents")
			}
		case <-ctx.Done():
			t.Fatal("Wayland clipboard event missing")
		}
	}

	payload := strings.Repeat("é", 1<<19)
	if err := board.Write(ctx, payload); err != nil {
		t.Fatal(err)
	}
	waitForText([]byte(payload))
	expectNoWaylandChange(t, board)

	slowPaste := exec.CommandContext(ctx, pastePath, "--no-newline")
	slowPaste.Env = append(os.Environ(), "WAYLAND_DISPLAY="+display)
	pasteOutput, err := slowPaste.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := slowPaste.Start(); err != nil {
		t.Fatal(err)
	}
	defer slowPaste.Wait()
	var prefix [1]byte
	if _, err := io.ReadFull(pasteOutput, prefix[:]); err != nil {
		t.Fatal(err)
	}
	// A clipboard reader can legitimately stop draining its output.
	time.Sleep(4 * time.Second)
	remainder, err := io.ReadAll(pasteOutput)
	if err != nil || !bytes.Equal(append(prefix[:], remainder...), []byte(payload)) {
		t.Fatalf("slow paste was truncated to %d bytes: %v", 1+len(remainder), err)
	}

	copyText("text/plain;charset=utf-8", []byte(payload))
	read(linuxclip.Change{})
	read(linuxclip.Change{Text: payload, PlainText: true})

	copyText("text/plain;charset=utf-8", []byte(payload+"x"))
	read(linuxclip.Change{})
	expectNoWaylandChange(t, board)

	image, err := base64.StdEncoding.DecodeString("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jE3EAAAAASUVORK5CYII=")
	if err != nil {
		t.Fatal(err)
	}
	copyText("image/png", image)
	read(linuxclip.Change{})
	expectNoWaylandChange(t, board)
	types, err := paste("--list-types")
	if err != nil || !bytes.Contains(types, []byte("image/png")) || bytes.Contains(types, []byte("text/plain")) {
		t.Fatal("the compositor did not retain the non-text clipboard")
	}
}

func expectNoWaylandChange(t *testing.T, board *Clipboard) {
	t.Helper()
	select {
	case <-board.Changes():
		t.Fatal("unexpected Wayland change")
	case <-time.After(220 * time.Millisecond):
	}
}

func TestOpenCancellationClosesAnUnresponsiveCompositorLink(t *testing.T) {
	socket := filepath.Join(t.TempDir(), "wayland")
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: socket, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	done := make(chan error, 1)
	go func() {
		peer, err := listener.AcceptUnix()
		if err != nil {
			done <- err
			return
		}
		defer peer.Close()
		if err := peer.SetReadDeadline(time.Now().Add(2 * time.Second)); err != nil {
			done <- err
			return
		}
		_, err = io.Copy(io.Discard, peer)
		done <- err
	}()
	ctx, cancel := context.WithTimeout(t.Context(), 150*time.Millisecond)
	defer cancel()
	if board, err := Open(ctx, socket, 16); err == nil {
		board.Close()
		t.Fatal("an unresponsive compositor was reported ready")
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("canceled Open did not close the display socket: %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("canceled Open left the display connection open")
	}
}
