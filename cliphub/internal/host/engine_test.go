package host

import (
	"bytes"
	"context"
	"io"
	"net"
	"sync"
	"testing"
	"time"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/remote"
	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

type testBoard struct {
	mu           sync.Mutex
	sample       Sample
	concealed    bool
	failNextRead bool
	writes       chan string
}

func (b *testBoard) Read(_ int, explicit bool) (Sample, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.failNextRead {
		b.failNextRead = false
		return Sample{}, io.ErrUnexpectedEOF
	}
	if b.concealed && !explicit {
		return Sample{Revision: b.sample.Revision}, nil
	}
	return b.sample, nil
}

func (b *testBoard) Write(expected int64, text string) (int64, bool, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.sample.Revision != expected {
		return b.sample.Revision, false, nil
	}
	b.sample = Sample{Revision: expected + 1, Text: text, PlainText: true}
	b.concealed = false
	b.writes <- text
	return b.sample.Revision, true, nil
}

func (b *testBoard) userCopy(text string) int64 {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.sample = Sample{Revision: b.sample.Revision + 1, Text: text, PlainText: true}
	b.concealed = false
	return b.sample.Revision
}

type testGuest struct {
	changes chan linuxclip.Change
	writes  chan string
}

func (g *testGuest) Changes() <-chan linuxclip.Change { return g.changes }

func (g *testGuest) Write(ctx context.Context, text string) error {
	select {
	case g.writes <- text:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func TestHostEngineRoutesRealFramesAcrossTwoFocusedGuestLinks(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	board := &testBoard{sample: Sample{Revision: 1, Text: "existing", PlainText: true}, writes: make(chan string, 4)}
	vm100 := &testGuest{changes: make(chan linuxclip.Change, 4), writes: make(chan string, 4)}
	vm104 := &testGuest{changes: make(chan linuxclip.Change, 4), writes: make(chan string, 4)}
	guests := map[string]*testGuest{"vm100": vm100, "vm104": vm104}
	connector := func(ctx context.Context, id string) (Link, error) {
		host, guest := net.Pipe()
		go remote.Serve(ctx, guest, guests[id], id, 1024)
		return host, nil
	}
	commands := make(chan Command, 4)
	statuses := make(chan Status, 20)
	finished := make(chan error, 1)
	go func() {
		finished <- Run(ctx, clipboard.Focused, 1024, "mac", []string{"vm100", "vm104"},
			board, connector, commands, func(status Status) { statuses <- status })
	}()
	for range 2 {
		awaitStatus(t, ctx, statuses, "connected", "")
	}
	assertUnchanged(t, vm100.writes, vm104.writes)
	clicked := board.userCopy("Mac copy before selection")
	commands <- Command{Kind: "focus", Target: "vm100"}
	awaitStatus(t, ctx, statuses, "focused", "vm100")
	select {
	case <-vm100.writes:
		t.Fatal("selecting VM100 replayed the Mac clipboard")
	case <-time.After(2 * pasteboardInterval):
	}
	assertUnchanged(t, vm100.writes, vm104.writes)
	commands <- Command{Kind: "send_at", Target: "vm100", Revision: &clicked}
	awaitText(t, ctx, vm100.writes, "Mac copy before selection")
	board.userCopy("Mac to VM100")
	awaitText(t, ctx, vm100.writes, "Mac to VM100")
	vm104.changes <- linuxclip.Change{}
	vm104.changes <- linuxclip.Change{Text: "private VM104", PlainText: true}
	vm100.changes <- linuxclip.Change{}
	vm100.changes <- linuxclip.Change{Text: "VM100 to Mac", PlainText: true}
	awaitText(t, ctx, board.writes, "VM100 to Mac")
	assertUnchanged(t, vm100.writes, vm104.writes)
	commands <- Command{Kind: "focus", Target: "vm104"}
	awaitStatus(t, ctx, statuses, "focused", "vm104")
	assertUnchanged(t, vm100.writes, vm104.writes)
	board.userCopy("Mac to VM104")
	awaitText(t, ctx, vm104.writes, "Mac to VM104")
	assertUnchanged(t, vm100.writes)
	cancel()
	select {
	case <-finished:
	case <-time.After(time.Second):
		t.Fatal("host clipboard engine leaked after cancellation")
	}
}

type testLink struct{ bytes.Buffer }

func (*testLink) Close() error                     { return nil }
func (*testLink) SetReadDeadline(time.Time) error  { return nil }
func (*testLink) SetWriteDeadline(time.Time) error { return nil }

func TestSharedPushKeepsConcealedClipboardManagerEchoOnOneGuest(t *testing.T) {
	local := clipboard.SessionID{1}
	focus, err := NewFocus(clipboard.Shared, 1024, "mac", local, "guest", "other")
	if err != nil {
		t.Fatal(err)
	}
	board := &testBoard{writes: make(chan string, 4)}
	loop := engine{focus: focus, board: board, local: "mac", localSession: local,
		maxBytes: 1024, links: make(map[string]linkState), status: make(map[string]string)}
	guest, other := &testLink{}, &testLink{}
	for id, link := range map[string]*testLink{"guest": guest, "other": other} {
		session := clipboard.SessionID{id[0]}
		loop.handle(event{guest: id, session: session, link: link})
		ack, err := clipboard.ReadPacket(link, 1024)
		if err != nil || ack.Kind != clipboard.SetLease {
			t.Fatalf("missing lease for %s: %v", id, err)
		}
		ack.Kind = clipboard.LeaseReady
		loop.handle(event{guest: id, session: session, packet: ack})
	}
	for _, text := range []string{"marked", "second"} {
		clicked := board.userCopy(text)
		board.concealed = true
		loop.sendCurrent("guest", &clicked)
		if p, err := clipboard.ReadPacket(guest, 1024); err != nil || p.Update.Text != text {
			t.Fatalf("selected guest missed explicit push: %v", err)
		}
		ack, err := clipboard.ReadPacket(guest, 1024)
		if err != nil || ack.Kind != clipboard.SetLease {
			t.Fatalf("push did not ask the guest to confirm: %v", err)
		}
		ack.Kind = clipboard.LeaseReady
		loop.handle(event{guest: "guest", session: loop.links["guest"].session, packet: ack})
	}
	publish := func(sequence uint64, text string) {
		update := clipboard.Update{Origin: "guest", Session: loop.links["guest"].session,
			Sequence: sequence, Lease: focus.GuestLease("guest"), Text: text}
		loop.handle(event{guest: "guest", session: update.Session, packet: clipboard.Packet{Kind: clipboard.Copied, Update: update}})
	}
	publish(1, "marked")
	publish(2, "second")
	if !board.concealed || other.Len() != 0 {
		t.Fatal("guest echo removed Mac privacy markers or reached a second guest")
	}
	board.userCopy("public")
	loop.pollMac()
	for _, link := range []*testLink{guest, other} {
		if p, err := clipboard.ReadPacket(link, 1024); err != nil || p.Update.Text != "public" {
			t.Fatalf("missing automatic Mac copy: %v", err)
		}
	}
	publish(3, "marked")
	if board.sample.Text != "public" || other.Len() != 0 {
		t.Fatal("a delayed guest echo replaced a newer Mac copy or reached another guest")
	}
	for i, text := range []string{"different", "marked"} {
		publish(uint64(i+4), text)
		if p, err := clipboard.ReadPacket(other, 1024); err != nil || p.Update.Text != text || board.sample.Text != text {
			t.Fatalf("fresh guest copy was lost: %v", err)
		}
	}
}

func TestOneWayHostSkipsCopiesMadeBeforeGuestConnected(t *testing.T) {
	local := clipboard.SessionID{1}
	focus, err := NewFocus(clipboard.MacToGuest, 1024, "mac", local, "guest", "newcomer")
	if err != nil {
		t.Fatal(err)
	}
	board := &testBoard{}
	loop := engine{focus: focus, board: board, local: "mac", localSession: local,
		maxBytes: 1024, links: make(map[string]linkState), status: make(map[string]string)}
	board.userCopy("private text")
	first, newcomer := &testLink{}, &testLink{}
	loop.handle(event{guest: "guest", session: clipboard.SessionID{2}, link: first})
	if loop.revision != board.sample.Revision {
		t.Fatal("next poll would forward a Mac copy made before the guest connected")
	}
	board.userCopy("first guest only")
	board.failNextRead = true
	loop.handle(event{guest: "newcomer", session: clipboard.SessionID{3}, link: newcomer})
	loop.pollMac()
	if newcomer.Len() != 0 {
		t.Fatal("failed clipboard read at connection replayed a pre-join copy to the newcomer")
	}
	if p, err := clipboard.ReadPacket(first, 1024); err != nil || p.Update.Text != "first guest only" {
		t.Fatalf("existing guest lost its pending copy: %v", err)
	}
	board.userCopy("both guests")
	loop.pollMac()
	for _, guest := range []*testLink{first, newcomer} {
		if p, err := clipboard.ReadPacket(guest, 1024); err != nil || p.Update.Text != "both guests" {
			t.Fatalf("guest missed the fresh copy: %v", err)
		}
	}
}

func TestOneWayHostDeliversNewMacCopiesToReceiveOnlyGuest(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 4*time.Second)
	board := &testBoard{sample: Sample{Revision: 1, Text: "before connection", PlainText: true}, writes: make(chan string, 2)}
	guest := &testGuest{changes: make(chan linuxclip.Change, 2), writes: make(chan string, 2)}
	connect := func(ctx context.Context, id string) (Link, error) {
		host, peer := net.Pipe()
		go remote.Serve(ctx, peer, guest, id, 1024)
		return host, nil
	}
	statuses := make(chan Status, 4)
	done := make(chan error, 1)
	go func() {
		done <- Run(ctx, clipboard.MacToGuest, 1024, "mac", []string{"vm100"}, board,
			connect, nil, func(status Status) { statuses <- status })
	}()
	defer func() { cancel(); <-done }()
	awaitStatus(t, ctx, statuses, "connected", "vm100")
	board.userCopy("new Mac text")
	awaitText(t, ctx, guest.writes, "new Mac text")
	guest.changes <- linuxclip.Change{}
	guest.changes <- linuxclip.Change{Text: "guest text", PlainText: true}
	select {
	case <-board.writes:
		t.Fatal("one-way sharing replaced the Mac clipboard")
	case <-time.After(2 * pasteboardInterval):
	}
}

func awaitStatus(t *testing.T, ctx context.Context, statuses <-chan Status, state, target string) {
	t.Helper()
	for {
		select {
		case status := <-statuses:
			if status.State == state && (target == "" || status.Target == target) {
				return
			}
		case <-ctx.Done():
			t.Fatalf("clipboard state %s for %s was not observed", state, target)
		}
	}
}

func awaitText(t *testing.T, ctx context.Context, writes <-chan string, expected string) {
	t.Helper()
	select {
	case text := <-writes:
		if text != expected {
			t.Fatal("clipboard bytes differ from the expected sample")
		}
	case <-ctx.Done():
		t.Fatal("clipboard text was not delivered")
	}
}

func assertUnchanged(t *testing.T, channels ...<-chan string) {
	t.Helper()
	for _, writes := range channels {
		select {
		case <-writes:
			t.Fatal("an untargeted clipboard received a write")
		default:
		}
	}
}
