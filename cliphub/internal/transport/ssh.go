package transport

import (
	"encoding/hex"
	"errors"
	"regexp"
	"strconv"
	"strings"

	"github.com/jimdawdy-hub/sheprdr/cliphub/internal/linuxclip/session"
	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

var sshDestination = regexp.MustCompile(`^(?:[A-Za-z0-9_][A-Za-z0-9_.-]*@)?[A-Za-z0-9_][A-Za-z0-9_.-]*$`)

type RemoteSession struct {
	Target   string
	Kind     session.Kind
	ID       string
	Origin   string
	MaxBytes int
}

func SSHArguments(spec RemoteSession) ([]string, error) {
	if len(spec.Target) > 512 || !sshDestination.MatchString(spec.Target) {
		return nil, errors.New("invalid clipboard SSH destination")
	}
	if !spec.Kind.Valid() || (spec.ID != "" && !session.ValidID(spec.ID)) {
		return nil, errors.New("invalid graphical clipboard session")
	}
	if spec.MaxBytes < 1 || spec.MaxBytes > 1<<20 || !clipboard.ValidOrigin(spec.Origin) {
		return nil, errors.New("invalid clipboard relay options")
	}
	id := spec.ID
	if id == "" {
		id = "-"
	}
	// OpenSSH runs the remote command through the login shell. The relay
	// path and command are fixed, and all appended arguments are safe tokens.
	remoteCommand := strings.Join([]string{
		`exec "$HOME/.local/bin/cliphub-linux" relay`,
		string(spec.Kind), id, hex.EncodeToString([]byte(spec.Origin)), strconv.Itoa(spec.MaxBytes),
	}, " ")
	return []string{
		"-T",
		"-o", "BatchMode=yes",
		"-o", "StrictHostKeyChecking=yes",
		"-o", "ControlMaster=no",
		"-o", "ControlPath=none",
		"-o", "ClearAllForwardings=yes",
		"-o", "ForwardAgent=no",
		"-o", "ForwardX11=no",
		"-o", "PermitLocalCommand=no",
		"-o", "ConnectTimeout=5",
		"-o", "ServerAliveInterval=5",
		"-o", "ServerAliveCountMax=2",
		"--", spec.Target, remoteCommand,
	}, nil
}
