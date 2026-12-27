package host

import (
	"context"
	"crypto/rand"
	"errors"
	"hash/maphash"
	"io"
	"sync"
	"time"
	"unicode/utf8"

	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

type Link interface {
	io.ReadWriteCloser
	SetReadDeadline(time.Time) error
	SetWriteDeadline(time.Time) error
}

type Connector func(context.Context, string) (Link, error)

type Sample struct {
	Revision  int64
	Text      string
	PlainText bool
}

type Board interface {
	// Read reports the platform change count even for non-text items. Write
	// compares that count before replacing the clipboard and returns its own
	// write's change count so the observer can suppress exactly that event.
	Read(maxBytes int, explicit bool) (Sample, error)
	Write(expectedRevision int64, text string) (revision int64, applied bool, err error)
}

type Command struct {
	Kind     string `json:"kind"`
	Target   string `json:"target,omitempty"`
	Revision *int64 `json:"revision,omitempty"`
}

type Status struct {
	Target string `json:"target,omitempty"`
	State  string `json:"state"`
	// Revision names the Mac copy that an explicit push result describes.
	Revision *int64 `json:"revision,omitempty"`
}

const (
	pasteboardInterval = 100 * time.Millisecond
	writeTimeout       = 2 * time.Second
	leaseTimeout       = 3 * time.Second
	helloTimeout       = 6 * time.Second
)

type event struct {
	guest   string
	session clipboard.SessionID
	link    Link
	packet  clipboard.Packet
	err     error
}

var pushSeed = maphash.MakeSeed()

type linkState struct {
	link         Link
	session      clipboard.SessionID
	ackDeadline  time.Time
	leaseReplies int
	waitForMac   bool
	pushHashes   map[uint64]bool
	push         *push
}

// A guest answers packets in order. Its reply to a lease sent after the text
// shows that it has already handled the text.
type push struct {
	delivery     clipboard.Delivery
	revision     int64
	leaseReplies int
}

type engine struct {
	focus         *Focus
	board         Board
	report        func(Status)
	local         string
	localSession  clipboard.SessionID
	maxBytes      int
	revision      int64
	needsBaseline bool
	sequence      uint64
	links         map[string]linkState
	status        map[string]string
}

func Run(ctx context.Context, mode clipboard.Mode, maxBytes int, local string, peers []string,
	board Board, connect Connector, commands <-chan Command, report func(Status)) error {
	ctx, cancel := context.WithCancel(ctx)
	var monitors sync.WaitGroup
	defer func() {
		cancel()
		monitors.Wait()
	}()
	var localSession clipboard.SessionID
	rand.Read(localSession[:])
	focus, err := NewFocus(mode, maxBytes, local, localSession, peers...)
	if err != nil {
		return err
	}
	initial, err := board.Read(maxBytes, false)
	if err != nil {
		return errors.New("Mac clipboard is unavailable")
	}
	loop := engine{
		focus: focus, board: board, report: report, local: local, localSession: localSession, maxBytes: maxBytes,
		revision: initial.Revision, links: make(map[string]linkState), status: make(map[string]string),
	}
	input := make(chan event, 8)
	for _, guest := range peers {
		monitors.Go(func() { supervise(ctx, guest, maxBytes, connect, input) })
	}
	clock := time.NewTicker(pasteboardInterval)
	defer clock.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case command, ok := <-commands:
			if !ok {
				return nil
			}
			switch command.Kind {
			case "focus":
				loop.applyControls(loop.focus.Select(command.Target))
			case "send_at":
				loop.sendCurrent(command.Target, command.Revision)
			default:
				return errors.New("unknown clipboard control command")
			}
		case next := <-input:
			loop.handle(next)
		case <-clock.C:
			loop.expireControls(time.Now())
			loop.pollMac()
		}
	}
}

