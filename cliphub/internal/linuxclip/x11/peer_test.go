//go:build linux

package x11

import (
	"bufio"
	"bytes"
	"context"
	"fmt"
	"io"
	"math/rand"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// The suite exercises the backend against an independent C/Xlib peer
// (testdata/xclippeer.c) on a disposable X server. Set
// SHEPRDR_X11_TEST_DISPLAY to a scratch display, or leave it unset and
// the suite starts its own Xvfb when one is in PATH. With neither, the
// X tests skip (pure-logic tests still run).

var (
	peerOnce   sync.Once
	peerBin    string
	peerBuildE error
)

func peerPath(t *testing.T) string {
	t.Helper()
	peerOnce.Do(func() {
		dir, err := os.MkdirTemp("", "sheprdr-xclippeer")
		if err != nil {
			peerBuildE = err
			return
		}
		peerBin = filepath.Join(dir, "xclippeer")
		cmd := exec.Command("cc", "-o", peerBin,
			filepath.Join("testdata", "xclippeer.c"))
		pkgc, perr := exec.Command("pkg-config", "--cflags", "--libs", "x11").
			Output()
		if perr != nil {
			peerBuildE = fmt.Errorf("pkg-config x11: %w", perr)
			return
		}
		cmd.Args = append(cmd.Args, strings.Fields(string(pkgc))...)
		var stderr bytes.Buffer
		cmd.Stderr = &stderr
		if err := cmd.Run(); err != nil {
			peerBuildE = fmt.Errorf("cc xclippeer: %w: %s", err, stderr.String())
		}
	})
	if peerBuildE != nil {
		t.Skipf("cannot build xclippeer: %v", peerBuildE)
	}
	return peerBin
}

// startDisplay returns a display usable by Open, or skips. When the
// environment provides one it is reused; otherwise a private Xvfb is
// started and torn down with the test.
func startDisplay(t *testing.T) string {
	t.Helper()
	if d := os.Getenv("SHEPRDR_X11_TEST_DISPLAY"); d != "" {
		// Each test tears down its own peers. Other clients may share this server.
		return d
	}
	xvfb, err := exec.LookPath("Xvfb")
	if err != nil {
		t.Skip("no SHEPRDR_X11_TEST_DISPLAY and no Xvfb in PATH")
	}
	for try := 0; try < 20; try++ {
		n := 80 + rand.Intn(110)
		disp := fmt.Sprintf(":%d", n)
		lock := fmt.Sprintf("/tmp/.X%d-lock", n)
		sock := fmt.Sprintf("/tmp/.X11-unix/X%d", n)
		if _, err := os.Stat(lock); err == nil {
			continue
		}
		cmd := exec.Command(xvfb, disp, "-screen", "0", "1024x768x24",
			"-nolisten", "tcp")
		if err := cmd.Start(); err != nil {
			continue
		}
		stopped := false
		t.Cleanup(func() {
			if !stopped {
				cmd.Process.Kill()
				cmd.Wait()
			}
			os.Remove(lock)
			os.Remove(sock)
		})
		deadline := time.Now().Add(5 * time.Second)
		for time.Now().Before(deadline) {
			if _, err := os.Stat(sock); err == nil {
				return disp
			}
			time.Sleep(50 * time.Millisecond)
		}
		cmd.Process.Kill()
		cmd.Wait()
		stopped = true
	}
	t.Skip("could not start a private Xvfb")
	return ""
}

type peerProc struct {
	t    *testing.T
	cmd  *exec.Cmd
	in   io.WriteCloser
	out  *bufio.Scanner
	mu   sync.Mutex
	reqs []string
}

// startPeer launches `xclippeer own`, waits for OWNED, and streams REQ
// target lines into reqs for assertions.
func startPeer(t *testing.T, disp string, args ...string) *peerProc {
	t.Helper()
	peer := peerPath(t)
	cmd := exec.Command(peer, append([]string{"-d", disp, "own"}, args...)...)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	p := &peerProc{t: t, cmd: cmd, in: stdin, out: bufio.NewScanner(stdout)}
	if !p.waitLine(stdout, "OWNED", 5*time.Second) {
		p.kill()
		t.Fatalf("peer never reported OWNED: stderr=%s", stderr.String())
	}
	go func() {
		for p.out.Scan() {
			line := p.out.Text()
			if strings.HasPrefix(line, "REQ ") {
				p.mu.Lock()
				p.reqs = append(p.reqs, strings.TrimPrefix(line, "REQ "))
				p.mu.Unlock()
			}
		}
	}()
	t.Cleanup(p.kill)
	return p
}

func (p *peerProc) waitLine(stdout io.Closer, want string, d time.Duration) bool {
	// A silent peer can block Scan indefinitely. Closing its pipe interrupts the read.
	timer := time.AfterFunc(d, func() { stdout.Close() })
	for p.out.Scan() {
		if p.out.Text() == want {
			return timer.Stop()
		}
	}
	timer.Stop()
	return false
}

func (p *peerProc) requestedTargets() []string {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]string(nil), p.reqs...)
}

