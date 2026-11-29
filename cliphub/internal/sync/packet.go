package sync

import (
	"encoding/binary"
	"errors"
	"io"
)

const packetVersion = 1

var errPacketShape = errors.New("invalid clipboard channel message")

type PacketKind byte

const (
	Hello PacketKind = 1 + iota
	SetLease
	Revision
	Copied
	Deliver
	LeaseReady
)

type Packet struct {
	Kind     PacketKind
	Session  SessionID
	Lease    uint64
	Sequence uint64
	Order    uint64
	Update   Update
}

func WritePacket(w io.Writer, packet Packet, maxBytes int) error {
	if err := validatePacket(packet, maxBytes); err != nil {
		return err
	}
	var header [42]byte
	header[0], header[1] = packetVersion, byte(packet.Kind)
	copy(header[2:18], packet.Session[:])
	switch packet.Kind {
	case SetLease, LeaseReady:
		binary.BigEndian.PutUint64(header[18:26], packet.Lease)
	case Revision:
		binary.BigEndian.PutUint64(header[18:26], packet.Sequence)
	case Deliver:
		binary.BigEndian.PutUint64(header[18:26], packet.Sequence)
		binary.BigEndian.PutUint64(header[26:34], packet.Order)
		binary.BigEndian.PutUint64(header[34:42], packet.Lease)
	}
	if err := writeAll(w, header[:2+packet.Kind.headerSize()]); err != nil {
		return err
	}
	if packet.Kind == Copied || packet.Kind == Deliver {
		return WriteUpdate(w, packet.Update, maxBytes)
	}
	return nil
}

// ReadPacket requires the caller to close the connection after a framing error.
func ReadPacket(r io.Reader, maxBytes int) (Packet, error) {
	var header [42]byte
	if maxBytes < 1 || maxBytes > maxTextFrameBytes {
		return Packet{}, errTextFrameLimit
	}
	if _, err := io.ReadFull(r, header[:2]); err != nil {
		return Packet{}, err
	}
	packet := Packet{Kind: PacketKind(header[1])}
	size := packet.Kind.headerSize()
	if header[0] != packetVersion || size < 0 {
		return Packet{}, errPacketShape
	}
	if _, err := io.ReadFull(r, header[2:2+size]); err != nil {
		return Packet{}, err
	}
	copy(packet.Session[:], header[2:18])
	if packet.Kind != Copied && packet.Session == (SessionID{}) {
		return Packet{}, errPacketShape
	}
	switch packet.Kind {
	case SetLease, LeaseReady:
		packet.Lease = binary.BigEndian.Uint64(header[18:26])
	case Revision:
		packet.Sequence = binary.BigEndian.Uint64(header[18:26])
	case Deliver:
		packet.Sequence = binary.BigEndian.Uint64(header[18:26])
		packet.Order = binary.BigEndian.Uint64(header[26:34])
		packet.Lease = binary.BigEndian.Uint64(header[34:42])
		if packet.Order == 0 {
			return Packet{}, errPacketShape
		}
	}
	if packet.Kind == Copied || packet.Kind == Deliver {
		update, err := ReadUpdate(r, maxBytes)
		if err != nil {
			return Packet{}, err
		}
		packet.Update = update
	}
	if err := validatePacket(packet, maxBytes); err != nil {
		return Packet{}, err
	}
	return packet, nil
}

func (kind PacketKind) headerSize() int {
	switch kind {
	case Hello:
		return 16
	case SetLease, LeaseReady, Revision:
		return 24
	case Copied:
		return 0
	case Deliver:
		return 40
	default:
		return -1
	}
}

func validatePacket(packet Packet, maxBytes int) error {
	if maxBytes < 1 || maxBytes > maxTextFrameBytes {
		return errTextFrameLimit
	}
	if packet.Kind == Copied {
		if packet.Session != (SessionID{}) || packet.Lease != 0 ||
			packet.Sequence != 0 || packet.Order != 0 || packet.Update.Lease == 0 {
			return errPacketShape
		}
		return validateUpdate(packet.Update, maxBytes)
	}
	if packet.Session == (SessionID{}) {
		return errPacketShape
	}
	if packet.Kind == Deliver {
		if packet.Order == 0 || (packet.Lease != 0 && packet.Lease != packet.Update.Lease) {
			return errPacketShape
		}
		return validateUpdate(packet.Update, maxBytes)
	}
	if packet.Order != 0 || packet.Update != (Update{}) {
		return errPacketShape
	}
	switch packet.Kind {
	case Hello:
		if packet.Lease == 0 && packet.Sequence == 0 {
			return nil
		}
	case SetLease, LeaseReady:
		if packet.Sequence == 0 {
			return nil
		}
	case Revision:
		if packet.Lease == 0 && packet.Sequence != 0 {
			return nil
		}
	}
	return errPacketShape
}

func (delivery Delivery) Packet() Packet {
	return Packet{
		Kind: Deliver, Session: delivery.TargetSession, Sequence: delivery.TargetSequence,
		Order: delivery.Order, Lease: delivery.authorization, Update: delivery.Update,
	}
}

// GuestClipboard serializes lease changes, local clipboard observations and
// incoming writes for a single relay connection.
type GuestClipboard struct {
	origin       string
	session      SessionID
	maxBytes     int
	sequence     uint64
	lease        uint64
	highestLease uint64
	lastWrite    uint64
}

func NewGuestClipboard(origin string, session SessionID, maxBytes int) (*GuestClipboard, error) {
	if !ValidOrigin(origin) || session == (SessionID{}) {
		return nil, errPacketShape
	}
	if maxBytes < 1 || maxBytes > maxTextFrameBytes {
		return nil, errTextFrameLimit
	}
	return &GuestClipboard{origin: origin, session: session, maxBytes: maxBytes}, nil
}

func (g *GuestClipboard) SetLease(packet Packet) error {
	if packet.Kind != SetLease || packet.Session != g.session || validatePacket(packet, g.maxBytes) != nil {
		return errPacketShape
	}
	if packet.Lease != 0 && packet.Lease != g.lease && packet.Lease <= g.highestLease {
		return errors.New("clipboard focus authorization was retired")
	}
	g.lease = packet.Lease
	g.highestLease = max(g.highestLease, packet.Lease)
	return nil
}

func (g *GuestClipboard) Observe(text string, plainText bool) Packet {
	g.sequence++
	if g.lease == 0 || !plainText || validateTextFrame(text, g.maxBytes) != nil {
		return Packet{Kind: Revision, Session: g.session, Sequence: g.sequence}
	}
	update := Update{Origin: g.origin, Session: g.session, Sequence: g.sequence, Lease: g.lease, Text: text}
	return Packet{Kind: Copied, Update: update}
}

func (g *GuestClipboard) AcceptWrite(packet Packet) bool {
	if packet.Kind != Deliver || packet.Session != g.session || packet.Sequence != g.sequence ||
		packet.Order <= g.lastWrite || packet.Update.Origin == g.origin ||
		(packet.Lease != 0 && packet.Lease != g.lease) || validatePacket(packet, g.maxBytes) != nil {
		return false
	}
	g.lastWrite = packet.Order
	return true
}
