package sync

import (
	"bytes"
	"io"
	"reflect"
	"testing"
)

func TestFocusedRoutingThroughClipboardWire(t *testing.T) {
	router := connectedRouter(t, Focused)
	if got := route(t, router, Update{"mac", SessionID{1}, 1, 0, "before"}); len(got) != 0 {
		t.Fatal("copy without a focus target was forwarded")
	}

	router.SetFocus("vm100")
	lease := router.Lease("vm100")
	if lease == 0 || router.Lease("vm104") != 0 || router.Lease("mac") != lease {
		t.Fatal("focused observation was not limited to the Mac and VM100")
	}

	copy := Update{"mac", SessionID{1}, 2, lease, "é\n猫"}
	var wire bytes.Buffer
	if err := WriteUpdate(&wire, copy, 6); err != nil {
		t.Fatal(err)
	}
	decoded, err := ReadUpdate(&wire, 6)
	if err != nil || decoded != copy {
		t.Fatalf("clipboard update failed to round trip: %v", err)
	}
	got := route(t, router, decoded)
	want := []Delivery{{Update: copy, Target: "vm100", TargetSession: SessionID{2}, Order: 1, authorization: lease}}
	if !reflect.DeepEqual(got, want) || !router.CanDeliver(got[0]) {
		t.Fatalf("focused Mac copy did not route exclusively to VM100: %+v", got)
	}
	returnCopy := Update{"vm100", SessionID{2}, 1, lease, "reply"}
	got = route(t, router, returnCopy)
	if len(got) != 1 || got[0].Target != "mac" || got[0].TargetSequence != 2 {
		t.Fatalf("VM100 copy did not route exclusively to the Mac: %+v", got)
	}
	if got := route(t, router, Update{"vm104", SessionID{3}, 1, lease, "other"}); len(got) != 0 {
		t.Fatal("unfocused clipboard forwarded text")
	}
	if got := route(t, router, returnCopy); len(got) != 0 {
		t.Fatal("duplicate clipboard sequence was forwarded")
	}
}

func TestMacToGuestDeliversMacCopiesWithoutGrantingGuestsReadAccess(t *testing.T) {
	router := connectedRouter(t, Mode("mac_to_guest"))
	router.SetFocus("vm100")
	lease := router.Lease("mac")
	if lease == 0 || router.Lease("vm100") != 0 || router.Lease("vm104") != 0 {
		t.Fatal("only the Mac should be authorized to publish clipboard text")
	}
	copies := route(t, router, Update{"mac", SessionID{1}, 1, lease, "hello"})
	if len(copies) != 2 || copies[0].Target != "vm100" || copies[1].Target != "vm104" {
		t.Fatalf("wrong destinations for Mac copy: %+v", copies)
	}
	if got := route(t, router, Update{"vm100", SessionID{2}, 1, lease, "guest"}); len(got) != 0 {
		t.Fatal("guest copy escaped one-way mode")
	}
}

func TestFocusChangeCancelsPendingRoutesAndRejectsAnOldLease(t *testing.T) {
	router := connectedRouter(t, Focused)
	router.SetFocus("vm100")
	oldLease := router.Lease("mac")
	pending := route(t, router, Update{"mac", SessionID{1}, 1, oldLease, "queued"})
	if len(pending) != 1 {
		t.Fatalf("expected a pending VM100 delivery: %+v", pending)
	}

	router.SetFocus("vm104")
	router.SetFocus("vm100")
	if router.CanDeliver(pending[0]) {
		t.Fatal("pending write was valid after changing away and back")
	}
	if got := route(t, router, Update{"vm100", SessionID{2}, 1, oldLease, "old"}); len(got) != 0 {
		t.Fatal("a clipboard event from the previous focus lease was forwarded")
	}
	if got := route(t, router, Update{"vm100", SessionID{2}, 2, router.Lease("vm100"), "fresh"}); len(got) != 1 || got[0].Target != "mac" {
		t.Fatalf("fresh clipboard change did not reach the Mac: %+v", got)
	}
}

func TestReconnectCancelsPendingAndAcceptsFreshSequences(t *testing.T) {
	router := connectedRouter(t, Shared)
	lease := router.Lease("vm100")
	pending := route(t, router, Update{"vm100", SessionID{2}, 5, lease, "old"})
	if len(pending) != 2 {
		t.Fatalf("expected two shared destinations: %+v", pending)
	}

	router.Disconnect("vm100", SessionID{2})
	if err := router.Connect("vm100", SessionID{4}); err != nil {
		t.Fatal(err)
	}
	router.Disconnect("vm100", SessionID{2})
	if router.CanDeliver(pending[0]) {
		t.Fatal("a delivery from a retired connection remained valid")
	}
	if got := route(t, router, Update{"vm100", SessionID{2}, 6, lease, "stale"}); len(got) != 0 {
		t.Fatal("retired connection forwarded clipboard text")
	}
	got := route(t, router, Update{"vm100", SessionID{4}, 1, router.Lease("vm100"), "new"})
	if len(got) != 2 || got[0].Order <= pending[0].Order {
		t.Fatalf("reconnect did not accept a fresh sequence in Mac order: %+v", got)
	}
}

