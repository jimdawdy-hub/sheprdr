package host

import (
	"reflect"
	"testing"

	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

func TestOneWayHostDoesNotArmGuestOnFocusOrReconnect(t *testing.T) {
	focus, err := NewFocus(clipboard.MacToGuest, 1024, "mac", clipboard.SessionID{1}, "guest")
	if err != nil {
		t.Fatal(err)
	}
	for _, session := range []clipboard.SessionID{{2}, {3}} {
		if changes, err := focus.Connect("guest", session); err != nil || len(changes) > 0 {
			t.Errorf("guest connection requested clipboard data: %v %v", changes, err)
		}
		if changes := focus.Select("guest"); len(changes) > 0 || focus.GuestLease("guest") != 0 {
			t.Errorf("guest selected for reading: %v", changes)
		}
		if focus.LocalLease() == 0 {
			t.Error("guest focus disabled local copies")
		}
		focus.Disconnect("guest", session)
	}
}

func TestSwitchWaitsForPreviousGuestToPause(t *testing.T) {
	focus := connectedFocus(t)
	start := focus.Select("vm100")
	if len(start) != 1 || start[0].Guest != "vm100" || start[0].Packet.Lease == 0 || focus.LocalLease() != 0 {
		t.Fatalf("initial activation was not fenced by an acknowledgement: %+v", start)
	}
	ack := start[0].Packet
	ack.Kind = clipboard.LeaseReady
	if got := focus.Acknowledge("vm100", ack); len(got) != 0 || focus.LocalLease() != ack.Lease {
		t.Fatal("guest acknowledgement did not arm Mac publication")
	}

	stop := focus.Select("vm104")
	expected := []Control{{Guest: "vm100", Packet: clipboard.Packet{
		Kind: clipboard.SetLease, Session: clipboard.SessionID{2},
	}}}
	if !reflect.DeepEqual(stop, expected) || focus.LocalLease() != 0 {
		t.Fatalf("new guest was armed before the old guest paused: %+v", stop)
	}
	if got := focus.Acknowledge("vm100", ack); len(got) != 0 {
		t.Fatal("an out-of-date acknowledgement advanced the focus transition")
	}
	pauseAck := stop[0].Packet
	pauseAck.Kind = clipboard.LeaseReady
	next := focus.Acknowledge("vm100", pauseAck)
	if len(next) != 1 || next[0].Guest != "vm104" || next[0].Packet.Lease <= ack.Lease || focus.LocalLease() != 0 {
		t.Fatalf("did not activate VM104 with a fresh lease: %+v", next)
	}
	newAck := next[0].Packet
	newAck.Kind = clipboard.LeaseReady
	focus.Acknowledge("vm104", newAck)
	if focus.LocalLease() != newAck.Lease {
		t.Fatal("new guest confirmation did not restore clipboard publication")
	}
}

func TestLostOldGuestUnblocksNewFocusAndRetiresOldSession(t *testing.T) {
	focus := connectedFocus(t)
	start := focus.Select("vm100")
	if len(start) != 1 {
		t.Fatalf("expected VM100 activation: %+v", start)
	}
	stale := start[0].Packet
	stale.Kind = clipboard.LeaseReady
	focus.Select("vm104")
	after := focus.Disconnect("vm100", clipboard.SessionID{2})
	if len(after) != 1 || after[0].Guest != "vm104" || len(focus.Acknowledge("vm100", stale)) != 0 {
		t.Fatalf("old guest disappearance held or disturbed the new focus: %+v", after)
	}
}

func connectedFocus(t *testing.T) *Focus {
	t.Helper()
	focus, err := NewFocus(clipboard.Focused, 1<<20, "mac", clipboard.SessionID{1}, "vm100", "vm104")
	if err != nil {
		t.Fatal(err)
	}
	for i, name := range []string{"vm100", "vm104"} {
		if actions, err := focus.Connect(name, clipboard.SessionID{byte(i + 2)}); err != nil || len(actions) != 0 {
			t.Fatalf("unfocused reconnect changed a clipboard lease: %v", err)
		}
	}
	return focus
}
