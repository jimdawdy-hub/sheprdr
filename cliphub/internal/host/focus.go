package host

import (
	"errors"

	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

type Control struct {
	Guest  string
	Packet clipboard.Packet
}

type guestLease struct {
	session   clipboard.SessionID
	lease     uint64
	confirmed bool
}

// Focus waits for a previous guest to drain writes and confirm pause before
// enabling a different guest. The Mac event loop serializes its operations.
type Focus struct {
	router     *clipboard.Router
	mode       clipboard.Mode
	local      string
	order      []string
	guests     map[string]guestLease
	requested  string
	activating string
}

func NewFocus(mode clipboard.Mode, maxBytes int, local string, localSession clipboard.SessionID, peers ...string) (*Focus, error) {
	router, err := clipboard.NewRouter(mode, maxBytes, local, peers...)
	if err != nil {
		return nil, err
	}
	if err := router.Connect(local, localSession); err != nil {
		return nil, err
	}
	return &Focus{
		router: router, mode: mode, local: local,
		order: append([]string(nil), peers...), guests: make(map[string]guestLease),
	}, nil
}

func (f *Focus) Connect(guest string, session clipboard.SessionID) ([]Control, error) {
	if guest == f.local {
		return nil, errors.New("local clipboard cannot connect as a guest")
	}
	if err := f.router.Connect(guest, session); err != nil {
		return nil, err
	}
	f.guests[guest] = guestLease{session: session, confirmed: true}
	if f.mode == clipboard.Shared {
		return []Control{f.offer(guest, f.router.Lease(guest))}, nil
	}
	if f.activating == guest {
		f.activating = ""
	}
	return f.advance(), nil
}

func (f *Focus) Disconnect(guest string, session clipboard.SessionID) []Control {
	link, connected := f.guests[guest]
	if !connected || link.session != session {
		return nil
	}
	delete(f.guests, guest)
	f.router.Disconnect(guest, session)
	if f.activating == guest {
		f.activating = ""
		f.router.SetFocus("")
	}
	return f.advance()
}

func (f *Focus) Select(guest string) []Control {
	if f.mode != clipboard.Focused || f.requested == guest {
		return nil
	}
	f.requested = guest
	f.activating = ""
	f.router.SetFocus("")
	var controls []Control
	for _, id := range f.order {
		if f.guests[id].lease != 0 {
			controls = append(controls, f.offer(id, 0))
		}
	}
	return append(controls, f.advance()...)
}

func (f *Focus) Acknowledge(guest string, packet clipboard.Packet) []Control {
	link, connected := f.guests[guest]
	if !connected || packet.Kind != clipboard.LeaseReady ||
		packet.Session != link.session || packet.Lease != link.lease {
		return nil
	}
	link.confirmed = true
	f.guests[guest] = link
	return f.advance()
}

func (f *Focus) LocalLease() uint64 {
	if f.mode != clipboard.Focused {
		return f.router.Lease(f.local)
	}
	link, connected := f.guests[f.activating]
	if connected && link.confirmed {
		return link.lease
	}
	return 0
}

func (f *Focus) GuestLease(guest string) uint64 {
	if current := f.guests[guest]; current.confirmed {
		return current.lease
	}
	return 0
}

func (f *Focus) advance() []Control {
	if f.mode != clipboard.Focused || f.activating != "" {
		return nil
	}
	if _, live := f.guests[f.requested]; !live {
		return nil
	}
	for _, candidate := range f.guests {
		if candidate.lease == 0 && !candidate.confirmed {
			return nil
		}
	}
	f.activating = f.requested
	f.router.SetFocus(f.activating)
	return []Control{f.offer(f.activating, f.router.Lease(f.activating))}
}

func (f *Focus) offer(guest string, lease uint64) Control {
	link := f.guests[guest]
	link.lease = lease
	link.confirmed = false
	f.guests[guest] = link
	return Control{
		Guest:  guest,
		Packet: clipboard.Packet{Kind: clipboard.SetLease, Session: link.session, Lease: lease},
	}
}
