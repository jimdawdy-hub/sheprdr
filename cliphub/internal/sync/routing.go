package sync

import "errors"

type Mode string

const (
	Focused    Mode = "focused"
	Shared     Mode = "shared"
	MacToGuest Mode = "mac_to_guest"
)

func (mode Mode) Valid() bool {
	return mode == Focused || mode == Shared || mode == MacToGuest
}

type Delivery struct {
	Update         Update
	Target         string
	TargetSession  SessionID
	TargetSequence uint64
	Order          uint64
	authorization  uint64
}

type peer struct {
	session     SessionID
	sequence    uint64
	latestOrder uint64
}

type observation uint8

const (
	rejected observation = iota
	alreadyObserved
	fresh
)

// Router is driven by the Mac clipboard event loop. Its callers serialize
// link, focus and clipboard events with the start of each delivery.
type Router struct {
	mode     Mode
	maxBytes int
	local    string
	origins  []string
	peers    map[string]peer
	focus    string
	lease    uint64
	order    uint64
}

func NewRouter(mode Mode, maxBytes int, local string, remotes ...string) (*Router, error) {
	if !mode.Valid() {
		return nil, errors.New("invalid clipboard mode")
	}
	if maxBytes < 1 || maxBytes > maxTextFrameBytes {
		return nil, errTextFrameLimit
	}
	origins := append([]string{local}, remotes...)
	peers := make(map[string]peer, len(origins))
	for _, id := range origins {
		if _, duplicate := peers[id]; duplicate || !ValidOrigin(id) {
			return nil, errors.New("invalid or duplicate clipboard peer")
		}
		peers[id] = peer{}
	}
	return &Router{mode: mode, maxBytes: maxBytes, local: local, origins: origins, peers: peers, lease: 1}, nil
}

func (r *Router) Connect(origin string, session SessionID) error {
	current, exists := r.peers[origin]
	if !exists || session == (SessionID{}) || current.session == session {
		return errors.New("invalid clipboard peer connection")
	}
	r.peers[origin] = peer{session: session}
	r.refreshLease(origin)
	return nil
}

func (r *Router) Disconnect(origin string, session SessionID) {
	if current := r.peers[origin]; session != (SessionID{}) && current.session == session {
		r.peers[origin] = peer{}
		r.refreshLease(origin)
	}
}

// SetFocus starts a fresh authorization even when the tile ID stays the same.
// Call it when focus is verified, replaced or lost. An empty target clears it.
func (r *Router) SetFocus(target string) {
	if _, exists := r.peers[target]; !exists || target == r.local {
		target = ""
	}
	r.focus = target
	if r.mode == Focused {
		r.lease++
	}
}

func (r *Router) refreshLease(origin string) {
	if r.mode == Focused && (origin == r.local || origin == r.focus) {
		r.lease++
	}
}

func (r *Router) Lease(origin string) uint64 {
	if r.peers[origin].session == (SessionID{}) {
		return 0
	}
	if r.mode == Shared {
		return r.lease
	}
	if r.mode == MacToGuest {
		if origin == r.local {
			return r.lease
		}
		return 0
	}
	if r.focus != "" && (origin == r.local || origin == r.focus) &&
		r.peers[r.focus].session != (SessionID{}) && r.peers[r.local].session != (SessionID{}) {
		return r.lease
	}
	return 0
}

// TrackRevision records that a peer changed its clipboard without sending text.
func (r *Router) TrackRevision(origin string, session SessionID, sequence uint64) bool {
	return r.observeSequence(origin, session, sequence) == fresh
}

func (r *Router) Accept(origin string, update Update) ([]Delivery, error) {
	result, err := r.observe(origin, update)
	if err != nil || result != fresh || update.Lease == 0 || update.Lease != r.Lease(origin) {
		return nil, err
	}
	if r.mode != Focused {
		return r.deliveries(update, 0, r.origins), nil
	}
	target := r.local
	if origin == r.local {
		target = r.focus
	}
	return r.deliveries(update, r.lease, []string{target}), nil
}

// SendCurrent expects a fresh Mac pasteboard sample. A previously observed
// sequence may be sent explicitly when it still represents that same sample.
func (r *Router) SendCurrent(target string, update Update) ([]Delivery, error) {
	if target == r.local || r.peers[target].session == (SessionID{}) {
		return nil, errors.New("clipboard target is disconnected")
	}
	result, err := r.observe(r.local, update)
	if err != nil {
		return nil, err
	}
	if result == rejected {
		return nil, errors.New("Mac clipboard sample is stale")
	}
	// The user can explicitly send the current sample even when it was
	// already observed while automatic sharing was paused.
	return r.deliveries(update, 0, []string{target}), nil
}

func (r *Router) observe(origin string, update Update) (observation, error) {
	if err := validateUpdate(update, r.maxBytes); err != nil {
		return rejected, err
	}
	if origin != update.Origin {
		return rejected, errUpdateShape
	}
	return r.observeSequence(origin, update.Session, update.Sequence), nil
}

func (r *Router) observeSequence(origin string, session SessionID, sequence uint64) observation {
	previous := r.peers[origin]
	if session == (SessionID{}) || previous.session != session || sequence < previous.sequence {
		return rejected
	}
	if sequence == previous.sequence {
		return alreadyObserved
	}
	// A local copy still supersedes a pending write even if its lease has
	// expired or automatic outbound sharing is paused on this peer.
	previous.sequence = sequence
	r.peers[origin] = previous
	return fresh
}

func (r *Router) deliveries(update Update, lease uint64, targets []string) []Delivery {
	r.order++
	var deliveries []Delivery
	for _, target := range targets {
		recipient := r.peers[target]
		if target == update.Origin || recipient.session == (SessionID{}) {
			continue
		}
		recipient.latestOrder = r.order
		r.peers[target] = recipient
		deliveries = append(deliveries, Delivery{
			Update: update, Target: target, TargetSession: recipient.session,
			TargetSequence: recipient.sequence, Order: r.order, authorization: lease,
		})
	}
	return deliveries
}

func (r *Router) CanDeliver(delivery Delivery) bool {
	source := r.peers[delivery.Update.Origin]
	target := r.peers[delivery.Target]
	return delivery.Order != 0 && delivery.Order == target.latestOrder &&
		(delivery.authorization == 0 || delivery.authorization == r.lease) &&
		source.session == delivery.Update.Session &&
		target.session == delivery.TargetSession && target.sequence == delivery.TargetSequence
}