func (p *peerProc) exit() {
	p.in.Write([]byte("X\n"))
	p.in.Close()
	done := make(chan error, 1)
	go func() { done <- p.cmd.Wait() }()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		p.kill()
	}
}

func (p *peerProc) kill() {
	if p.cmd.Process != nil {
		p.cmd.Process.Kill()
	}
	p.cmd.Wait()
}

// peerRead runs `xclippeer read` and returns its status token and byte
// count ("GOT 5" -> "GOT", 5).
func peerRead(t *testing.T, disp string) (string, int) {
	t.Helper()
	peer := peerPath(t)
	cmd := exec.Command(peer, "-d", disp, "read")
	var stdout bytes.Buffer
	cmd.Stdout = &stdout
	err := cmd.Run()
	out := strings.TrimSpace(stdout.String())
	if err != nil && out == "" {
		t.Fatalf("peer read failed: %v", err)
	}
	var n int
	var tok string
	if _, e := fmt.Sscanf(out, "GOT %d", &n); e == nil {
		return "GOT", n
	}
	tok = out
	return tok, -1
}

func payload(n int) string {
	b := make([]byte, n)
	for i := range b {
		b[i] = byte('a' + i%26)
	}
	return string(b)
}

func openT(t *testing.T, disp string, max int) *Clipboard {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	c, err := Open(ctx, disp, max)
	if err != nil {
		t.Fatalf("Open(%s): %v", disp, err)
	}
	t.Cleanup(func() {
		if err := c.Close(); err != nil {
			t.Errorf("Close: %v", err)
		}
	})
	return c
}

func nextChange(t *testing.T, c *Clipboard, d time.Duration) (string, bool) {
	t.Helper()
	timeout := time.After(d)
	for {
		select {
		case change, ok := <-c.Changes():
			if !ok || change.PlainText {
				return change.Text, ok
			}
		case <-timeout:
			return "", false
		}
	}
}

func expectNoChange(t *testing.T, c *Clipboard, d time.Duration, what string) {
	t.Helper()
	if _, ok := nextChange(t, c, d); ok {
		t.Fatalf("%s: unexpected text change", what)
	}
}

// --- tests ---

func TestInjectedDisplayLeavesOtherClientsAlone(t *testing.T) {
	// Catch both the old read probe and a broad process kill without accessing X.
	dir := t.TempDir()
	original := peerPath(t)
	t.Cleanup(func() { peerBin = original })
	peerBin = filepath.Join(dir, "xclippeer")
	t.Setenv("PATH", dir)
	t.Setenv("SHEPRDR_X11_TEST_DISPLAY", ":9")
	for _, name := range []string{"xclippeer", "pkill"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("#!/bin/sh\n: > \"$0.called\"\n"), 0700); err != nil {
			t.Fatal(err)
		}
	}
	if got := startDisplay(t); got != ":9" {
		t.Fatalf("display = %q, want :9", got)
	}
	for _, name := range []string{"xclippeer", "pkill"} {
		if _, err := os.Stat(filepath.Join(dir, name+".called")); !os.IsNotExist(err) {
			t.Errorf("selecting the display must not invoke %s: %v", name, err)
		}
	}
}

