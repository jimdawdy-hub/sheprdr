package sync

import (
	"bytes"
	"testing"
)

func TestClipboardPacketWireAndBounds(t *testing.T) {
	identity := SessionID{0x45}
	// A start-of-link message is version, kind, and the 16-byte peer identity.
	raw := []byte{1, 1, 0x45, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
	hello, err := ReadPacket(bytes.NewReader(raw), 8)
	if err != nil || hello != (Packet{Kind: Hello, Session: identity}) {
		t.Fatalf("standalone hello fixture was not decoded: %+v, %v", hello, err)
	}

	update := Update{"vm100", identity, 3, 9, "é\n猫"}
	packets := []Packet{
		hello,
		{Kind: SetLease, Session: identity, Lease: 0},
		{Kind: Revision, Session: identity, Sequence: 2},
		{Kind: Copied, Update: update},
		{Kind: Deliver, Session: SessionID{0x99}, Sequence: 11, Order: 6, Lease: 9, Update: update},
	}
	var wire bytes.Buffer
	for _, expected := range packets {
		if err := WritePacket(&wire, expected, 6); err != nil {
			t.Fatal(err)
		}
	}
	for _, expected := range packets {
		if packet, err := ReadPacket(&wire, 6); err != nil || packet != expected {
			t.Fatalf("packet %d did not round-trip: %v", expected.Kind, err)
		}
	}
	if wire.Len() != 0 {
		t.Fatal("readers did not consume the complete stream")
	}

	update.Lease = 0
	if err := WritePacket(&wire, Packet{Kind: Copied, Update: update}, 6); err == nil || wire.Len() != 0 {
		t.Fatal("paused clipboard text was written to the connection")
	}
	if _, err := ReadPacket(bytes.NewReader([]byte{1, 255, 0}), 6); err == nil {
		t.Fatal("unrecognized packet kind was accepted")
	}
}

func TestGuestClipboardSendsOnlyRevisionWhilePaused(t *testing.T) {
	guest, err := NewGuestClipboard("vm100", SessionID{2}, 8)
	if err != nil {
		t.Fatal(err)
	}
	paused := guest.Observe("private", true)
	if paused != (Packet{Kind: Revision, Session: SessionID{2}, Sequence: 1}) {
		t.Fatal("an unfocused guest published clipboard contents")
	}
	if err := guest.SetLease(Packet{Kind: SetLease, Session: SessionID{2}, Lease: 5}); err != nil {
		t.Fatal(err)
	}
	active := guest.Observe("é", true)
	if active != (Packet{Kind: Copied, Update: Update{"vm100", SessionID{2}, 2, 5, "é"}}) {
		t.Fatal("an active guest did not publish its new text")
	}
	if ignored := guest.Observe("ignored", false); ignored != (Packet{Kind: Revision, Session: SessionID{2}, Sequence: 3}) {
		t.Fatal("non-text clipboard content did not invalidate older incoming writes")
	}
}

func TestGuestFencesLateAndUnrelatedClipboardWrites(t *testing.T) {
	guest, err := NewGuestClipboard("vm100", SessionID{2}, 8)
	if err != nil {
		t.Fatal(err)
	}
	if err := guest.SetLease(Packet{Kind: SetLease, Session: SessionID{2}, Lease: 5}); err != nil {
		t.Fatal(err)
	}
	latest := Packet{Kind: Deliver, Session: SessionID{2}, Order: 3, Lease: 5, Update: Update{"mac", SessionID{1}, 5, 5, "new"}}
	if !guest.AcceptWrite(latest) || guest.AcceptWrite(latest) {
		t.Fatal("clipboard write did not apply exactly once")
	}
	old := latest
	old.Order--
	if guest.AcceptWrite(old) {
		t.Fatal("a lower Mac acceptance order could overwrite newer text")
	}
	wrongGuest := latest
	wrongGuest.Order++
	wrongGuest.Session = SessionID{3}
	if guest.AcceptWrite(wrongGuest) {
		t.Fatal("clipboard write was accepted for another guest connection")
	}
	guest.Observe("private", true)
	newer := latest
	newer.Order++
	if guest.AcceptWrite(newer) {
		t.Fatal("a pending write would overwrite a newer local copy")
	}
	if err := guest.SetLease(Packet{Kind: SetLease, Session: SessionID{2}, Lease: 0}); err != nil {
		t.Fatal(err)
	}
	newer.Sequence = 1
	if guest.AcceptWrite(newer) {
		t.Fatal("a focused write arrived after the focus lease was cleared")
	}
	newer.Lease = 0
	if !guest.AcceptWrite(newer) {
		t.Fatal("explicit write was blocked when automatic sharing was paused")
	}
}

func TestPausedGuestRevisionProtectsExplicitTransfer(t *testing.T) {
	router := connectedRouter(t, Focused)
	pending, err := router.SendCurrent("vm104", Update{"mac", SessionID{1}, 1, 0, "text"})
	if err != nil || len(pending) != 1 || !router.CanDeliver(pending[0]) {
		t.Fatalf("could not queue a manual clipboard transfer: %v", err)
	}
	if !router.TrackRevision("vm104", SessionID{3}, 1) || router.CanDeliver(pending[0]) {
		t.Fatal("a new local revision did not protect the unfocused guest's clipboard")
	}
}
