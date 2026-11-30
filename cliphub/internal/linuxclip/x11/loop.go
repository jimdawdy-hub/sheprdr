//go:build linux

package x11

/*
#cgo pkg-config: x11 xfixes
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/extensions/Xfixes.h>
#include <errno.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// io_exit runs on a lost X connection (installed per-display below).
// After a connection death any further Xlib call dies inside C and
// there is no safe unwind through cgo frames; exit with a distinct code
// so a supervisor sees the clipboard backend died with the session.
static void io_exit(Display *d, void *data) {
	(void)d;
	(void)data;
	_exit(120);
}

// Selection requestors may disappear mid-transfer. Xlib's default error
// handler would terminate the graphical helper on that normal race.
static int selection_error(Display *d, XErrorEvent *event) {
	(void)d;
	switch (event->error_code) {
	case BadWindow:
	case BadAtom:
	case BadMatch:
	case BadValue:
		return 0;
	default:
		_exit(121);
	}
}

static void install_io_exit(Display *d) {
	XSetIOErrorExitHandler(d, io_exit, NULL);
	XSetErrorHandler(selection_error);
}

static int ev_type(XEvent *e) { return e->xany.type; }

// XFixes selection-event accessors.
static Atom fx_selection(XEvent *e) { return ((XFixesSelectionNotifyEvent *)e)->selection; }
static Window fx_owner(XEvent *e) { return ((XFixesSelectionNotifyEvent *)e)->owner; }

// SelectionNotify accessors.
static Window sn_requestor(XEvent *e) { return e->xselection.requestor; }
static Atom sn_selection(XEvent *e) { return e->xselection.selection; }
static Atom sn_property(XEvent *e) { return e->xselection.property; }
static Atom sn_target(XEvent *e) { return e->xselection.target; }

// PropertyNotify accessors.
static Window pn_window(XEvent *e) { return e->xproperty.window; }
static Atom pn_atom(XEvent *e) { return e->xproperty.atom; }
static int pn_state(XEvent *e) { return e->xproperty.state; }

// SelectionRequest accessors.
static Window sr_requestor(XEvent *e) { return e->xselectionrequest.requestor; }
static Atom sr_selection(XEvent *e) { return e->xselectionrequest.selection; }
static Atom sr_target(XEvent *e) { return e->xselectionrequest.target; }
static Atom sr_property(XEvent *e) { return e->xselectionrequest.property; }

// SelectionClear accessors.

// make_owner_window: input-only, never mapped, PropertyChangeMask only.
// It exists to own CLIPBOARD and to be the requestor window for our own
// conversions, so we only ever see our own property notifies.
static Window make_owner_window(Display *d) {
	XSetWindowAttributes attrs;
	memset(&attrs, 0, sizeof attrs);
	attrs.event_mask = PropertyChangeMask;
	return XCreateWindow(d, RootWindow(d, DefaultScreen(d)), 0, 0, 1, 1, 0, 0,
	                     InputOnly, DefaultVisual(d, DefaultScreen(d)),
	                     CWEventMask, &attrs);
}

static Atom a_clipboard(Display *d) { return XInternAtom(d, "CLIPBOARD", False); }
static Atom a_utf8(Display *d) { return XInternAtom(d, "UTF8_STRING", False); }
static Atom a_targets(Display *d) { return XInternAtom(d, "TARGETS", False); }
static Atom a_timestamp(Display *d) { return XInternAtom(d, "TIMESTAMP", False); }
static Atom a_incr(Display *d) { return XInternAtom(d, "INCR", False); }
static Atom a_fetchprop(Display *d) { return XInternAtom(d, "sheprdr_clipboard_in", False); }
static Atom a_clockprop(Display *d) { return XInternAtom(d, "sheprdr_clipboard_clock", False); }

// reply_none refuses a target; reply_with confirms data already written
// to the requestor's property.
static void reply_selection(Display *d, XEvent *rq, Atom property) {
	XEvent n;
	memset(&n, 0, sizeof n);
	n.xselection.type = SelectionNotify;
	n.xselection.display = d;
	n.xselection.requestor = sr_requestor(rq);
	n.xselection.selection = sr_selection(rq);
	n.xselection.target = sr_target(rq);
	n.xselection.property = property;
	n.xselection.time = rq->xselectionrequest.time;
	XSendEvent(d, sr_requestor(rq), False, NoEventMask, &n);
	XFlush(d);
}

static void put_prop8(Display *d, Window w, Atom prop, Atom type, unsigned char *data, int n) {
	XChangeProperty(d, w, prop, type, 8, PropModeReplace, data, n);
	XFlush(d);
}

static void put_prop32(Display *d, Window w, Atom prop, Atom type, unsigned long v) {
	XChangeProperty(d, w, prop, type, 32, PropModeReplace, (unsigned char *)&v, 1);
	XFlush(d);
}

static void put_prop_atoms(Display *d, Window w, Atom prop, Atom *vals, int n) {
	XChangeProperty(d, w, prop, XA_ATOM, 32, PropModeReplace, (unsigned char *)vals, n);
	XFlush(d);
}

// take_prop reads and deletes a property; the caller XFree's *data.
static int take_prop(Display *d, Window w, Atom prop, Atom *type,
                     int *format, unsigned long *nitems, unsigned char **data, int max) {
	unsigned long after;
	int result = XGetWindowProperty(d, w, prop, 0, (max + 3) / 4, True, AnyPropertyType,
	                                type, format, nitems, &after, data);
	if (result != Success) return -1;
	if (after != 0) XDeleteProperty(d, w, prop);
	XFlush(d);
	return after != 0;
}

static void convert_clipboard(Display *d, Window win, Atom target, Atom prop) {
	XConvertSelection(d, a_clipboard(d), target, prop, win, CurrentTime);
	XFlush(d);
}

static Time server_time(Display *d, Window win) {
	Atom clock = a_clockprop(d);
	XChangeProperty(d, win, clock, XA_INTEGER, 8, PropModeReplace, NULL, 0);
	XEvent e;
	XWindowEvent(d, win, PropertyChangeMask, &e);
	return e.xproperty.time;
}

static void own_clipboard(Display *d, Window win, Time now) {
	XSetSelectionOwner(d, a_clipboard(d), win, now);
	XFlush(d);
}

static Bool has_external_change(Display *d, int event_type, Window win) {
	XEvent e;
	if (!XCheckTypedEvent(d, event_type, &e)) return False;
	// Prioritize checking the current owner before serving a pending conversion.
	XPutBackEvent(d, &e);
	return fx_owner(&e) != win;
}

static Window clipboard_owner(Display *d) {
	return XGetSelectionOwner(d, a_clipboard(d));
}

static int xfixes_select(Display *d, Window w) {
	int event_base, error_base;
	if (!XFixesQueryExtension(d, &event_base, &error_base)) return -1;
	int major = 5, minor = 0;
	if (!XFixesQueryVersion(d, &major, &minor)) return -1;
	XFixesSelectSelectionInput(d, w, a_clipboard(d),
	                           XFixesSetSelectionOwnerNotifyMask |
	                           XFixesSelectionWindowDestroyNotifyMask |
	                           XFixesSelectionClientCloseNotifyMask);
	XFlush(d);
	return event_base;
}

static int xfd(Display *d) { return ConnectionNumber(d); }

// wait_ready blocks on the X connection fd and the self-pipe. ms < 0
// waits indefinitely. Returns a bitmask of POLLIN on xfd / POLLIN on the
// pipe (0 or 1), or -1 on a poll error (EINTR retries).
static int wait_ready(int xfd_, int pipefd, int ms) {
	struct pollfd p[2];
	p[0].fd = xfd_;
	p[0].events = POLLIN;
	p[0].revents = 0;
	p[1].fd = pipefd;
	p[1].events = POLLIN;
	p[1].revents = 0;
	int n = poll(p, 2, ms);
	if (n < 0) {
		if (errno == EINTR) return 0;
		return -1;
	}
	int r = 0;
	if (p[0].revents) r |= 2;
	if (p[1].revents) r |= 1;
	return r;
}

// drain_x reads exactly one already-queued X event.
static void drain_x(Display *d, XEvent *e) { XNextEvent(d, e); }
*/
import "C"

