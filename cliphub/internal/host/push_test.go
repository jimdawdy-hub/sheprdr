package host

import (
	"errors"
	"testing"

	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

type pushFixture struct {
	t        *testing.T
	loop     *engine
	link     *testLink
	board    *testBoard
	statuses []Status
	session  clipboard.SessionID
}

func newPushFixture(t *testing.T) *pushFixture {
	t.Helper()
	local := clipboard.SessionID{1}
	focus, err := NewFocus(clipboard.Shared, 1024, "mac", local, "guest")
	if err != nil {
		t.Fatal(err)
	}
	f := &pushFixture{t: t, link: &testLink{}, session: clipboard.SessionID{2},
		board: &testBoard{sample: Sample{Revision: 7, Text: "push me", PlainText: true}, writes: make(chan string, 4)}}
	f.loop = &engine{focus: focus, board: f.board, local: "mac", localSession: local, maxBytes: 1024, revision: 7,
		links: make(map[string]linkState), status: make(map[string]string),
		report: func(status Status) { f.statuses = append(f.statuses, status) }}
	f.loop.handle(event{guest: "guest", session: f.session, link: f.link})
	f.acknowledge()
	f.statuses = nil
	return f
}

// acknowledge answers the next lease as the guest does after it handles every earlier packet.
func (f *pushFixture) acknowledge() {
	f.t.Helper()
	packet := f.read()
	if packet.Kind != clipboard.SetLease {
		f.t.Fatalf("packet = %v, want a lease", packet.Kind)
	}
	packet.Kind = clipboard.LeaseReady
	f.loop.handle(event{guest: "guest", session: f.session, packet: packet})
}

func (f *pushFixture) read() clipboard.Packet {
	f.t.Helper()
	packet, err := clipboard.ReadPacket(f.link, 1024)
	if err != nil {
		f.t.Fatal(err)
	}
	return packet
}

func (f *pushFixture) push(revision int64) {
	f.t.Helper()
	f.loop.sendCurrent("guest", &revision)
	if packet := f.read(); packet.Kind != clipboard.Deliver || packet.Update.Text != "push me" {
		f.t.Fatalf("packet = %v, want the pushed text", packet.Kind)
	}
}

func (f *pushFixture) results() []string {
	f.t.Helper()
	var states []string
	for _, status := range f.statuses {
		if status.State != "sent" && status.State != "send_failed" {
			continue
		}
		if status.Target != "guest" || status.Revision == nil || *status.Revision != 7 {
			f.t.Fatalf("result does not name its target and Mac copy: %+v", status)
		}
		states = append(states, status.State)
	}
	return states
}

func (f *pushFixture) expect(want ...string) {
	f.t.Helper()
	got := f.results()
	if len(got) != len(want) {
		f.t.Fatalf("results = %v, want %v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			f.t.Fatalf("results = %v, want %v", got, want)
		}
	}
}

func TestPushReportsSentOnlyAfterTheGuestHandlesIt(t *testing.T) {
	f := newPushFixture(t)
	f.push(7)
	f.expect()
	f.acknowledge()
	f.expect("sent")
	f.push(7)
	f.acknowledge()
	f.expect("sent", "sent")
}

func TestPushFailsWhenTheGuestClipboardChangesFirst(t *testing.T) {
	f := newPushFixture(t)
	f.push(7)
	f.loop.handle(event{guest: "guest", session: f.session,
		packet: clipboard.Packet{Kind: clipboard.Revision, Session: f.session, Sequence: 1}})
	f.acknowledge()
	f.expect("send_failed")
}

func TestPushAcceptsAClipboardManagerRepublishingTheSameText(t *testing.T) {
	f := newPushFixture(t)
	f.push(7)
	f.loop.handle(event{guest: "guest", session: f.session,
		packet: clipboard.Packet{Kind: clipboard.Revision, Session: f.session, Sequence: 1}})
	f.loop.handle(event{guest: "guest", session: f.session, packet: clipboard.Packet{Kind: clipboard.Copied,
		Update: clipboard.Update{Origin: "guest", Session: f.session, Sequence: 2,
			Lease: f.loop.focus.GuestLease("guest"), Text: "push me"}}})
	f.acknowledge()
	f.expect("sent")
}

func TestPushFailsWhenTheGuestDisconnects(t *testing.T) {
	f := newPushFixture(t)
	f.push(7)
	f.loop.disconnect("guest", f.session)
	f.expect("send_failed")
}

func TestPushFailsWhenTheMacCopyChanged(t *testing.T) {
	f := newPushFixture(t)
	stale := int64(7)
	f.board.sample.Revision = 8
	f.loop.sendCurrent("guest", &stale)
	f.expect("send_failed")
}

func TestPushWaitsForItsOwnLeaseReply(t *testing.T) {
	f := newPushFixture(t)
	f.loop.applyControls([]Control{f.loop.focus.offer("guest", f.loop.focus.router.Lease("guest"))})
	revision := int64(7)
	f.loop.sendCurrent("guest", &revision)
	f.acknowledge()
	f.expect()
	if packet := f.read(); packet.Kind != clipboard.Deliver {
		t.Fatalf("packet = %v, want the pushed text", packet.Kind)
	}
	f.acknowledge()
	f.expect("sent")
}

type brokenLink struct{ testLink }

func (*brokenLink) Write([]byte) (int, error) { return 0, errors.New("link dropped") }

func TestPushFailsAtOnceWhenTheLinkDropsDuringTheWrite(t *testing.T) {
	f := newPushFixture(t)
	link := f.loop.links["guest"]
	link.link = &brokenLink{}
	f.loop.links["guest"] = link
	revision := int64(7)
	f.loop.sendCurrent("guest", &revision)
	f.expect("send_failed")
}

func TestRepeatedPushOfOneCopyReportsOneResult(t *testing.T) {
	f := newPushFixture(t)
	f.push(7)
	revision := int64(7)
	f.loop.sendCurrent("guest", &revision)
	f.expect()
	f.acknowledge()
	f.expect()
	if packet := f.read(); packet.Kind != clipboard.Deliver {
		t.Fatalf("packet = %v, want the repeated text", packet.Kind)
	}
	f.acknowledge()
	f.expect("sent")
}
