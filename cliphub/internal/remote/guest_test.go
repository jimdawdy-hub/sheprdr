package remote

import (
	"context"
	"net"
	"testing"
	"time"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip"
	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

type memoryClipboard struct {
	changes chan linuxclip.Change
	writes  chan string
}

func (m *memoryClipboard) Changes() <-chan linuxclip.Change { return m.changes }

func (m *memoryClipboard) Write(ctx context.Context, text string) error {
	select {
	case m.writes <- text:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func TestGuestLinkBaselinesAndCopiesInBothDirections(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	backend := &memoryClipboard{changes: make(chan linuxclip.Change, 4), writes: make(chan string, 4)}
	backend.changes <- linuxclip.Change{Text: "before reconnect", PlainText: true}
	guest, host := net.Pipe()
	defer host.Close()
	if err := host.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
		t.Fatal(err)
	}
	finished := make(chan error, 1)
	go func() { finished <- Serve(ctx, guest, backend, "vm100", 64) }()

	hello, err := clipboard.ReadPacket(host, 64)
	if err != nil || hello.Kind != clipboard.Hello || hello.Session == (clipboard.SessionID{}) {
		t.Fatalf("did not establish a fresh guest link: %v", err)
	}
	set := clipboard.Packet{Kind: clipboard.SetLease, Session: hello.Session, Lease: 2}
	if err := clipboard.WritePacket(host, set, 64); err != nil {
		t.Fatal(err)
	}
	ack, err := clipboard.ReadPacket(host, 64)
	if err != nil || ack.Kind != clipboard.LeaseReady || ack.Session != hello.Session || ack.Lease != 2 {
		t.Fatalf("first message replayed clipboard state or omitted the lease acknowledgement: %v", err)
	}
	backend.changes <- linuxclip.Change{}
	backend.changes <- linuxclip.Change{Text: "new guest copy", PlainText: true}
	if revision, err := clipboard.ReadPacket(host, 64); err != nil || revision.Kind != clipboard.Revision {
		t.Fatalf("missing external selection revision: %v", err)
	}
	event, err := clipboard.ReadPacket(host, 64)
	if err != nil || event.Kind != clipboard.Copied || event.Update.Text != "new guest copy" || event.Update.Lease != 2 {
		t.Fatalf("new guest copy was not published with the active lease: %v", err)
	}

	toGuest := clipboard.Packet{
		Kind: clipboard.Deliver, Session: hello.Session, Sequence: event.Update.Sequence, Lease: 2, Order: 1,
		Update: clipboard.Update{Origin: "mac", Session: clipboard.SessionID{7}, Sequence: 1, Lease: 2, Text: "new Mac copy"},
	}
	if err := clipboard.WritePacket(host, toGuest, 64); err != nil {
		t.Fatal(err)
	}
	select {
	case text := <-backend.writes:
		if text != "new Mac copy" {
			t.Fatal("guest did not receive the intended Mac text")
		}
	case <-ctx.Done():
		t.Fatal("guest did not apply the Mac write")
	}

	backend.changes <- linuxclip.Change{}
	revision, err := clipboard.ReadPacket(host, 64)
	if err != nil || revision.Kind != clipboard.Revision || revision.Sequence <= event.Update.Sequence {
		t.Fatalf("non-text selection did not invalidate queued writes: %+v %v", revision, err)
	}
	toGuest.Order++
	toGuest.Update.Sequence++
	if err := clipboard.WritePacket(host, toGuest, 64); err != nil {
		t.Fatal(err)
	}
	set.Lease = 0
	if err := clipboard.WritePacket(host, set, 64); err != nil {
		t.Fatal(err)
	}
	ack, err = clipboard.ReadPacket(host, 64)
	if err != nil || ack.Kind != clipboard.LeaseReady || ack.Lease != 0 {
		t.Fatalf("focus clear was not acknowledged: %v", err)
	}
	select {
	case <-backend.writes:
		t.Fatal("a stale Mac delivery displaced the guest's non-text selection")
	default:
	}
	backend.changes <- linuxclip.Change{Text: "unfocused guest copy", PlainText: true}
	event, err = clipboard.ReadPacket(host, 64)
	if err != nil || event.Kind != clipboard.Revision || event.Update.Text != "" {
		t.Fatalf("unfocused guest emitted clipboard text: %v", err)
	}
	cancel()
	select {
	case <-finished:
	case <-time.After(time.Second):
		t.Fatal("guest receiver leaked after cancellation")
	}
}

func TestGuestDoesNotReplayASelectionThatResolvesAfterFocus(t *testing.T) {
	backend := &memoryClipboard{changes: make(chan linuxclip.Change, 4), writes: make(chan string, 1)}
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	guest, host := net.Pipe()
	defer host.Close()
	if err := host.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	go Serve(ctx, guest, backend, "vm100", 64)
	hello, err := clipboard.ReadPacket(host, 64)
	if err != nil || hello.Kind != clipboard.Hello {
		t.Fatalf("missing guest hello: %v", err)
	}

	backend.changes <- linuxclip.Change{}
	if event, err := clipboard.ReadPacket(host, 64); err != nil || event.Kind != clipboard.Revision {
		t.Fatalf("missing external selection revision: %v", err)
	}
	set := clipboard.Packet{Kind: clipboard.SetLease, Session: hello.Session, Lease: 2}
	if err := clipboard.WritePacket(host, set, 64); err != nil {
		t.Fatal(err)
	}
	if ack, err := clipboard.ReadPacket(host, 64); err != nil || ack.Kind != clipboard.LeaseReady {
		t.Fatalf("missing lease acknowledgement: %v", err)
	}

	backend.changes <- linuxclip.Change{Text: "selected before focus", PlainText: true}
	if result, err := clipboard.ReadPacket(host, 64); err != nil || result.Kind != clipboard.Revision {
		t.Fatalf("a pre-focus selection resolved as a new clipboard copy: kind=%v, %v", result.Kind, err)
	}
	backend.changes <- linuxclip.Change{}
	if event, err := clipboard.ReadPacket(host, 64); err != nil || event.Kind != clipboard.Revision {
		t.Fatalf("missing focused selection revision: %v", err)
	}
	backend.changes <- linuxclip.Change{Text: "selected after focus", PlainText: true}
	if result, err := clipboard.ReadPacket(host, 64); err != nil || result.Kind != clipboard.Copied ||
		result.Update.Text != "selected after focus" {
		t.Fatalf("a focused selection did not publish its exact text: kind=%v, %v", result.Kind, err)
	}
}