import (
	"errors"
	"runtime"
	"time"
	"unicode/utf8"
	"unsafe"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip"
)

var errPollFatal = errors.New("X connection poll failed")

// incrChunkBytes is the outbound INCR chunk size; the requestor drains
// each chunk before the next one is written.
const incrChunkBytes = 65536

type fetchPhase int

const (
	fetchIdle       fetchPhase = iota
	fetchWaitNotify            // XConvertSelection sent, awaiting SelectionNotify
	fetchIncrRecv              // awaiting INCR property chunks from the provider
)

// incrSendState is one outbound INCR transfer to a requestor.
type incrSendState struct {
	requestor C.Window
	property  C.Atom
	target    C.Atom
	text      []byte
	off       int
	deadline  time.Time
}

type atoms struct {
	clipboard, utf8, targets, timestamp, incr C.Atom
	fetchProp                                 C.Atom
}

// eventLoop owns the X connection; it is the only goroutine that calls
// Xlib, and every session state transition happens here. Callers only
// enqueue commands on c.cmds and wake the poll through the self-pipe.
func (c *Clipboard) eventLoop() {
	defer c.loopWG.Done()
	defer close(c.loopDone)
	defer close(c.changes)
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	var cdis *C.char
	if c.display != "" {
		cdis = C.CString(c.display)
		defer C.free(unsafe.Pointer(cdis))
	}
	dpy := C.XOpenDisplay(cdis)
	if dpy == nil {
		c.ready <- errDisplayOpen
		return
	}
	defer C.XCloseDisplay(dpy)
	C.install_io_exit(dpy)

	win := C.make_owner_window(dpy)
	defer C.XDestroyWindow(dpy, win)

	eventBase := C.xfixes_select(dpy, win)
	if eventBase < 0 {
		c.ready <- errNoXFixes
		return
	}

	var a atoms
	a.clipboard = C.a_clipboard(dpy)
	a.utf8 = C.a_utf8(dpy)
	a.targets = C.a_targets(dpy)
	a.timestamp = C.a_timestamp(dpy)
	a.incr = C.a_incr(dpy)
	a.fetchProp = C.a_fetchprop(dpy)

	c.ready <- nil

	// Session state (this goroutine only).
	var (
		serveText  []byte
		ownedAt    C.Time
		fetch      = fetchIdle
		requestor  C.Window
		fetchOwner C.Window
		target     C.Atom
		deadline   time.Time
		incrBuf    []byte
		sending    *incrSendState
	)

	resetFetch := func() {
		fetch = fetchIdle
		incrBuf = nil
		if requestor != 0 {
			C.XDestroyWindow(dpy, requestor)
			requestor = 0
		}
	}
	defer resetFetch()

	startFetch := func(owner C.Window) {
		resetFetch()
		fetch = fetchWaitNotify
		fetchOwner, target = owner, a.utf8
		requestor = C.make_owner_window(dpy)
		deadline = time.Now().Add(fetchTimeout)
		C.convert_clipboard(dpy, requestor, target, a.fetchProp)
	}

	// deliver hands text to the consumer, blocking for backpressure.
	// Returns false if quit was requested while blocked.
	deliver := func(change linuxclip.Change) bool {
		select {
		case c.changes <- change:
			return true
		case <-c.loopQuit:
			return false
		}
	}

	handleFetchDone := func(data []byte) {
		owner := fetchOwner
		if target == C.XA_STRING {
			data = latin1ToUTF8(data)
		}
		resetFetch()
		if len(data) <= c.max && utf8.Valid(data) && C.clipboard_owner(dpy) == owner {
			deliver(linuxclip.Change{Text: string(data), PlainText: true})
		}
	}

	pollMs := func() C.int {
		var until time.Time
		if fetch != fetchIdle {
			until = deadline
		}
		if sending != nil && (until.IsZero() || sending.deadline.Before(until)) {
			until = sending.deadline
		}
		if until.IsZero() {
			return -1
		}
		return C.int(max(0, time.Until(until)) / time.Millisecond)
	}

	xfd := int(C.xfd(dpy))
	pipeFd := int(c.pipeR.Fd())
	lastOwner := C.clipboard_owner(dpy)

	finishSending := func() {
		if sending != nil {
			C.XSelectInput(dpy, sending.requestor, C.NoEventMask)
			C.XFlush(dpy)
			sending = nil
		}
	}

	for {
		// 1. Drain Go commands without blocking.
	drain:
		for {
			select {
			case cmd := <-c.cmds:
				if err := cmd.context.Err(); err != nil {
					cmd.result <- err
					continue
				}
				claimedAt := C.server_time(dpy, win)
				if C.clipboard_owner(dpy) != lastOwner || C.has_external_change(dpy, eventBase, win) != 0 ||
					len(c.changes) != 0 {
					cmd.result <- linuxclip.ErrLocalChange
					continue
				}
				C.own_clipboard(dpy, win, claimedAt)
				if C.clipboard_owner(dpy) != win {
					cmd.result <- linuxclip.ErrLocalChange
					continue
				}
				lastOwner, ownedAt = win, claimedAt
				resetFetch()
				serveText = []byte(cmd.text)
				cmd.result <- nil
			default:
				break drain
			}
		}

		// 2. Quit?
		select {
		case <-c.loopQuit:
			return
		default:
		}

		// 3. Wait for X input, a command, or a fetch/send deadline.
		var rc C.int
		if C.XPending(dpy) == 0 {
			rc = C.wait_ready(C.int(xfd), C.int(pipeFd), pollMs())
		}
		if rc < 0 {
			c.setTerminal(errPollFatal)
			return
		}
		if rc&1 != 0 {
			var b [1]byte
			c.pipeR.Read(b[:]) // swallow; commands drained next pass
		}

		// 4. Process every queued X event, in arrival order.
		for C.XPending(dpy) > 0 {
			var ev C.XEvent
			C.drain_x(dpy, &ev)
			switch int(C.ev_type(&ev)) {

			case int(eventBase): // XFixes selection notify
				if C.fx_selection(&ev) != a.clipboard {
					continue
				}
				owner := C.fx_owner(&ev)
				if owner == win || owner != C.clipboard_owner(dpy) {
					continue
				}
				lastOwner = owner
				resetFetch()
				serveText = nil
				if !deliver(linuxclip.Change{}) {
					return
				}
				if owner != 0 {
					startFetch(owner)
				}

			case C.SelectionNotify:
				if fetch != fetchWaitNotify || C.sn_requestor(&ev) != requestor ||
					C.sn_selection(&ev) != a.clipboard || C.sn_target(&ev) != target {
					continue
				}
				if C.sn_property(&ev) == 0 { // target refused
					if target == a.utf8 {
						target = C.XA_STRING
						deadline = time.Now().Add(fetchTimeout)
						C.convert_clipboard(dpy, requestor, target, a.fetchProp)
						continue
					}
					resetFetch() // no text target: ignore this owner
					continue
				}
				if C.sn_property(&ev) != a.fetchProp {
					resetFetch()
					continue
				}
				item := readProperty(dpy, requestor, a.fetchProp, max(c.max, 4))
				switch {
				case item.incremental(a.incr, c.max):
					fetch = fetchIncrRecv
					deadline = time.Now().Add(fetchTimeout)
				case item.text(target, c.max):
					handleFetchDone(item.bytes)
				default:
					resetFetch()
				}

			case C.PropertyNotify:
				w := C.pn_window(&ev)
				atom := C.pn_atom(&ev)
				state := C.pn_state(&ev)
				// Outbound INCR pacing: requestor deleted our chunk.
				if sending != nil && w == sending.requestor &&
					atom == sending.property && state == C.PropertyDelete {
					if !serveIncrChunk(dpy, sending) {
						finishSending()
					}
					continue
				}
				// Inbound INCR chunk (or end marker) from the provider.
				if fetch == fetchIncrRecv && w == requestor &&
					atom == a.fetchProp && state == C.PropertyNewValue {
					left := c.max - len(incrBuf)
					item := readProperty(dpy, requestor, a.fetchProp, left)
					switch {
					case item.kind == 0 && item.valid:
						// A queued NewValue for the deleted INCR announcement.
					case !item.text(target, left):
						resetFetch()
					case len(item.bytes) == 0:
						handleFetchDone(incrBuf)
					default:
						incrBuf = append(incrBuf, item.bytes...)
					}
					continue
				}

			case C.SelectionRequest:
				if C.sr_selection(&ev) != a.clipboard || C.clipboard_owner(dpy) != win {
					C.reply_selection(dpy, &ev, 0)
					continue
				}
				sending = serveSelectionRequest(dpy, a, &ev, serveText, ownedAt, sending)
			}

			select {
			case <-c.loopQuit:
				return
			default:
			}
		}

		// 5. Expire stalled fetches and sends.
		if fetch != fetchIdle && !deadline.IsZero() && time.Now().After(deadline) {
			resetFetch() // stalled owner; later changes still arrive
		}
		if sending != nil && time.Now().After(sending.deadline) {
			finishSending()
		}
	}
}

