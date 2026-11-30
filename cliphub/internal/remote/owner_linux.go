package remote

import (
	"context"
	"errors"
	"io"
	"net"
	"time"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip/session"
)

type accepted struct {
	conn *net.UnixConn
	err  error
}

// Own serves the clipboard backend from its graphical login. The SSH relay
// only connects to the Unix socket and never selects a display from SSH.
func Own(ctx context.Context, registration *session.Registration, backend Clipboard, maxBytes int) error {
	ctx, cancel := context.WithCancel(ctx)
	incoming := make(chan accepted)
	done := make(chan struct{})
	go func() {
		defer close(done)
		for {
			conn, err := registration.Accept()
			select {
			case incoming <- accepted{conn: conn, err: err}:
			case <-ctx.Done():
				if conn != nil {
					conn.Close()
				}
				return
			}
			if err != nil {
				return
			}
		}
	}()
	defer func() {
		cancel()
		registration.Close()
		<-done
	}()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case _, open := <-backend.Changes():
			if !open {
				return ErrClipboardUnavailable
			}
		case next := <-incoming:
			if next.err != nil {
				return errors.New("graphical clipboard registration ended")
			}
			if err := serveRegistered(ctx, next.conn, backend, maxBytes); errors.Is(err, ErrClipboardUnavailable) {
				return err
			}
		}
	}
}

func serveRegistered(ctx context.Context, conn *net.UnixConn, backend Clipboard, maxBytes int) error {
	defer conn.Close()
	cancelRead := context.AfterFunc(ctx, func() { conn.Close() })
	defer cancelRead()
	if err := conn.SetReadDeadline(time.Now().Add(operationTimeout)); err != nil {
		return err
	}
	request, err := ReadRelayRequest(conn)
	if err != nil || request.MaxBytes > maxBytes {
		return errRelayRequest
	}
	if err := conn.SetReadDeadline(time.Time{}); err != nil {
		return err
	}
	return Serve(ctx, conn, backend, request.Origin, request.MaxBytes)
}

// Relay runs in a dedicated SSH helper process, which owns the lifetime of
// input. When the graphical owner closes the socket, the process can exit
// even if SSH still has its input pipe open.
func Relay(ctx context.Context, conn *net.UnixConn, request RelayRequest, input io.Reader, output io.Writer) error {
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	if err := conn.SetWriteDeadline(time.Now().Add(operationTimeout)); err != nil {
		return err
	}
	if err := WriteRelayRequest(conn, request); err != nil {
		return err
	}
	if err := conn.SetWriteDeadline(time.Time{}); err != nil {
		return err
	}
	upload := make(chan error, 1)
	go func() {
		_, err := io.Copy(conn, input)
		conn.CloseWrite()
		upload <- err
	}()
	_, down := io.Copy(output, conn)
	if ctx.Err() != nil {
		return ctx.Err()
	}
	select {
	case up := <-upload:
		if !errors.Is(up, net.ErrClosed) {
			return errors.Join(up, down)
		}
	default:
	}
	return down
}
