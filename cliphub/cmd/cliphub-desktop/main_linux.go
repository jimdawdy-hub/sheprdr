// Command cliphub-desktop runs one existing clipboard link for a Qt tile.
// Only private stdin/stdout pipes carry selection contents. Qt owns the
// display, privacy checks and per-selection revision on its GUI thread.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"os"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/host"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip/session"
	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/transport"
)

func main() {
	if run(context.Background(), os.Args[1:], os.Stdin, os.Stdout, nil) != nil {
		os.Exit(1)
	}
}

type message struct {
	host.Command
	ID      int64
	Text    string
	Applied bool
}

type board struct {
	ctx     context.Context
	output  *json.Encoder
	replies chan message
	nextID  int64
}

var unavailable = errors.New("desktop clipboard unavailable")

func (b *board) request(payload map[string]any, kind string) (message, error) {
	b.nextID++
	payload["id"] = b.nextID
	if b.output.Encode(payload) != nil {
		return message{}, unavailable
	}
	timeout := time.NewTimer(3 * time.Second)
	defer timeout.Stop()
	for {
		select {
		case m := <-b.replies:
			// Qt may still be reading a selection after an earlier timeout.
			if m.ID != b.nextID {
				continue
			}
			if m.Kind == kind && m.Revision != nil && *m.Revision >= 0 {
				return m, nil
			}
			return message{}, unavailable
		case <-b.ctx.Done():
			return message{}, unavailable
		case <-timeout.C:
			return message{}, unavailable
		}
	}
}

func (b *board) Read(limit int, explicit bool) (host.Sample, error) {
	m, err := b.request(map[string]any{"state": "read", "explicit": explicit}, "sample")
	if err != nil || len(m.Text) > limit || strings.ContainsRune(m.Text, 0) {
		return host.Sample{}, unavailable
	}
	return host.Sample{Text: m.Text, PlainText: m.Text != "", Revision: *m.Revision}, nil
}

func (b *board) Write(revision int64, text string) (int64, bool, error) {
	if text == "" || strings.ContainsRune(text, 0) {
		return 0, false, unavailable
	}
	m, err := b.request(map[string]any{"state": "write", "revision": revision, "text": text}, "written")
	if err != nil {
		return 0, false, err
	}
	return *m.Revision, m.Applied, nil
}

// Commands can arrive while the engine is blocked in a clipboard call.
// Keep replies independent and fail closed on a stalled or malformed stream.
func (b *board) read(input io.Reader, id string, limit int, commands chan<- host.Command, cancel context.CancelFunc) {
	defer cancel()
	lines := bufio.NewScanner(input)
	lines.Buffer(make([]byte, 4096), 6*limit+4096)
	for lines.Scan() {
		var m message
		if !utf8.Valid(lines.Bytes()) || json.Unmarshal(lines.Bytes(), &m) != nil {
			return
		}
		switch m.Kind {
		case "sample", "written":
			select {
			case b.replies <- m:
			case <-b.ctx.Done():
				return
			}
		case "focus", "send_at":
			if m.Target != id && !(m.Kind == "focus" && m.Target == "") {
				return
			}
			if m.Kind == "send_at" && m.Revision == nil {
				return
			}
			select {
			case commands <- m.Command:
			default:
				return
			}
		default:
			return
		}
	}
}

func run(ctx context.Context, args []string, input io.Reader, output io.Writer, connect host.Connector) error {
	flags := flag.NewFlagSet("cliphub-desktop", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	mode := flags.String("mode", "focused", "")
	kind := flags.String("kind", "wayland", "")
	var spec transport.RemoteSession
	flags.StringVar(&spec.Target, "target", "", "")
	flags.StringVar(&spec.Origin, "id", "", "")
	flags.StringVar(&spec.ID, "session", "", "")
	flags.IntVar(&spec.MaxBytes, "max-bytes", 1<<20, "")
	if flags.Parse(args) != nil || flags.NArg() != 0 {
		return unavailable
	}
	spec.Kind = session.Kind(*kind)
	if _, err := transport.SSHArguments(spec); err != nil {
		return err
	}
	if connect == nil {
		connect = func(ctx context.Context, _ string) (host.Link, error) { return transport.OpenSSH(ctx, spec) }
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	b := board{ctx: ctx, output: json.NewEncoder(output), replies: make(chan message, 1)}
	commands := make(chan host.Command, 32)
	go b.read(input, spec.Origin, spec.MaxBytes, commands, cancel)
	local := "local"
	if local == spec.Origin {
		local = "desktop"
	}
	return host.Run(ctx, clipboard.Mode(*mode), spec.MaxBytes, local, []string{spec.Origin}, &b, connect, commands,
		func(status host.Status) {
			if b.output.Encode(status) != nil {
				cancel()
			}
		})
}
