//go:build linux

// Package x11 is the Phase 6 clipboard backend for a Linux graphical
// session. It watches the CLIPBOARD selection with XFIXES and reads
// external UTF-8 changes with standard ICCCM conversion, including
// inbound INCR for payloads larger than a property reply. It owns
// CLIPBOARD with a dedicated window to publish local text, serving
// TARGETS, UTF8_STRING, STRING, TIMESTAMP, and outbound INCR. Non-text
// clipboard owners are ignored without touching any formats.
//
// All Xlib calls run on one OS-locked goroutine that owns the X event
// queue; callers hand work to it through a channel plus a self-pipe. The
// event loop is the single source of terminal failure: it closes the
// Changes channel when teardown completes.
package x11

import (
	"context"
	"errors"
	"os"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip"
)

var (
	ErrClosed      = errors.New("x11 clipboard is closed")
	ErrInvalidUTF8 = errors.New("clipboard text is not valid UTF-8")
	ErrTextTooLong = errors.New("clipboard text exceeds the configured byte limit")
	ErrBadMaxBytes = errors.New("clipboard byte limit must be between 1 and 1048576")
	errDisplayOpen = errors.New("cannot open X display")
	errNoXFixes    = errors.New("XFIXES extension is not available on this display")
)

const (
	// MaxTextBytes matches the cliphub text-frame ceiling.
	MaxTextBytes = 1 << 20
	// fetchTimeout bounds one external conversion (including its INCR
	// stream). A stalled owner fails that fetch; later changes still
	// arrive.
	fetchTimeout = 3 * time.Second
	// changesBuffer bounds memory if the consumer stalls. The event loop
	// blocks on a full channel (backpressure); it never drops a change.
	changesBuffer = 64
)

type clipboardCmd struct {
	context context.Context
	text    string
	result  chan error
}

// Clipboard is one connection to one X display watching CLIPBOARD.
// Create with Open; Close terminates it. Do not use after Close returns.
// Concurrent Write calls are serialized through the event loop.
type Clipboard struct {
	display string
	max     int

	ready    chan error    // first-connection result from the loop
	loopQuit chan struct{} // one-shot quit request to the loop
	loopDone chan struct{} // closes after the connection has ended
	pipeR    *os.File      // self-pipe read end, polled by the loop
	pipeW    *os.File      // self-pipe write end, one byte per command
	cmds     chan clipboardCmd

	changes chan linuxclip.Change

	mu     sync.Mutex
	err    error // terminal failure, or nil after clean Close
	closed bool

	// loopWG lets Close wait for bounded teardown of the loop goroutine.
	loopWG sync.WaitGroup
}

// Open connects to display ("" = the session default $DISPLAY) and
// starts watching CLIPBOARD. Nothing already on the clipboard is
// replayed: Changes reports only ownership changes observed after Open.
func Open(ctx context.Context, display string, maxBytes int) (*Clipboard, error) {
	if maxBytes < 1 || maxBytes > MaxTextBytes {
		return nil, ErrBadMaxBytes
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}

	c := &Clipboard{
		display:  display,
		max:      maxBytes,
		ready:    make(chan error, 1),
		loopQuit: make(chan struct{}),
		loopDone: make(chan struct{}),
		cmds:     make(chan clipboardCmd, 8),
		changes:  make(chan linuxclip.Change, changesBuffer),
	}
	r, w, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	c.pipeR, c.pipeW = r, w

	c.loopWG.Add(1)
	go c.eventLoop()

	// Report success only after the loop confirms the connection came
	// up and XFIXES is present.
	select {
	case err := <-c.ready:
		if err != nil {
			c.pipeW.Close()
			c.pipeR.Close()
			c.loopWG.Wait()
			return nil, err
		}
	case <-ctx.Done():
		close(c.loopQuit)
		c.wake()
		c.pipeW.Close()
		c.pipeR.Close()
		c.loopWG.Wait()
		return nil, ctx.Err()
	}
	return c, nil
}

// Changes delivers a revision for each external CLIPBOARD ownership change,
// followed by the full text when a bounded plain-text conversion succeeds.
func (c *Clipboard) Changes() <-chan linuxclip.Change { return c.changes }

// Err reports the terminal failure that closed Changes, or nil after a
// clean Close or a Close that followed one.
func (c *Clipboard) Err() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.err
}

// Write takes CLIPBOARD ownership and publishes text for UTF8_STRING
// and STRING requests. Our own writes never appear on Changes. If
// a newer external selection is pending, Write reports ErrLocalChange.
func (c *Clipboard) Write(ctx context.Context, text string) error {
	if len(text) > c.max {
		return ErrTextTooLong
	}
	if !utf8.ValidString(text) {
		return ErrInvalidUTF8
	}
	c.mu.Lock()
	closed := c.closed
	c.mu.Unlock()
	if closed {
		return ErrClosed
	}
	cmd := clipboardCmd{context: ctx, text: text, result: make(chan error, 1)}
	select {
	case c.cmds <- cmd:
	case <-c.loopDone:
		return ErrClosed
	case <-c.loopQuit:
		return ErrClosed
	case <-ctx.Done():
		return ctx.Err()
	}
	c.wake()
	select {
	case err := <-cmd.result:
		return err
	case <-c.loopDone:
		return ErrClosed
	case <-c.loopQuit:
		return ErrClosed
	case <-ctx.Done():
		return ctx.Err()
	}
}

// Close releases CLIPBOARD if we own it, tears down the client, and
// closes Changes. It waits for the event loop to finish (bounded) and
// is idempotent.
func (c *Clipboard) Close() error {
	c.mu.Lock()
	if c.closed {
		c.mu.Unlock()
		c.loopWG.Wait()
		return nil
	}
	c.closed = true
	c.mu.Unlock()

	close(c.loopQuit)
	c.wake()
	c.pipeW.Close()

	done := make(chan struct{})
	go func() { c.loopWG.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		return errors.New("x11 clipboard teardown did not finish in time")
	}
	c.pipeR.Close()
	c.mu.Lock()
	err := c.err
	c.mu.Unlock()
	return err
}

// wake nudges the loop; it polls the pipe only between X events.
func (c *Clipboard) wake() {
	// A full or closed pipe only means a wake is already queued or the
	// loop is exiting; both are handled by the channel waits.
	c.pipeW.Write([]byte{1})
}

// setTerminal records the failure that ended the session (loop only;
// Close reads it after the loop exits).
func (c *Clipboard) setTerminal(err error) {
	c.mu.Lock()
	if c.err == nil {
		c.err = err
	}
	c.mu.Unlock()
}
