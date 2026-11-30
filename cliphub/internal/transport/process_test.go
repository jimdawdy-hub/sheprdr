package transport

import (
	"context"
	"errors"
	"io"
	"os"
	"testing"
	"time"
)

func TestProcessLinkCarriesBytesAndHonorsDeadlines(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	link, err := startProcess(ctx, os.Args[0], []string{"-test.run=^TestProcessFixture$", "--", "echo"})
	if err != nil {
		t.Fatal(err)
	}
	defer link.Close()
	if err := link.SetReadDeadline(time.Now().Add(50 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}
	var got [5]byte
	if _, err := link.Read(got[:]); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("silent child read: %v", err)
	}
	if err := link.SetReadDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	if err := link.SetWriteDeadline(time.Now().Add(time.Second)); err != nil {
		t.Fatal(err)
	}
	if _, err := link.Write([]byte("hello")); err != nil {
		t.Fatal(err)
	}
	if _, err := io.ReadFull(link, got[:]); err != nil || string(got[:]) != "hello" {
		t.Fatalf("child echo: %q %v", got, err)
	}
}

func TestProcessFixture(t *testing.T) {
	if os.Args[len(os.Args)-1] != "echo" {
		return
	}
	_, err := io.Copy(os.Stdout, os.Stdin)
	if err != nil {
		os.Exit(1)
	}
	os.Exit(0)
}
