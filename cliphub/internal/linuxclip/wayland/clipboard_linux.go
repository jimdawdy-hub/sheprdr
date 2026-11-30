//go:build linux

// Package wayland observes and serves a single Wayland seat with ext-data-control.
// The data-control bindings come from the wayland-protocols 1.49 staging XML,
// SHA-256 293deba5dfdb974fbcf8dcf891a30a51a36a8bba0047dc6bdf6a03194089b7fb.
package wayland

/*
#cgo pkg-config: wayland-client
#include "client.h"
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"os"
	"runtime"
	"syscall"
	"unicode/utf8"
	"unsafe"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip"
)

var errUnavailable = errors.New("Wayland data-control clipboard unavailable")

type writeRequest struct {
	context context.Context
	text    string
	result  chan error
}

type Clipboard struct {
	changes chan linuxclip.Change
	writes  chan writeRequest
	wake    *os.File
	reader  *os.File
	handle  syscall.RawConn
	cancel  context.CancelFunc
	done    chan struct{}
	limit   int
}

func Open(ctx context.Context, display string, maxBytes int) (*Clipboard, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if display == "" || maxBytes < 1 || maxBytes > 1<<20 {
		return nil, errUnavailable
	}
	reader, wake, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	handle, err := wake.SyscallConn()
	if err != nil {
		reader.Close()
		wake.Close()
		return nil, err
	}
	runCtx, cancel := context.WithCancel(ctx)
	board := &Clipboard{
		changes: make(chan linuxclip.Change, 32), writes: make(chan writeRequest, 4),
		wake: wake, reader: reader, handle: handle, done: make(chan struct{}), cancel: cancel, limit: maxBytes,
	}
	ready := make(chan error, 1)
	go board.run(runCtx, display, ready)
	select {
	case err := <-ready:
		if err != nil {
			board.Close()
			return nil, err
		}
	case <-ctx.Done():
		board.Close()
		return nil, ctx.Err()
	}
	return board, nil
}

func (b *Clipboard) Changes() <-chan linuxclip.Change { return b.changes }

func (b *Clipboard) Write(ctx context.Context, text string) error {
	if len(text) > b.limit || !utf8.ValidString(text) {
		return errors.New("invalid Wayland clipboard text")
	}
	request := writeRequest{context: ctx, text: text, result: make(chan error, 1)}
	select {
	case b.writes <- request:
	case <-ctx.Done():
		return ctx.Err()
	case <-b.done:
		return errUnavailable
	}
	b.signal()
	select {
	case err := <-request.result:
		return err
	case <-ctx.Done():
		return ctx.Err()
	case <-b.done:
		return errUnavailable
	}
}

func (b *Clipboard) signal() {
	b.handle.Control(func(fd uintptr) {
		syscall.Write(int(fd), []byte{1})
	})
}

func (b *Clipboard) Close() error {
	b.cancel()
	b.signal()
	<-b.done
	return nil
}

func (b *Clipboard) run(ctx context.Context, display string, ready chan<- error) {
	defer close(b.done)
	defer close(b.changes)
	defer b.reader.Close()
	defer b.wake.Close()
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	var token [24]byte
	rand.Read(token[:])
	marker := C.CString("application/x-sheprdr-" + hex.EncodeToString(token[:]))
	name := C.CString(display)
	fd := C.int(b.reader.Fd())
	client := C.clip_open(name, marker, C.size_t(b.limit), fd)
	C.free(unsafe.Pointer(marker))
	C.free(unsafe.Pointer(name))
	if client == nil {
		ready <- errUnavailable
		return
	}
	defer C.clip_close(client)
	ready <- nil
	for ctx.Err() == nil {
		result := C.clip_poll(client, fd, 100)
		if result < 0 || !b.publish(ctx, client) {
			return
		}
		if result == 1 {
			var wake [32]byte
			b.reader.Read(wake[:])
			select {
			case command := <-b.writes:
				b.write(client, command)
			default:
			}
			if len(b.writes) != 0 {
				b.signal()
			}
		}
	}
}

func (b *Clipboard) publish(ctx context.Context, client *C.ClipClient) bool {
	for {
		var text *C.char
		var length C.size_t
		event := C.clip_next(client, &text, &length)
		if event == 0 {
			return true
		}
		change := linuxclip.Change{}
		if event == 2 {
			change.Text = C.GoStringN(text, C.int(length))
			C.free(unsafe.Pointer(text))
			change.PlainText = utf8.ValidString(change.Text)
			if !change.PlainText {
				continue
			}
		}
		select {
		case b.changes <- change:
		case <-ctx.Done():
			return false
		}
	}
}

func (b *Clipboard) write(client *C.ClipClient, request writeRequest) {
	if err := request.context.Err(); err != nil {
		request.result <- err
		return
	}
	if len(b.changes) != 0 || C.clip_pending(client) == true {
		request.result <- linuxclip.ErrLocalChange
		return
	}
	text := C.CString(request.text)
	defer C.free(unsafe.Pointer(text))
	if !bool(C.clip_own(client, text, C.size_t(len(request.text)))) {
		request.result <- errUnavailable
		return
	}
	request.result <- nil
}
