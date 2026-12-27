package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"runtime"
	"slices"
	"syscall"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/host"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip/session"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/pasteboard"
	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/transport"
)

type peer struct {
	ID      string       `json:"id"`
	Target  string       `json:"target"`
	Kind    session.Kind `json:"kind"`
	Session string       `json:"session,omitempty"`
}

func main() {
	runtime.LockOSThread()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := run(ctx, os.Args[1:], os.Stdin, os.Stdout); err != nil && !errors.Is(err, context.Canceled) {
		fmt.Fprintln(os.Stderr, "cliphub-mac:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string, input io.Reader, output io.Writer) error {
	flags := flag.NewFlagSet("cliphub-mac", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	mode := flags.String("mode", "focused", "")
	maxBytes := flags.Int("max-bytes", 1<<20, "")
	local := flags.String("local", "", "")
	var peers []peer
	flags.Func("peer", "", func(raw string) error {
		var next peer
		if len(raw) > 2048 || json.Unmarshal([]byte(raw), &next) != nil {
			return errors.New("invalid peer")
		}
		peers = append(peers, next)
		return nil
	})
	if flags.Parse(args) != nil || flags.NArg() != 0 || !clipboard.ValidOrigin(*local) ||
		!slices.Contains([]clipboard.Mode{clipboard.Focused, clipboard.Shared, clipboard.MacToGuest}, clipboard.Mode(*mode)) ||
		len(peers) == 0 || len(peers) > 32 {
		return errors.New("invalid clipboard helper configuration")
	}
	specs := make(map[string]transport.RemoteSession, len(peers))
	var ids []string
	for _, p := range peers {
		if !clipboard.ValidOrigin(p.ID) || p.ID == *local || specs[p.ID].Origin != "" {
			return errors.New("invalid clipboard peer ID")
		}
		spec := transport.RemoteSession{Target: p.Target, Kind: p.Kind, ID: p.Session, Origin: p.ID, MaxBytes: *maxBytes}
		if _, err := transport.SSHArguments(spec); err != nil {
			return err
		}
		specs[p.ID], ids = spec, append(ids, p.ID)
	}

	board, err := pasteboard.Open()
	if err != nil {
		return err
	}
	defer board.Close()
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	commands := make(chan host.Command)
	go readCommands(ctx, cancel, input, ids, commands)
	encoder := json.NewEncoder(output)
	return host.Run(ctx, clipboard.Mode(*mode), *maxBytes, *local, ids, board,
		func(ctx context.Context, id string) (host.Link, error) { return transport.OpenSSH(ctx, specs[id]) },
		commands, func(status host.Status) {
			if encoder.Encode(status) != nil {
				cancel()
			}
		})
}

func readCommands(ctx context.Context, cancel context.CancelFunc, input io.Reader, ids []string, output chan<- host.Command) {
	defer close(output)
	scanner := bufio.NewScanner(input)
	scanner.Buffer(make([]byte, 1024), 4096)
	for scanner.Scan() {
		var next host.Command
		if json.Unmarshal(scanner.Bytes(), &next) != nil ||
			(!slices.Contains(ids, next.Target) && next != (host.Command{Kind: "focus"})) ||
			(next.Kind != "focus" && (next.Kind != "send_at" || next.Revision == nil)) {
			cancel()
			return
		}
		select {
		case output <- next:
		case <-ctx.Done():
			return
		}
	}
}