func (e *engine) handle(next event) {
	if next.err != nil {
		e.disconnect(next.guest, next.session)
		return
	}
	if next.link != nil {
		waitForMac := e.focus.mode != clipboard.Focused && !e.pollMac()
		if previous, exists := e.links[next.guest]; exists {
			previous.link.Close()
			delete(e.links, next.guest)
		}
		controls, err := e.focus.Connect(next.guest, next.session)
		if err != nil {
			next.link.Close()
			return
		}
		e.links[next.guest] = linkState{link: next.link, session: next.session, waitForMac: waitForMac}
		e.post(next.guest, "connected")
		e.applyControls(controls)
		return
	}
	link, current := e.links[next.guest]
	if !current || next.session != link.session {
		return
	}
	switch packet := next.packet; packet.Kind {
	case clipboard.LeaseReady:
		finished := link.countLeaseReply(packet)
		e.links[next.guest] = link
		previous := e.focus.guests[next.guest]
		wasArmed := e.focus.LocalLease() != 0
		controls := e.focus.Acknowledge(next.guest, packet)
		if !wasArmed && e.focus.LocalLease() != 0 {
			e.needsBaseline = true
			e.pollMac()
		}
		if previous.session == packet.Session && previous.lease == packet.Lease {
			if link.leaseReplies == 0 {
				link.ackDeadline = time.Time{}
				e.links[next.guest] = link
			}
			if packet.Lease != 0 && e.focus.mode == clipboard.Focused {
				e.post(next.guest, "focused")
			} else {
				e.post(next.guest, "connected")
			}
		}
		if finished != nil {
			state := "send_failed"
			if e.focus.router.CanDeliver(finished.delivery) {
				state = "sent"
			}
			e.postPush(next.guest, state, finished.revision)
		}
		e.applyControls(controls)
	case clipboard.Revision:
		if packet.Session != next.session {
			e.disconnect(next.guest, next.session)
			return
		}
		e.focus.router.TrackRevision(next.guest, packet.Session, packet.Sequence)
	case clipboard.Copied:
		e.pollMac()
		if packet.Update.Session != next.session || packet.Update.Origin != next.guest {
			e.disconnect(next.guest, next.session)
			return
		}
		// A clipboard manager can re-publish a targeted push without its Mac privacy markers.
		echo := link.pushHashes != nil && link.pushHashes[maphash.String(pushSeed, packet.Update.Text)]
		if echo || e.focus.GuestLease(next.guest) != packet.Update.Lease {
			e.focus.router.TrackRevision(next.guest, packet.Update.Session, packet.Update.Sequence)
			if link.push != nil && packet.Update.Text == link.push.delivery.Update.Text {
				link.push.delivery.TargetSequence = packet.Update.Sequence
			}
			return
		}
		e.accept(next.guest, packet.Update)
	default:
		e.disconnect(next.guest, next.session)
	}
}

func (e *engine) pollMac() bool {
	sample, err := e.board.Read(e.maxBytes, false)
	if err != nil {
		e.post(e.local, "clipboard_unavailable")
		return false
	}
	if e.needsBaseline {
		e.revision = sample.Revision
		e.needsBaseline = false
	} else if sample.Revision != e.revision {
		update := e.localUpdate(sample)
		if usable(sample, e.maxBytes) && update.Lease != 0 {
			e.accept(e.local, update)
		} else {
			e.focus.router.TrackRevision(e.local, e.localSession, update.Sequence)
		}
	}
	// Only guests whose join read failed must skip the first recovered sample.
	for guest, link := range e.links {
		if link.waitForMac {
			link.waitForMac = false
			e.links[guest] = link
		}
	}
	return true
}

func (e *engine) sendCurrent(target string, revision *int64) {
	if revision == nil {
		return
	}
	sample, err := e.board.Read(e.maxBytes, true)
	if err != nil || !usable(sample, e.maxBytes) {
		e.postPush(target, "no_text", *revision)
		return
	}
	if sample.Revision != *revision {
		e.postPush(target, "send_failed", *revision)
		return
	}
	deliveries, err := e.focus.router.SendCurrent(target, e.localUpdate(sample))
	if err != nil || len(deliveries) == 0 {
		e.postPush(target, "send_failed", *revision)
		return
	}
	e.deliver(deliveries, true)
}

func usable(sample Sample, maxBytes int) bool {
	return sample.PlainText && len(sample.Text) <= maxBytes && utf8.ValidString(sample.Text)
}

func (e *engine) localUpdate(sample Sample) clipboard.Update {
	e.revision = sample.Revision
	e.sequence++
	return clipboard.Update{Origin: e.local, Session: e.localSession, Sequence: e.sequence,
		Lease: e.focus.LocalLease(), Text: sample.Text}
}

func (e *engine) accept(origin string, update clipboard.Update) {
	deliveries, err := e.focus.router.Accept(origin, update)
	if err != nil {
		e.post(origin, "invalid_clipboard_data")
		return
	}
	if link := e.links[origin]; link.pushHashes != nil && len(deliveries) > 0 {
		link.pushHashes = nil
		e.links[origin] = link
	}
	e.deliver(deliveries, false)
}

func (e *engine) deliver(deliveries []clipboard.Delivery, explicit bool) {
	for _, delivery := range deliveries {
		if !e.focus.router.CanDeliver(delivery) {
			if explicit {
				e.postPush(delivery.Target, "send_failed", e.revision)
			}
			continue
		}
		if delivery.Target == e.local {
			revision, changed, err := e.board.Write(e.revision, delivery.Update.Text)
			if err != nil {
				e.post(e.local, "clipboard_unavailable")
			} else if changed {
				e.revision = revision
			}
			continue
		}
		if !explicit && delivery.Update.Origin == e.local && e.links[delivery.Target].waitForMac {
			continue
		}
		if explicit || e.focus.mode == clipboard.MacToGuest || e.focus.GuestLease(delivery.Target) != 0 {
			delivered := e.write(delivery.Target, delivery.Packet())
			if explicit && !delivered {
				e.postPush(delivery.Target, "send_failed", e.revision)
			} else if explicit {
				link := e.links[delivery.Target]
				if link.pushHashes == nil {
					link.pushHashes = make(map[uint64]bool)
				}
				link.pushHashes[maphash.String(pushSeed, delivery.Update.Text)] = true
				// The result of a repeated push of the same copy answers both requests.
				if link.push != nil && link.push.revision != e.revision {
					e.postPush(delivery.Target, "send_failed", link.push.revision)
				}
				link.push = &push{delivery: delivery, revision: e.revision}
				e.links[delivery.Target] = link
				e.requestLease(Control{Guest: delivery.Target, Packet: clipboard.Packet{
					Kind: clipboard.SetLease, Session: link.session, Lease: e.focus.guests[delivery.Target].lease}})
			}
		}
	}
}

