package main

import (
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"syscall"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip/session"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip/wayland"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip/x11"
	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/remote"
	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

const maxTextBytes = 1 << 20

var errUsage = errors.New("usage: cliphub-linux owner <x11|wayland> or relay <x11|wayland> <session|-> <hex-origin> <max-bytes>")

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	if err := run(ctx, os.Args[1:]); err != nil && !errors.Is(err, context.Canceled) {
		fmt.Fprintln(os.Stderr, "cliphub-linux:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string) error {
	if len(args) == 0 {
		return errUsage
	}
	runtimeDir := os.Getenv("XDG_RUNTIME_DIR")
	if runtimeDir == "" {
		runtimeDir = filepath.Join("/run/user", strconv.Itoa(os.Getuid()))
	}
	switch args[0] {
	case "owner":
		if len(args) != 2 || !session.Kind(args[1]).Valid() {
			return errUsage
		}
		return own(ctx, runtimeDir, session.Kind(args[1]))
	case "relay":
		kind, id, request, err := relayOptions(args[1:])
		if err != nil {
			return err
		}
		conn, err := session.Dial(ctx, runtimeDir, kind, id)
		if err != nil {
			return err
		}
		return remote.Relay(ctx, conn, request, os.Stdin, os.Stdout)
	default:
		return errUsage
	}
}

func own(ctx context.Context, runtimeDir string, kind session.Kind) error {
	id := os.Getenv("XDG_SESSION_ID")
	if !session.ValidID(id) {
		return errors.New("start the clipboard owner inside a graphical login with XDG_SESSION_ID")
	}
	var board interface {
		remote.Clipboard
		Close() error
	}
	var err error
	switch kind {
	case session.X11:
		display := os.Getenv("DISPLAY")
		if display == "" || os.Getenv("XDG_SESSION_TYPE") == "wayland" {
			return errors.New("start the X11 clipboard owner inside the intended X11 login")
		}
		board, err = x11.Open(ctx, display, maxTextBytes)
	case session.Wayland:
		display := os.Getenv("WAYLAND_DISPLAY")
		if display == "" || os.Getenv("XDG_SESSION_TYPE") == "x11" {
			return errors.New("start the Wayland clipboard owner inside the intended Wayland login")
		}
		board, err = wayland.Open(ctx, display, maxTextBytes)
	}
	if err != nil {
		return err
	}
	defer board.Close()
	registration, err := session.Register(runtimeDir, kind, id)
	if err != nil {
		return err
	}
	return remote.Own(ctx, registration, board, maxTextBytes)
}

func relayOptions(args []string) (session.Kind, string, remote.RelayRequest, error) {
	if len(args) != 4 || len(args[2]) > 512 {
		return "", "", remote.RelayRequest{}, errUsage
	}
	kind, id := session.Kind(args[0]), args[1]
	if id == "-" {
		id = ""
	}
	origin, hexErr := hex.DecodeString(args[2])
	limit, sizeErr := strconv.Atoi(args[3])
	if !kind.Valid() || (args[1] != "-" && !session.ValidID(id)) ||
		hexErr != nil || !clipboard.ValidOrigin(string(origin)) ||
		sizeErr != nil || limit < 1 || limit > maxTextBytes {
		return "", "", remote.RelayRequest{}, errUsage
	}
	return kind, id, remote.RelayRequest{Origin: string(origin), MaxBytes: limit}, nil
}
