package pasteboard

import (
	"context"
	"fmt"
	"net"
	"os"
	"os/exec"
	"runtime"
	"testing"
	"time"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/host"
	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

func copyMarkedText(t *testing.T, name, marker string) int64 {
	t.Helper()
	const copyMarked = `ObjC.import("AppKit")
function run([name, marker]) {
    const board = $.NSPasteboard.pasteboardWithName(name)
    board.clearContents
    if (!board.setStringForType("private text", $.NSPasteboardTypeString) ||
        !board.setStringForType("file:///tmp/test", marker)) throw Error("pasteboard setup failed")
    return board.changeCount
}`
	out, err := exec.Command("/usr/bin/osascript", "-l", "JavaScript", "-e", copyMarked, name, marker).CombinedOutput()
	if err != nil {
		t.Fatalf("writing %s: %v %s", marker, err, out)
	}
	var change int64
	if _, err := fmt.Sscan(string(out), &change); err != nil {
		t.Fatal(err)
	}
	return change
}

func TestPrivatePasteboardSkipsMarkedTextForAutomaticSharing(t *testing.T) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	name := fmt.Sprintf("org.sheprdr.test.%d.%d", os.Getpid(), time.Now().UnixNano())
	board, err := openNamed(name)
	if err != nil {
		t.Fatal(err)
	}
	defer board.Close()
	for _, marker := range []string{"org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "public.file-url"} {
		revision := copyMarkedText(t, name, marker)
		sample, err := board.Read(1024, false)
		if err != nil || sample.PlainText || sample.Text != "" || sample.Revision != revision {
			t.Errorf("automatic read must retain only the revision for %s: %+v %v, want revision %d", marker, sample, err, revision)
		}
	}
}

func TestPrivatePasteboardExplicitSendAllowsMarkedTextButSkipsFiles(t *testing.T) {
	for _, test := range []struct {
		marker string
		stale  bool
	}{
		{"org.nspasteboard.ConcealedType", true},
		{"org.nspasteboard.ConcealedType", false},
		{"org.nspasteboard.TransientType", false},
		{"public.file-url", false},
	} {
		t.Run(fmt.Sprintf("%s/stale=%t", test.marker, test.stale), func(t *testing.T) {
			runtime.LockOSThread()
			defer runtime.UnlockOSThread()
			name := fmt.Sprintf("org.sheprdr.test.%d.%d", os.Getpid(), time.Now().UnixNano())
			board, err := openNamed(name)
			if err != nil {
				t.Fatal(err)
			}
			defer board.Close()
			clicked := copyMarkedText(t, name, test.marker)
			revision := clicked
			if test.stale {
				revision = copyMarkedText(t, name, test.marker)
				if revision == clicked {
					t.Fatal("new copy must have a distinct change count")
				}
			}
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
			defer cancel()
			mac, guest := net.Pipe()
			defer guest.Close()
			packet := make(chan clipboard.Packet, 1)
			go func() {
				clipboard.WritePacket(guest, clipboard.Packet{Kind: clipboard.Hello, Session: clipboard.SessionID{1}}, 1024)
				p, _ := clipboard.ReadPacket(guest, 1024)
				packet <- p
				if p.Kind == clipboard.Deliver {
					ack, _ := clipboard.ReadPacket(guest, 1024)
					ack.Kind = clipboard.LeaseReady
					clipboard.WritePacket(guest, ack, 1024)
				}
			}()
			commands := make(chan host.Command, 1)
			var state string
			host.Run(ctx, clipboard.MacToGuest, 1024, "mac", []string{"guest"}, board,
				func(context.Context, string) (host.Link, error) { return mac, nil }, commands, func(status host.Status) {
					if status.State == "connected" {
						commands <- host.Command{Kind: "send_at", Target: "guest", Revision: &clicked}
						return
					}
					state = status.State
					cancel()
				})
			mac.Close()
			p := <-packet
			if test.stale {
				if state != "send_failed" || p.Kind == clipboard.Deliver {
					t.Errorf("stale click exposed a later concealed copy: %s", state)
				}
			} else if test.marker == "public.file-url" {
				if state != "no_text" || p.Kind == clipboard.Deliver {
					t.Error("file URL was offered as text")
				}
			} else if state != "sent" || p.Kind != clipboard.Deliver || p.Update.Text != "private text" {
				t.Errorf("explicit send lost marked text: %s", state)
			}
			if sample, err := board.Read(1024, false); err != nil || sample != (host.Sample{Revision: revision}) {
				t.Error("explicit send exposed text to automatic reads")
			}
		})
	}
}

func TestPrivatePasteboardPreservesUTF8AndRejectsStaleWrites(t *testing.T) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	board, err := openNamed(fmt.Sprintf("org.sheprdr.test.%d.%d", os.Getpid(), time.Now().UnixNano()))
	if err != nil {
		t.Fatal(err)
	}
	defer board.Close()
	start, err := board.Read(1024, false)
	if err != nil {
		t.Fatal(err)
	}
	const text = "Une ligne\né猫"
	next, applied, err := board.Write(start.Revision, text)
	if err != nil || !applied || next == start.Revision {
		t.Fatalf("pasteboard did not assign a change count: %d %v %v", next, applied, err)
	}
	sample, err := board.Read(1024, false)
	if err != nil || !sample.PlainText || sample.Text != text || sample.Revision != next {
		t.Fatal("private pasteboard did not retain exact multiline Unicode and its change count")
	}
	if _, applied, err := board.Write(start.Revision, "stale"); err != nil || applied {
		t.Fatalf("old change count overwrote the clipboard: %v %v", applied, err)
	}
	oversize, err := board.Read(2, false)
	if err != nil || oversize.PlainText || oversize.Text != "" || oversize.Revision != next {
		t.Fatal("byte-limited read returned an oversized pasteboard value")
	}
	repeated, applied, err := board.Write(next, text)
	if err != nil || !applied || repeated == next {
		t.Fatal("repeated text did not get a distinct platform change count")
	}
}
