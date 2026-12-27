/*
xclippeer is a deliberately independent X11 clipboard actor used by the
Go x11 package tests. It is written in plain C against Xlib only (no
shared code with the package) so the tests exercise the package against
a genuinely external client, not a mirror of itself.

Modes:
  xclippeer -d DISPLAY own [-bytes N] [-non-text] [-queue-request]
      Own CLIPBOARD with an N-byte payload (0 = empty selection;
      -non-text advertises only a non-text target). Prints "OWNED" once
      acquisition is verified. -queue-request waits for the first conversion
      request before verifying ownership. Reads stdin: "X\n" (or EOF) exits.
  xclippeer -d DISPLAY read
      Read CLIPBOARD (TARGETS negotiation, UTF8_STRING then STRING,
      full INCR receive). Prints "GOT <n>" when n bytes arrived,
      "EMPTY" for a zero-byte selection, "NOTEXT" when the owner
      offers no text target, "NOOWNER" when nobody owns it.

Serve side supports TARGETS, UTF8_STRING, STRING, TIMESTAMP, and full
INCR send. Both sides speak standard ICCCM.
*/
#include <X11/Xlib.h>
#include <X11/Xatom.h>

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

static Display *dpy;
static Window win;
static Atom aCLIPBOARD, aUTF8, aINCR, aTARGETS, aTIMESTAMP, aNOTEXT;
static unsigned char *payload;
static long payload_len;
static int serve_non_text;
static int owned;

static long now_ms(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return tv.tv_sec * 1000L + tv.tv_usec / 1000L;
}

/* ---- owner side ---- */

static void fallback_property(XSelectionRequestEvent *rq) {
    Atom *props = NULL;
    int nprops = 0;
    props = XListProperties(dpy, rq->requestor, &nprops);
    for (int i = 0; i < nprops; i++)
        if (props[i] != XA_PRIMARY && props[i] != aCLIPBOARD) {
            rq->property = props[i];
            break;
        }
    if (nprops) XFree(props);
}

static void reply_notify(XSelectionRequestEvent *rq, Atom type) {
    XEvent n;
    memset(&n, 0, sizeof n);
    n.xselection.type = SelectionNotify;
    n.xselection.display = dpy;
    n.xselection.requestor = rq->requestor;
    n.xselection.selection = rq->selection;
    n.xselection.target = rq->target;
    n.xselection.property = (type == None) ? None : rq->property;
    n.xselection.time = rq->time;
    XSendEvent(dpy, rq->requestor, False, 0, &n);
    XFlush(dpy);
}

/* Full INCR send per ICCCM 2.2.3: announce size, then pump chunks in
 * lockstep with the requestor deleting our property. -1 on timeout. */
static int serve_incr(XSelectionRequestEvent *rq) {
    long remaining = payload_len;
    unsigned char *p = payload;
    long deadline = now_ms() + 60000;
    XSelectInput(dpy, rq->requestor, PropertyChangeMask);
    XChangeProperty(dpy, rq->requestor, rq->property, aINCR, 32, PropModeReplace,
                    (unsigned char *)&payload_len, 1);
    reply_notify(rq, aINCR);
    for (;;) {
        XEvent e;
        for (;;) { /* wait for requestor to delete the property */
            if (now_ms() > deadline) return -1;
            if (XCheckTypedWindowEvent(dpy, rq->requestor, PropertyNotify, &e)) {
                if (e.xproperty.atom == rq->property &&
                    e.xproperty.state == PropertyDelete) break;
                continue;
            }
            struct pollfd pfd = {.fd = ConnectionNumber(dpy), .events = POLLIN};
            poll(&pfd, 1, 20);
        }
        if (remaining == 0) {
            XChangeProperty(dpy, rq->requestor, rq->property, rq->target, 8,
                            PropModeReplace, NULL, 0);
            XFlush(dpy);
            return 0;
        }
        int chunk = remaining > 16384 ? 16384 : (int)remaining;
        XChangeProperty(dpy, rq->requestor, rq->property, rq->target, 8,
                        PropModeReplace, p, chunk);
        XFlush(dpy);
        p += chunk;
        remaining -= chunk;
    }
}