func TestPeerReadinessTimeoutWithSilentPipe(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	p := peerProc{out: bufio.NewScanner(r)}
	done := make(chan bool, 1)
	go func() { done <- p.waitLine(r, "OWNED", 20*time.Millisecond) }()
	select {
	case ready := <-done:
		if ready {
			t.Fatal("silent peer reported ready")
		}
	case <-time.After(time.Second):
		t.Fatal("readiness check stayed blocked on the open pipe after its deadline")
	}
}

func TestExternalChangeReceived(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	peer := startPeer(t, disp, "-bytes", "11")
	got, ok := nextChange(t, c, 5*time.Second)
	if !ok {
		t.Fatal("no change delivered after peer acquired CLIPBOARD")
	}
	if got != payload(11) {
		t.Fatalf("change = %q, want %q", got, payload(11))
	}
	_ = peer
}

func TestNoInitialReplay(t *testing.T) {
	disp := startDisplay(t)
	peer := startPeer(t, disp, "-bytes", "9")
	c := openT(t, disp, 1<<20)
	expectNoChange(t, c, 700*time.Millisecond, "after Open with existing owner")
	_ = peer
}

func TestOwnWriteNotEchoed(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := c.Write(ctx, "written by sheprdr"); err != nil {
		t.Fatalf("Write: %v", err)
	}
	expectNoChange(t, c, 700*time.Millisecond, "after own Write")
	// The external peer must be able to read exactly what we wrote.
	tok, n := peerRead(t, disp)
	if tok != "GOT" || n != len("written by sheprdr") {
		t.Fatalf("peer read after Write: %s %d, want GOT %d",
			tok, n, len("written by sheprdr"))
	}
}

func TestLargeExternalIncr(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	startPeer(t, disp, "-bytes", "400000")
	got, ok := nextChange(t, c, 30*time.Second)
	if !ok {
		t.Fatal("no change delivered for 400 KB INCR payload")
	}
	if got != payload(400000) {
		t.Fatalf("INCR payload mismatch: len=%d want 400000 (same=%v)",
			len(got), got == payload(400000))
	}
}

func TestOversizeReadsDoNotPublishTruncatedText(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1024)
	startPeer(t, disp, "-bytes", "5000")
	expectNoChange(t, c, 400*time.Millisecond, "over-limit property")
	startPeer(t, disp, "-bytes", "400000")
	expectNoChange(t, c, 400*time.Millisecond, "over-limit INCR transfer")
	startPeer(t, disp, "-bytes", "1024")
	if got, ok := nextChange(t, c, 3*time.Second); !ok || got != payload(1024) {
		t.Fatalf("exact-limit selection: len=%d, available=%v", len(got), ok)
	}
}

func TestOutboundLargeWriteServesIncr(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	big := payload(300000)
	if err := c.Write(ctx, big); err != nil {
		t.Fatalf("Write big: %v", err)
	}
	tok, n := peerRead(t, disp)
	if tok != "GOT" || n != len(big) {
		t.Fatalf("peer INCR read of our write: %s %d, want GOT %d",
			tok, n, len(big))
	}
}

func TestNonTextOwnerIgnored(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	peer := startPeer(t, disp, "-bytes", "10", "-non-text")
	select {
	case change, open := <-c.Changes():
		if !open || change.PlainText {
			t.Fatal("expected a revision-only change for a non-text selection")
		}
	case <-time.After(time.Second):
		t.Fatal("non-text selection did not invalidate previous revisions")
	}
	expectNoChange(t, c, 1500*time.Millisecond, "non-text owner")
	// We must have probed the text targets and accepted the refusal,
	// never requesting or answering any non-text target of theirs.
	found := map[string]bool{}
	for _, tgt := range peer.requestedTargets() {
		found[tgt] = true
	}
	if !found["UTF8_STRING"] || !found["STRING"] {
		t.Fatalf("expected UTF8_STRING and STRING probes, got %v",
			peer.requestedTargets())
	}
}