func (e *engine) applyControls(controls []Control) {
	for _, control := range controls {
		e.requestLease(control)
	}
}

func (e *engine) requestLease(control Control) {
	if !e.write(control.Guest, control.Packet) {
		return
	}
	link := e.links[control.Guest]
	link.ackDeadline = time.Now().Add(leaseTimeout)
	link.leaseReplies++
	if link.push != nil && link.push.leaseReplies == 0 {
		link.push.leaseReplies = link.leaseReplies
	}
	e.links[control.Guest] = link
}

// countLeaseReply returns the push that this reply completes.
func (link *linkState) countLeaseReply(packet clipboard.Packet) *push {
	if packet.Session != link.session || link.leaseReplies == 0 {
		return nil
	}
	link.leaseReplies--
	if link.push == nil {
		return nil
	}
	link.push.leaseReplies--
	if link.push.leaseReplies != 0 {
		return nil
	}
	finished := link.push
	link.push = nil
	return finished
}

func (e *engine) expireControls(now time.Time) {
	for guest, link := range e.links {
		if !link.ackDeadline.IsZero() && !link.ackDeadline.After(now) {
			e.disconnect(guest, link.session)
		}
	}
}

func (e *engine) write(guest string, packet clipboard.Packet) bool {
	link, current := e.links[guest]
	if !current || packet.Session != link.session {
		return false
	}
	if err := link.link.SetWriteDeadline(time.Now().Add(writeTimeout)); err != nil {
		e.disconnect(guest, link.session)
		return false
	}
	if err := clipboard.WritePacket(link.link, packet, e.maxBytes); err != nil {
		e.disconnect(guest, link.session)
		return false
	}
	return true
}

func (e *engine) disconnect(guest string, session clipboard.SessionID) {
	if link, connected := e.links[guest]; connected {
		if link.session != session {
			return
		}
		delete(e.links, guest)
		link.link.Close()
		if link.push != nil {
			e.postPush(guest, "send_failed", link.push.revision)
		}
		e.applyControls(e.focus.Disconnect(guest, session))
	}
	e.post(guest, "unavailable")
}

func (e *engine) post(target string, state string) {
	if e.status[target] != state {
		e.status[target] = state
		if e.report != nil {
			e.report(Status{Target: target, State: state})
		}
	}
}

func (e *engine) postPush(target, state string, revision int64) {
	e.status[target] = state
	if e.report != nil {
		e.report(Status{Target: target, State: state, Revision: &revision})
	}
}

func supervise(ctx context.Context, guest string, maxBytes int, connect Connector, output chan<- event) {
	delay := time.Second
	for ctx.Err() == nil {
		started := time.Now()
		monitor(ctx, guest, maxBytes, connect, output)
		if time.Since(started) >= 8*time.Second {
			delay = time.Second
		}
		timer := time.NewTimer(delay)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
			delay = min(delay*2, 8*time.Second)
		}
	}
}

func monitor(ctx context.Context, guest string, maxBytes int, connect Connector, output chan<- event) {
	var session clipboard.SessionID
	defer func() { reportEvent(ctx, output, event{guest: guest, session: session, err: io.EOF}) }()
	link, err := connect(ctx, guest)
	if err != nil {
		return
	}
	defer link.Close()
	stop := context.AfterFunc(ctx, func() { link.Close() })
	defer stop()
	if err := link.SetReadDeadline(time.Now().Add(helloTimeout)); err != nil {
		return
	}
	hello, err := clipboard.ReadPacket(link, maxBytes)
	if err != nil || hello.Kind != clipboard.Hello {
		return
	}
	session = hello.Session
	if err := link.SetReadDeadline(time.Time{}); err != nil ||
		!reportEvent(ctx, output, event{guest: guest, session: session, link: link}) {
		return
	}
	for {
		packet, err := clipboard.ReadPacket(link, maxBytes)
		if err != nil || !reportEvent(ctx, output, event{guest: guest, session: session, packet: packet}) {
			return
		}
	}
}

func reportEvent(ctx context.Context, output chan<- event, next event) bool {
	select {
	case output <- next:
		return true
	case <-ctx.Done():
		return false
	}
}