static void serve_request(XSelectionRequestEvent *rq) {
    if (rq->property == None) fallback_property(rq);
    /* log every requested target for test assertions */
    printf("REQ %s\n", XGetAtomName(dpy, rq->target));
    fflush(stdout);
    if (rq->target == aTARGETS) {
        Atom targets[5];
        int n = 0;
        targets[n++] = aTARGETS;
        targets[n++] = aTIMESTAMP;
        if (!serve_non_text) { targets[n++] = aUTF8; targets[n++] = aINCR; }
        targets[n++] = aNOTEXT;
        XChangeProperty(dpy, rq->requestor, rq->property, XA_ATOM, 32,
                        PropModeReplace, (unsigned char *)targets, n);
        reply_notify(rq, XA_ATOM);
        return;
    }
    if (rq->target == aTIMESTAMP) {
        long t = (long)time(NULL);
        XChangeProperty(dpy, rq->requestor, rq->property, aTIMESTAMP, 32,
                        PropModeReplace, (unsigned char *)&t, 1);
        reply_notify(rq, aTIMESTAMP);
        return;
    }
    if (!serve_non_text && (rq->target == aUTF8 || rq->target == XA_STRING)) {
        if (payload_len > 262143) {
            if (serve_incr(rq) < 0) fprintf(stderr, "peer: INCR send timeout\n");
            return;
        }
        XChangeProperty(dpy, rq->requestor, rq->property, rq->target, 8,
                        PropModeReplace, payload, (int)payload_len);
        reply_notify(rq, rq->target);
        return;
    }
    reply_notify(rq, None);
}

static int run_own(int queue_request) {
    XEvent e = {0};
    XSetSelectionOwner(dpy, aCLIPBOARD, win, CurrentTime);
    XFlush(dpy);
    if (queue_request) {
        /* Exercise the order where a watcher responds before we verify ownership. */
        struct pollfd pfd = {.fd = ConnectionNumber(dpy), .events = POLLIN};
        if (!XPending(dpy)) poll(&pfd, 1, 3000);
        if (XPending(dpy)) XPeekEvent(dpy, &e);
        if (e.type != SelectionRequest) {
            fprintf(stderr, "peer: expected a queued selection request\n");
            return 1;
        }
    }
    /* This round trip follows XSetSelectionOwner on the same connection.
     * Leave early SelectionRequest events queued for the serving loop. */
    if (XGetSelectionOwner(dpy, aCLIPBOARD) != win) {
        puts("TAKEFAILED");
        return 1;
    }
    owned = 1;
    printf("OWNED\n");
    fflush(stdout);
    long deadline = now_ms() + 120000;
    while (now_ms() < deadline) {
        struct pollfd pfd[2] = {
            {.fd = ConnectionNumber(dpy), .events = POLLIN},
            {.fd = 0, .events = POLLIN},
        };
        if (XPending(dpy)) {
            XNextEvent(dpy, &e);
            if (e.type == SelectionClear && e.xselectionclear.window == win)
                owned = 0;
            else if (e.type == SelectionRequest && e.xselectionrequest.owner == win) {
                if (owned && e.xselectionrequest.selection == aCLIPBOARD)
                    serve_request(&e.xselectionrequest);
                else
                    reply_notify(&e.xselectionrequest, None);
            }
            continue;
        }
        poll(pfd, 2, 100);
        if (pfd[1].revents) {
            char c;
            ssize_t r = read(0, &c, 1);
            if (r <= 0 || c == 'X') break;
        }
    }
    if (XGetSelectionOwner(dpy, aCLIPBOARD) == win)
        XSetSelectionOwner(dpy, aCLIPBOARD, None, CurrentTime);
    XFlush(dpy);
    return 0;
}

/* ---- reader side ---- */

static int wait_selection_notify(long ms) {
    long deadline = now_ms() + ms;
    for (;;) {
        while (XPending(dpy)) {
            XEvent e;
            XNextEvent(dpy, &e);
            if (e.type == SelectionNotify && e.xselection.selection == aCLIPBOARD)
                return 1;
        }
        if (now_ms() >= deadline) return 0;
        struct pollfd pfd = {.fd = ConnectionNumber(dpy), .events = POLLIN};
        poll(&pfd, 1, 20);
    }
}

/* Read (and delete) a window property into a malloc'd buffer. */
static int read_prop(Atom *actual_type, int *format, unsigned char **out, unsigned long *nitems) {
    unsigned long after = 0;
    int rc = XGetWindowProperty(dpy, win, aCLIPBOARD, 0, 1 << 18, True, AnyPropertyType,
                                actual_type, format, nitems, &after, out);
    return rc == Success && after == 0 ? 0 : -1;
}