func TestEmptySelectionDelivered(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	startPeer(t, disp, "-bytes", "0")
	got, ok := nextChange(t, c, 5*time.Second)
	if !ok {
		t.Fatal("no change delivered for empty selection")
	}
	if got != "" {
		t.Fatalf("empty selection change = %q, want \"\"", got)
	}
}

func TestSelectionRequestedBeforeOwnerConfirmation(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	peer := startPeer(t, disp, "-bytes", "0", "-queue-request")
	select {
	case change, open := <-c.Changes():
		if !open || change.PlainText {
			t.Fatal("expected ownership revision before empty text")
		}
	case <-time.After(time.Second):
		t.Fatal("missing ownership revision")
	}
	if got, ok := nextChange(t, c, 5*time.Second); !ok || got != "" {
		t.Fatalf("queued selection: text=%q available=%v served=%v", got, ok, peer.requestedTargets())
	}
}

func TestRepeatContentDelivered(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	p1 := startPeer(t, disp, "-bytes", "7")
	if _, ok := nextChange(t, c, 5*time.Second); !ok {
		t.Fatal("first peer change missing")
	}
	p1.exit()
	expectNoChange(t, c, 250*time.Millisecond, "released clipboard owner")
	p2 := startPeer(t, disp, "-bytes", "7") // identical content
	got, ok := nextChange(t, c, 5*time.Second)
	if !ok || got != payload(7) {
		t.Fatalf("repeat-content change = %q ok=%v, want %q", got, ok, payload(7))
	}
	_ = p2
}

func TestRapidSupersededChanges(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	startPeer(t, disp, "-bytes", "3")
	if _, ok := nextChange(t, c, 5*time.Second); !ok {
		t.Fatal("baseline change missing")
	}
	pb := startPeer(t, disp, "-bytes", "83") // supersedes A mid/no-fetch
	pc := startPeer(t, disp, "-bytes", "133")
	last := ""
	seen := 0
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		s, ok := nextChange(t, c, 2*time.Second)
		if !ok {
			break
		}
		seen++
		last = s
		if last == payload(133) {
			break
		}
	}
	if last != payload(133) {
		t.Fatalf("final change = %x…, want payload(133); seen=%d", last, seen)
	}
	for _, s := range []string{payload(3)} {
		if last == s {
			t.Fatal("stale superseded content delivered as final")
		}
	}
	_, _ = pb, pc
}

func TestWriteLimitsAndUTF8(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 16)
	ctx := context.Background()
	if err := c.Write(ctx, payload(17)); err != ErrTextTooLong {
		t.Errorf("oversize Write: got %v, want ErrTextTooLong", err)
	}
	if err := c.Write(ctx, "bad\xffbyte"); err != ErrInvalidUTF8 {
		t.Errorf("invalid UTF-8 Write: got %v, want ErrInvalidUTF8", err)
	}
}

func TestCloseIdempotentAndChangesClosed(t *testing.T) {
	disp := startDisplay(t)
	c := openT(t, disp, 1<<20)
	if err := c.Close(); err != nil {
		t.Fatalf("first Close: %v", err)
	}
	if err := c.Close(); err != nil {
		t.Fatalf("second Close: %v", err)
	}
	if err := c.Err(); err != nil {
		t.Fatalf("Err after clean Close: %v", err)
	}
	select {
	case _, open := <-c.Changes():
		if open {
			t.Fatal("Changes still open after Close")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("Changes never closed after Close")
	}
	if err := c.Write(context.Background(), "x"); err != ErrClosed {
		t.Fatalf("Write after Close: got %v, want ErrClosed", err)
	}
}

func TestOpenInvalidDisplay(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if _, err := Open(ctx, ":12345", 1<<20); err == nil {
		t.Fatal("Open with nonexistent display succeeded")
	}
}
