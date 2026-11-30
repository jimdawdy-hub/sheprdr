//go:build linux

package x11

import (
	"context"
	"os"
	"testing"
	"time"
)

// TestOpenCloseSmoke is the Phase 6 red baseline: Open must connect,
// verify XFIXES, and come back; Close must tear down. Run against a
// disposable X server (see server_test.go); skipped when none is set.
func TestOpenCloseSmoke(t *testing.T) {
	display := os.Getenv("SHEPRDR_X11_TEST_DISPLAY")
	if display == "" {
		t.Skip("SHEPRDR_X11_TEST_DISPLAY not set")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	c, err := Open(ctx, display, 1<<20)
	if err != nil {
		t.Fatalf("Open(%s): %v", display, err)
	}
	if err := c.Close(); err != nil {
		t.Fatalf("Close: %v", err)
	}
	select {
	case _, open := <-c.Changes():
		if open {
			t.Fatal("unexpected value on Changes after Close")
		}
	default:
	}
}

func TestOpenBadLimits(t *testing.T) {
	for _, n := range []int{0, -1, (1 << 20) + 1} {
		if _, err := Open(context.Background(), ":999", n); err != ErrBadMaxBytes {
			t.Errorf("Open with maxBytes=%d: got %v, want ErrBadMaxBytes", n, err)
		}
	}
}