type selectionProperty struct {
	kind      C.Atom
	format    C.int
	valid     bool
	announced uint64
	bytes     []byte
}

func readProperty(dpy *C.Display, win C.Window, prop C.Atom, limit int) selectionProperty {
	var item selectionProperty
	var count C.ulong
	var data *C.uchar
	item.valid = C.take_prop(dpy, win, prop, &item.kind, &item.format, &count, &data, C.int(limit)) == 0
	if data != nil {
		defer C.XFree(unsafe.Pointer(data))
	}
	if !item.valid {
		return item
	}
	switch {
	case item.format == 8 && count > 0 && count <= C.ulong(limit):
		item.bytes = C.GoBytes(unsafe.Pointer(data), C.int(count))
	case item.format == 8 && count > C.ulong(limit):
		item.valid = false
	case item.format == 32 && count == 1:
		item.announced = uint64(*(*C.ulong)(unsafe.Pointer(data)))
	case item.format != 8 && item.kind != 0:
		item.valid = false
	}
	return item
}

func (p selectionProperty) text(target C.Atom, limit int) bool {
	return p.valid && p.kind == target && p.format == 8 && len(p.bytes) <= limit
}

func (p selectionProperty) incremental(incr C.Atom, limit int) bool {
	return p.valid && p.kind == incr && p.format == 32 && p.announced <= uint64(limit)
}