static int run_read(void) {
    Window owner = XGetSelectionOwner(dpy, aCLIPBOARD);
    unsigned char *data = NULL;
    Atom at; int fmt; unsigned long nitems, bytes_after;
    if (owner == None) { puts("NOOWNER"); return 2; }

    XConvertSelection(dpy, aCLIPBOARD, aTARGETS, aCLIPBOARD, win, CurrentTime);
    XFlush(dpy);
    if (!wait_selection_notify(3000)) { puts("TIMEOUT"); return 3; }
    if (read_prop(&at, &fmt, &data, &nitems) < 0 || at != XA_ATOM || fmt != 32)
        { puts("READFAIL"); return 3; }
    Atom best = None;
    for (unsigned long i = 0; i < nitems; i++) {
        Atom t = ((Atom *)(void *)data)[i];
        if (t == aUTF8) best = aUTF8;
        else if (t == XA_STRING && best == None) best = XA_STRING;
    }
    XFree(data); data = NULL;
    if (best == None) { puts("NOTEXT"); return 4; }

    XConvertSelection(dpy, aCLIPBOARD, best, aCLIPBOARD, win, CurrentTime);
    XFlush(dpy);
    if (!wait_selection_notify(3000)) { puts("TIMEOUT"); return 3; }
    /* peek the property type without deleting */
    if (XGetWindowProperty(dpy, win, aCLIPBOARD, 0, 0, False, AnyPropertyType,
                           &at, &fmt, &nitems, &bytes_after, &data) != Success)
        { puts("READFAIL"); return 3; }
    XFree(data);
    if (at == None) { puts("EMPTY"); return 0; }
    if (at == aINCR) {
        unsigned char *chunk = NULL;
        unsigned long clen = 0, got = 0;
        if (read_prop(&at, &fmt, &chunk, &clen) < 0 || fmt != 32 || clen != 1)
            { puts("READFAIL"); return 3; }
        XFree(chunk);
        XFlush(dpy);
        long deadline = now_ms() + 30000;
        for (;;) {
            for (;;) { /* wait for provider to re-add the property */
                XEvent e;
                if (XCheckTypedWindowEvent(dpy, win, PropertyNotify, &e)) {
                    if (e.xproperty.atom == aCLIPBOARD &&
                        e.xproperty.state == PropertyNewValue) break;
                    continue;
                }
                if (now_ms() > deadline) { puts("INTIMEOUT"); return 5; }
                struct pollfd pfd = {.fd = ConnectionNumber(dpy), .events = POLLIN};
                poll(&pfd, 1, 20);
            }
            if (read_prop(&at, &fmt, &chunk, &clen) < 0 || at != best || fmt != 8)
                { puts("READFAIL"); return 3; }
            XFree(chunk);
            if (clen == 0) break;
            got += clen;
            XFlush(dpy);
        }
        printf("GOT %lu\n", got);
        return 0;
    }
    if (read_prop(&at, &fmt, &data, &nitems) < 0 || at != best || fmt != 8)
        { puts("READFAIL"); return 3; }
    printf("GOT %lu\n", nitems);
    XFree(data);
    return 0;
}

int main(int argc, char **argv) {
    const char *display = NULL, *mode = NULL;
    int bytes = 4, non_text = 0, queue_request = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-d") && i + 1 < argc) display = argv[++i];
        else if (!strcmp(argv[i], "-bytes") && i + 1 < argc) bytes = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-non-text")) non_text = 1;
        else if (!strcmp(argv[i], "-queue-request")) queue_request = 1;
        else mode = argv[i];
    }
    if (!display || !mode) {
        fprintf(stderr, "usage: xclippeer -d DISPLAY own [-bytes N] [-non-text] [-queue-request]"
                        " | -d DISPLAY read\n");
        return 64;
    }
    dpy = XOpenDisplay(display);
    if (!dpy) { fprintf(stderr, "peer: cannot open %s\n", display); return 1; }
    int screen = DefaultScreen(dpy);
    aCLIPBOARD = XInternAtom(dpy, "CLIPBOARD", False);
    aUTF8 = XInternAtom(dpy, "UTF8_STRING", False);
    aINCR = XInternAtom(dpy, "INCR", False);
    aTARGETS = XInternAtom(dpy, "TARGETS", False);
    aTIMESTAMP = XInternAtom(dpy, "TIMESTAMP", False);
    aNOTEXT = XInternAtom(dpy, "NOTEXT_MARKER", False);
    win = XCreateSimpleWindow(dpy, RootWindow(dpy, screen), 0, 0, 1, 1, 0, 0, 0);
    XSelectInput(dpy, win, PropertyChangeMask); /* selection events need no mask */

    payload_len = bytes > 0 ? bytes : 0;
    payload = malloc(payload_len > 0 ? payload_len : 1);
    for (long i = 0; i < payload_len; i++) payload[i] = (unsigned char)('a' + i % 26);
    serve_non_text = non_text;

    int fl = fcntl(0, F_GETFL, 0);
    fcntl(0, F_SETFL, fl | O_NONBLOCK);

    if (!strcmp(mode, "own")) return run_own(queue_request);
    if (!strcmp(mode, "read")) return run_read();
    fprintf(stderr, "peer: unknown mode %s\n", mode);
    return 64;
}
