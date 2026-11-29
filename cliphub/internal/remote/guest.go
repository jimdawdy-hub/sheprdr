package remote

import (
	"context"
	"crypto/rand"
	"errors"
	"net"
	"time"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip"
	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

const operationTimeout = 2 * time.Second

var ErrClipboardUnavailable = errors.New("graphical clipboard observer stopped")

type Clipboard interface {
	// Changes reports external clipboard revisions, including repeated text
	// and changes with no plain text. A local Write never appears here.
	Changes() <-chan linuxclip.Change
	Write(context.Context, string) error
}

type packetResult struct {
	packet clipboard.Packet
	err    error
}

// Serve handles one relay connection to a running graphical clipboard owner.
// Changes queued before connection are discarded. Closing the link preserves
// the backend and the current clipboard in the graphical session.
func Serve(ctx context.Context, conn net.Conn, backend Clipboard, origin string, maxBytes int) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer conn.Close()
	stopClose := context.AfterFunc(ctx, func() { conn.Close() })
	defer stopClose()

	var session clipboard.SessionID
	rand.Read(session[:])
	guest, err := clipboard.NewGuestClipboard(origin, session, maxBytes)
	if err != nil {
		return err
	}
	changes := backend.Changes()
	if err := drainChanges(ctx, changes, func(linuxclip.Change) error { return nil }); err != nil {
		return err
	}
	if err := sendPacket(conn, clipboard.Packet{Kind: clipboard.Hello, Session: session}, maxBytes); err != nil {
		return err
	}

	incoming := make(chan packetResult)
	readerDone := make(chan struct{})
	go func() {
		defer close(readerDone)
		for {
			packet, err := clipboard.ReadPacket(conn, maxBytes)
			select {
			case incoming <- packetResult{packet, err}:
			case <-ctx.Done():
				return
			}
			if err != nil {
				return
			}
		}
	}()
	defer func() {
		cancel()
		conn.Close()
		<-readerDone
	}()

	var activeLease, selectionLease uint64
	publish := func(change linuxclip.Change) error {
		if !change.PlainText {
			selectionLease = activeLease
			return sendPacket(conn, guest.Observe("", false), maxBytes)
		}
		// A slow selection conversion can complete after focus or reconnect.
		// Its text belongs to the lease at which ownership was observed.
		authorized := activeLease != 0 && selectionLease == activeLease
		selectionLease = 0
		return sendPacket(conn, guest.Observe(change.Text, authorized), maxBytes)
	}
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case change, ok := <-changes:
			if !ok {
				return ErrClipboardUnavailable
			}
			if err := publish(change); err != nil {
				return err
			}
		case message := <-incoming:
			if message.err != nil {
				return message.err
			}
			packet := message.packet
			switch packet.Kind {
			case clipboard.SetLease:
				if err := guest.SetLease(packet); err != nil {
					return err
				}
				activeLease, selectionLease = packet.Lease, 0
				// Changes already waiting at this transition belong to the
				// old focus. Report only their revision.
				if err := drainChanges(ctx, changes, func(linuxclip.Change) error {
					return sendPacket(conn, guest.Observe("", false), maxBytes)
				}); err != nil {
					return err
				}
				packet.Kind = clipboard.LeaseReady
				if err := sendPacket(conn, packet, maxBytes); err != nil {
					return err
				}
			case clipboard.Deliver:
				if err := drainChanges(ctx, changes, publish); err != nil {
					return err
				}
				if guest.AcceptWrite(packet) {
					writeCtx, cancelWrite := context.WithTimeout(ctx, operationTimeout)
					err := backend.Write(writeCtx, packet.Update.Text)
					cancelWrite()
					if err != nil && !errors.Is(err, linuxclip.ErrLocalChange) {
						return errors.New("graphical clipboard write failed")
					}
				}
			default:
				return errors.New("unexpected clipboard message from Mac")
			}
		}
	}
}

func drainChanges(ctx context.Context, changes <-chan linuxclip.Change, consume func(linuxclip.Change) error) error {
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case change, ok := <-changes:
			if !ok {
				return ErrClipboardUnavailable
			}
			if err := consume(change); err != nil {
				return err
			}
		default:
			return nil
		}
	}
}

func sendPacket(conn net.Conn, packet clipboard.Packet, maxBytes int) error {
	if err := conn.SetWriteDeadline(time.Now().Add(operationTimeout)); err != nil {
		return err
	}
	return clipboard.WritePacket(conn, packet, maxBytes)
}