func latin1ToUTF8(text []byte) []byte {
	var out []byte
	for _, b := range text {
		out = utf8.AppendRune(out, rune(b))
	}
	return out
}

func utf8ToLatin1(text []byte) ([]byte, bool) {
	out := make([]byte, 0, len(text))
	for _, r := range string(text) {
		if r > 255 {
			return nil, false
		}
		out = append(out, byte(r))
	}
	return out, true
}

// serveSelectionRequest answers TARGETS/TIMESTAMP/text targets for our
// owned CLIPBOARD. It returns the (possibly new) outbound INCR state.
func serveSelectionRequest(dpy *C.Display, a atoms, ev *C.XEvent, text []byte, ownedAt C.Time,
	sending *incrSendState) *incrSendState {
	target := C.sr_target(ev)
	prop := C.sr_property(ev)
	if prop == 0 {
		prop = target
	}
	requestor := C.sr_requestor(ev)
	switch target {
	case a.targets:
		targets := [3]C.Atom{a.targets, a.timestamp, a.utf8}
		C.put_prop_atoms(dpy, requestor, prop, &targets[0], 3)
	case a.timestamp:
		C.put_prop32(dpy, requestor, prop, C.XA_INTEGER, C.ulong(ownedAt))
	case a.utf8, C.XA_STRING:
		if target == C.XA_STRING {
			var ok bool
			text, ok = utf8ToLatin1(text)
			if !ok {
				C.reply_selection(dpy, ev, 0)
				return sending
			}
		}
		if len(text) > incrChunkBytes {
			if sending != nil {
				C.reply_selection(dpy, ev, 0)
				return sending
			}
			C.XSelectInput(dpy, requestor, C.PropertyChangeMask)
			C.put_prop32(dpy, requestor, prop, a.incr, C.ulong(len(text)))
			C.reply_selection(dpy, ev, prop)
			return &incrSendState{
				requestor: requestor,
				property:  prop,
				target:    target,
				text:      text,
				deadline:  time.Now().Add(fetchTimeout),
			}
		}
		putText(dpy, requestor, prop, target, text)
	default:
		C.reply_selection(dpy, ev, 0)
		return sending
	}
	C.reply_selection(dpy, ev, prop)
	return sending
}

func putText(dpy *C.Display, win C.Window, property, target C.Atom, text []byte) {
	if len(text) == 0 {
		C.put_prop8(dpy, win, property, target, nil, 0)
		return
	}
	C.put_prop8(dpy, win, property, target, (*C.uchar)(unsafe.Pointer(&text[0])), C.int(len(text)))
}

// serveIncrChunk writes the next outbound chunk after the requestor
// deleted the previous one. Returns false when the transfer finished or
// the caller should drop state (finish writes the end marker here).
func serveIncrChunk(dpy *C.Display, st *incrSendState) bool {
	if time.Now().After(st.deadline) {
		return false
	}
	end := min(len(st.text), st.off+incrChunkBytes)
	putText(dpy, st.requestor, st.property, st.target, st.text[st.off:end])
	if end == st.off {
		return false
	}
	st.off = end
	st.deadline = time.Now().Add(fetchTimeout)
	return true
}
