package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"testing"
	"testing/synctest"
	"time"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/host"
	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

func TestDesktopLease(t *testing.T) {
	local, ui := net.Pipe()
	link, guest := net.Pipe()
	defer local.Close()
	defer ui.Close()
	defer link.Close()
	defer guest.Close()
	deadline := time.Now().Add(4 * time.Second)
	ui.SetDeadline(deadline)
	guest.SetDeadline(deadline)
	result := make(chan error, 1)
	go func() {
		result <- run(t.Context(), []string{"--target", "lab", "--kind", "x11", "--id", "desk"},
			local, local, func(context.Context, string) (host.Link, error) { return link, nil })
	}()
	output := json.NewDecoder(ui)
	input := json.NewEncoder(ui)
	var seed [12]byte
	rand.Read(seed[:])
	value := hex.EncodeToString(seed[:])
	send := func(v any) {
		if err := input.Encode(v); err != nil {
			t.Fatal("command failed")
		}
	}
	next := func() (string, int64) {
		for {
			var msg struct {
				ID       int64
				State    string
				Revision int64
				Explicit bool
				Text     string
			}
			if output.Decode(&msg) != nil {
				t.Fatal("missing status or board request")
			}
			if msg.State == "read" {
				sample := map[string]any{"kind": "sample", "id": msg.ID, "revision": 7}
				if msg.Explicit {
					sample["text"] = value
				}
				send(sample)
				continue
			}
			if msg.State == "write" {
				if msg.Revision != 7 || msg.Text != value {
					t.Fatal("wrong write or revision")
				}
				send(map[string]any{"kind": "written", "id": msg.ID, "revision": 8, "applied": true})
			}
			return msg.State, msg.Revision
		}
	}
	session := clipboard.SessionID{2}
	write := func(p clipboard.Packet) {
		if err := clipboard.WritePacket(guest, p, 1024); err != nil {
			t.Fatal(err)
		}
	}
	read := func() clipboard.Packet {
		p, err := clipboard.ReadPacket(guest, 1024)
		if err != nil {
			t.Fatal(err)
		}
		return p
	}
	send(map[string]any{"kind": "focus", "target": "desk"})
	go func() { clipboard.WritePacket(guest, clipboard.Packet{Kind: clipboard.Hello, Session: session}, 1024) }()
	if state, _ := next(); state != "connected" {
		t.Fatal("expected connection")
	}
	lease := read()
	if lease.Kind != clipboard.SetLease || lease.Lease == 0 {
		t.Fatal("expected focus lease")
	}
	lease.Kind = clipboard.LeaseReady
	write(lease)
	if state, _ := next(); state != "focused" {
		t.Fatal("expected focus")
	}
	send(map[string]any{"kind": "send_at", "target": "desk", "revision": 6})
	if state, r := next(); state != "send_failed" || r != 6 {
		t.Fatal("stale copy was accepted")
	}
	send(map[string]any{"kind": "send_at", "target": "desk", "revision": 7})
	// Answer the synchronous read before waiting for the delivery on the other pipe.
	var req struct {
		ID       int64
		State    string
		Explicit bool
	}
	for !req.Explicit {
		if output.Decode(&req) != nil || req.State != "read" {
			t.Fatal("expected board request")
		}
		send(map[string]any{"kind": "sample", "id": req.ID, "revision": 7, "text": value})
	}
	if p := read(); p.Kind != clipboard.Deliver || p.Update.Text != value {
		t.Fatal("missing delivery")
	}
	if p := read(); p.Kind != clipboard.SetLease || p.Lease != lease.Lease {
		t.Fatal("missing barrier")
	}
	write(lease)
	// The lease restores the focus badge after the earlier send_failed.
	if state, _ := next(); state != "focused" {
		t.Fatal("expected focus to be restored")
	}
	if state, r := next(); state != "sent" || r != 7 {
		t.Fatal("missing confirmed revision")
	}
	// A different selection clears the targeted echo suppression.
	rand.Read(seed[:])
	value = hex.EncodeToString(seed[:])
	write(clipboard.Packet{Kind: clipboard.Copied, Update: clipboard.Update{
		Origin: "desk", Session: session, Sequence: 1, Lease: lease.Lease, Text: value,
	}})
	if state, _ := next(); state != "write" {
		t.Fatal("guest copy did not reach Qt")
	}
	ui.Close()
	select {
	case <-result:
	case <-time.After(time.Second):
		t.Fatal("helper hung on EOF")
	}
}

func TestInvalidDestination(t *testing.T) {
	if run(t.Context(), []string{"--id", "desk", "--target", "-bad", "--kind", "x11"}, nil, io.Discard, nil) == nil {
		t.Fatal("accepted invalid SSH target")
	}
}

func TestLateSample(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		hostSide, ui := net.Pipe()
		defer hostSide.Close()
		defer ui.Close()
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		b := board{ctx: ctx, output: json.NewEncoder(hostSide), replies: make(chan message, 1)}
		go b.read(hostSide, "desk", 64, make(chan host.Command), cancel)
		go func() {
			defer ui.Close()
			dec, enc := json.NewDecoder(ui), json.NewEncoder(ui)
			var first, second struct{ ID int64 }
			if dec.Decode(&first) != nil || dec.Decode(&second) != nil {
				return
			}
			enc.Encode(map[string]any{"kind": "sample", "id": first.ID, "revision": 1})
			enc.Encode(map[string]any{"kind": "sample", "id": second.ID, "revision": 2})
			<-ctx.Done()
		}()
		if _, err := b.Read(64, false); err == nil {
			t.Fatal("first read did not time out")
		}
		sample, err := b.Read(64, false)
		if err != nil || sample.Revision != 2 {
			t.Fatalf("second read used revision %d, want 2", sample.Revision)
		}
	})
}
