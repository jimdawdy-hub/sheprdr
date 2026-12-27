package pasteboard

/*
#cgo LDFLAGS: -framework AppKit
#include "bridge.h"
#include <stdlib.h>
*/
import "C"

import (
	"errors"
	"unsafe"
	"unicode/utf8"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/host"
)

var errPasteboard = errors.New("Mac pasteboard is unavailable")

// Board is driven by the main clipboard event loop. A different limit needs
// a fresh read even when it requests the same pasteboard change count.
type Board struct {
	handle   unsafe.Pointer
	named    bool
	cached   host.Sample
	lastSize int
}

func Open() (*Board, error) { return openNamed("") }

func openNamed(name string) (*Board, error) {
	var cname *C.char
	if name != "" {
		cname = C.CString(name)
		defer C.free(unsafe.Pointer(cname))
	}
	handle := C.sheprdr_pasteboard_open(cname)
	if handle == nil {
		return nil, errPasteboard
	}
	return &Board{handle: handle, named: name != ""}, nil
}

func (b *Board) Close() {
	if b.handle != nil {
		C.sheprdr_pasteboard_close(b.handle, C.bool(b.named))
		b.handle = nil
		b.cached = host.Sample{}
	}
}

func (b *Board) Read(maxBytes int, explicit bool) (host.Sample, error) {
	if b.handle == nil || maxBytes < 1 || maxBytes > 1<<20 {
		return host.Sample{}, errPasteboard
	}
	revision := int64(C.sheprdr_pasteboard_revision(b.handle))
	if revision < 0 {
		return host.Sample{}, errPasteboard
	}
	if !explicit && b.cached.Revision == revision && b.lastSize == maxBytes {
		return b.cached, nil
	}
	var sample C.SheprdrPasteboardSample
	if !C.sheprdr_pasteboard_read(b.handle, C.size_t(maxBytes), C.bool(explicit), &sample) {
		return host.Sample{}, errPasteboard
	}
	defer C.free(unsafe.Pointer(sample.text))
	result := host.Sample{
		Revision: int64(sample.revision), PlainText: bool(sample.plain_text),
		Text: C.GoStringN(sample.text, C.int(sample.length)),
	}
	if !explicit {
		b.cached, b.lastSize = result, maxBytes
	}
	return result, nil
}

func (b *Board) Write(expected int64, text string) (int64, bool, error) {
	if b.handle == nil || len(text) > 1<<20 || !utf8.ValidString(text) {
		return expected, false, errPasteboard
	}
	contents := C.CString(text)
	defer C.free(unsafe.Pointer(contents))
	var revision C.int64_t
	switch C.sheprdr_pasteboard_write(b.handle, C.int64_t(expected), contents, C.size_t(len(text)), &revision) {
	case 1:
		return int64(revision), true, nil
	case 0:
		return expected, false, nil
	default:
		return expected, false, errPasteboard
	}
}
