package main

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"testing"
	"testing/synctest"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/host"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/remote"
)

type delayedGuestBoard struct {
	text, pending string
	release       chan error
}

func (*delayedGuestBoard) Changes() <-chan linuxclip.Change { return nil }

func (b *delayedGuestBoard) Write(ctx context.Context, text string) error {
	b.pending = text
	select {
	case err := <-b.release:
		if err == nil {
			b.text = text
		}
		return err
	case <-ctx.Done():
		return ctx.Err()
	}
}

func TestDesktopSendWaitsForGuestWrite(t *testing.T) {
	for _, tc := range []struct {
		name      string
		writeErr  error
		wantState string
		wantText  string
	}{
		{"success", nil, "sent", "new"},
		{"failure", errors.New("write failed"), "send_failed", "old"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				guest := &delayedGuestBoard{text: "old", release: make(chan error)}
				connect := func(ctx context.Context, id string) (host.Link, error) {
					link, peer := net.Pipe()
					go remote.Serve(ctx, peer, guest, id, 1024)
					return link, nil
				}
				local, ui := net.Pipe()
				defer local.Close()
				defer ui.Close()
				go run(t.Context(), []string{"--target", "lab", "--id", "desk", "--max-bytes", "1024"},
					local, local, connect)

				var results []host.Status
				go driveDesktopSend(t, ui, func(s host.Status) { results = append(results, s) })

				// Drain all runnable work while the real guest is blocked in Write.
				synctest.Wait()
				if guest.pending != "new" || guest.text != "old" {
					t.Fatal("expected a pending write with the original guest selection intact")
				}
				if len(results) != 0 {
					t.Fatalf("desktop reported %s before the guest write finished", results[0].State)
				}
				guest.release <- tc.writeErr
				synctest.Wait()
				if len(results) != 1 {
					t.Fatalf("expected one send result, got %d", len(results))
				}
				got := results[0]
				if got.State != tc.wantState {
					t.Fatalf("expected one %s for desk revision 7, got %s", tc.wantState, got.State)
				}
				if got.Target != "desk" || got.Revision == nil || *got.Revision != 7 {
					t.Fatal("send result did not identify desk revision 7")
				}
				if guest.text != tc.wantText {
					t.Fatal("unexpected guest selection after write")
				}
			})
		})
	}
}

// Simulate the desktop UI, leaving the host engine and guest protocol intact.
func driveDesktopSend(t *testing.T, ui net.Conn, report func(host.Status)) {
	input, output := json.NewDecoder(ui), json.NewEncoder(ui)
	requested := false
	for {
		var msg struct {
			host.Status
			ID       int64
			Explicit bool
		}
		if input.Decode(&msg) != nil {
			return
		}
		var reply any
		switch msg.State {
		case "read":
			sample := map[string]any{"kind": "sample", "id": msg.ID, "revision": 7}
			if msg.Explicit {
				sample["text"] = "new"
			}
			reply = sample
		case "connected":
			reply = map[string]any{"kind": "focus", "target": "desk"}
		case "focused":
			if requested {
				continue
			}
			requested = true
			reply = map[string]any{"kind": "send_at", "target": "desk", "revision": 7}
		case "sent", "send_failed":
			report(msg.Status)
			continue
		default:
			continue
		}
		if output.Encode(reply) != nil {
			t.Error("desktop command failed")
			return
		}
	}
}
