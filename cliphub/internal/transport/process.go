package transport

import (
	"context"
	"os"
	"os/exec"
	"sync"
	"time"
)

// ProcessLink owns the SSH process and its private, deadline-aware pipes.
type ProcessLink struct {
	input  *os.File
	output *os.File
	child  *exec.Cmd
	closed sync.Once
}

func OpenSSH(ctx context.Context, spec RemoteSession) (*ProcessLink, error) {
	arguments, err := SSHArguments(spec)
	if err != nil {
		return nil, err
	}
	return startProcess(ctx, "/usr/bin/ssh", arguments)
}

func startProcess(ctx context.Context, path string, arguments []string) (*ProcessLink, error) {
	childInput, input, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	defer childInput.Close()
	output, childOutput, err := os.Pipe()
	if err != nil {
		input.Close()
		return nil, err
	}
	defer childOutput.Close()
	child := exec.CommandContext(ctx, path, arguments...)
	child.Stdin, child.Stdout = childInput, childOutput
	if err := child.Start(); err != nil {
		input.Close()
		output.Close()
		return nil, err
	}
	return &ProcessLink{input: input, output: output, child: child}, nil
}

func (l *ProcessLink) Read(buffer []byte) (int, error) {
	return l.output.Read(buffer)
}

func (l *ProcessLink) Write(buffer []byte) (int, error) {
	return l.input.Write(buffer)
}

func (l *ProcessLink) SetReadDeadline(deadline time.Time) error {
	return l.output.SetReadDeadline(deadline)
}

func (l *ProcessLink) SetWriteDeadline(deadline time.Time) error {
	return l.input.SetWriteDeadline(deadline)
}

func (l *ProcessLink) Close() error {
	l.closed.Do(func() {
		l.input.Close()
		l.output.Close()
		l.child.Process.Kill()
		l.child.Wait()
	})
	return nil
}