func TestSharedRejectsPendingOverwriteAfterNewerLocalCopy(t *testing.T) {
	router := connectedRouter(t, Shared)
	pending := route(t, router, Update{"mac", SessionID{1}, 1, router.Lease("mac"), "one"})
	if len(pending) != 2 || pending[0].Target != "vm100" || pending[1].Target != "vm104" {
		t.Fatalf("shared mode did not fan out once to each guest: %+v", pending)
	}
	newer := route(t, router, Update{"vm100", SessionID{2}, 1, router.Lease("vm100"), "one"})
	if len(newer) != 2 || router.CanDeliver(pending[0]) || router.CanDeliver(pending[1]) {
		t.Fatal("new copy did not supersede its own incoming write and the older shared delivery")
	}
	if newer[0].Target != "mac" || newer[0].Order <= pending[0].Order {
		t.Fatal("identical text from another origin did not enter Mac acceptance order")
	}
}

func TestQueuedClipboardWriteCannotOverwriteNewerDelivery(t *testing.T) {
	router := connectedRouter(t, Focused)
	router.SetFocus("vm100")
	lease := router.Lease("mac")
	old := route(t, router, Update{"mac", SessionID{1}, 1, lease, "old"})
	newer := route(t, router, Update{"mac", SessionID{1}, 2, lease, "new"})
	if len(old) != 1 || len(newer) != 1 || router.CanDeliver(old[0]) || !router.CanDeliver(newer[0]) {
		t.Fatal("an older queued write remained eligible after a newer copy")
	}
}

func TestManualClipboardCanSendAnAlreadyObservedMacCopy(t *testing.T) {
	router := connectedRouter(t, Focused)
	copy := Update{"mac", SessionID{1}, 1, 0, "before"}
	if got := route(t, router, copy); len(got) != 0 {
		t.Fatal("copy without a focus target was forwarded")
	}
	router.SetFocus("vm100")
	got, err := router.SendCurrent("vm100", copy)
	if err != nil || len(got) != 1 || got[0].Update.Text != copy.Text || !router.CanDeliver(got[0]) {
		t.Fatalf("explicit send did not deliver existing Mac text: %+v, %v", got, err)
	}
}

func TestManualClipboardTransferUsesExplicitTargetAndAllowsRepeatedText(t *testing.T) {
	router := connectedRouter(t, Focused)
	for i, text := range []string{"A", "B", "A"} {
		copy := Update{"mac", SessionID{1}, uint64(i + 1), 0, text}
		got, err := router.SendCurrent("vm104", copy)
		if err != nil || len(got) != 1 || got[0].Target != "vm104" || !router.CanDeliver(got[0]) {
			t.Fatalf("manual transfer %d did not target VM104: %+v, %v", i, got, err)
		}
	}
}

func TestUpdateWireRejectsOversizeBeforeReadingText(t *testing.T) {
	copy := Update{"vm100", SessionID{2}, 1, 1, "1234567"}
	var wire bytes.Buffer
	if err := WriteUpdate(&wire, copy, 7); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadUpdate(&wire, 6); err == nil || wire.Len() != len(copy.Text) {
		t.Fatalf("oversized clipboard consumed its body: %v, %d left", err, wire.Len())
	}
	if err := WriteUpdate(shortClipboardWriter{}, copy, 7); err != io.ErrShortWrite {
		t.Fatalf("short write was not reported: %v", err)
	}
}

type shortClipboardWriter struct{}

func (shortClipboardWriter) Write(p []byte) (int, error) { return len(p) - 1, nil }

func connectedRouter(t *testing.T, mode Mode) *Router {
	t.Helper()
	router, err := NewRouter(mode, 1<<20, "mac", "vm100", "vm104")
	if err != nil {
		t.Fatal(err)
	}
	for i, id := range []string{"mac", "vm100", "vm104"} {
		if err := router.Connect(id, SessionID{byte(i + 1)}); err != nil {
			t.Fatal(err)
		}
	}
	return router
}

func route(t *testing.T, router *Router, update Update) []Delivery {
	t.Helper()
	got, err := router.Accept(update.Origin, update)
	if err != nil {
		t.Fatal(err)
	}
	return got
}
