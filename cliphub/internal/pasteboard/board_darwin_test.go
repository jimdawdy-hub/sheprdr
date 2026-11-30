package pasteboard

import (
	"fmt"
	"os"
	"runtime"
	"testing"
	"time"
)

func TestPrivatePasteboardPreservesUTF8AndRejectsStaleWrites(t *testing.T) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	board, err := openNamed(fmt.Sprintf("org.sheprdr.test.%d.%d", os.Getpid(), time.Now().UnixNano()))
	if err != nil {
		t.Fatal(err)
	}
	defer board.Close()
	start, err := board.Read(1024)
	if err != nil {
		t.Fatal(err)
	}
	const text = "Une ligne\né猫"
	next, applied, err := board.Write(start.Revision, text)
	if err != nil || !applied || next == start.Revision {
		t.Fatalf("pasteboard did not assign a change count: %d %v %v", next, applied, err)
	}
	sample, err := board.Read(1024)
	if err != nil || !sample.PlainText || sample.Text != text || sample.Revision != next {
		t.Fatal("private pasteboard did not retain exact multiline Unicode and its change count")
	}
	if _, applied, err := board.Write(start.Revision, "stale"); err != nil || applied {
		t.Fatalf("old change count overwrote the clipboard: %v %v", applied, err)
	}
	oversize, err := board.Read(2)
	if err != nil || oversize.PlainText || oversize.Text != "" || oversize.Revision != next {
		t.Fatal("byte-limited read returned an oversized pasteboard value")
	}
	repeated, applied, err := board.Write(next, text)
	if err != nil || !applied || repeated == next {
		t.Fatal("repeated text did not get a distinct platform change count")
	}
}
