package sync

import (
	"bytes"
	"errors"
	"io"
	"strings"
	"testing"
)

func TestTextFrameRoundTrip(t *testing.T) {
	const text = "é\n猫"
	// Four big-endian length bytes, then the six UTF-8 bytes.
	wire := []byte{0, 0, 0, 6, 0xc3, 0xa9, 0x0a, 0xe7, 0x8c, 0xab}
	var output bytes.Buffer
	if err := writeTextFrame(&output, text, 6); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(output.Bytes(), wire) {
		t.Fatalf("wrote %x, want %x", output.Bytes(), wire)
	}
	got, err := readTextFrame(bytes.NewReader(wire), 6)
	if err != nil || got != text {
		t.Fatalf("read %q, %v, want %q", got, err, text)
	}
}

func TestTextFrameRejectsInvalidUTF8(t *testing.T) {
	var output bytes.Buffer
	if err := writeTextFrame(&output, "\xff", 4); err == nil || output.Len() != 0 {
		t.Fatalf("invalid UTF-8 was not rejected before writing, wrote %d bytes, error %v", output.Len(), err)
	}
	if text, err := readTextFrame(bytes.NewReader([]byte{0, 0, 0, 1, 0xff}), 4); err == nil || text != "" {
		t.Fatalf("invalid UTF-8 was not rejected, read %d bytes, error %v", len(text), err)
	}
}

func TestTextFrameRejectsLimitOutsideConfigRange(t *testing.T) {
	for _, limit := range []int{0, (1 << 20) + 1} {
		var output bytes.Buffer
		if err := writeTextFrame(&output, "", limit); err == nil || output.Len() != 0 {
			t.Errorf("writer accepted invalid limit %d", limit)
		}
		input := bytes.NewReader([]byte{0, 0, 0, 0})
		if _, err := readTextFrame(input, limit); err == nil || input.Len() != 4 {
			t.Errorf("reader did not reject invalid limit %d before reading", limit)
		}
	}
}

func TestTextFrameBounds(t *testing.T) {
	const limit = 1 << 20
	text := strings.Repeat("é", limit/2)
	var output bytes.Buffer
	if err := writeTextFrame(&output, text, limit); err != nil {
		t.Fatal(err)
	}
	if got, err := readTextFrame(&output, limit); err != nil || got != text {
		t.Fatalf("at limit: read %d bytes, error %v", len(got), err)
	}
	if err := writeTextFrame(&output, text+"x", limit); err == nil || output.Len() != 0 {
		t.Fatalf("oversized payload was not rejected before writing, wrote %d bytes, error %v", output.Len(), err)
	}
	input := bytes.NewReader([]byte{0, 0x10, 0, 1, 'x'})
	if _, err := readTextFrame(input, limit); err == nil || input.Len() != 1 {
		t.Fatalf("oversized payload was not rejected before reading the body, consumed %d body bytes, error %v", 1-input.Len(), err)
	}
}

func TestTextFrameStreamsAndTruncation(t *testing.T) {
	// A complete text frame, an empty frame, then a truncated frame.
	input := bytes.NewReader([]byte{0, 0, 0, 1, 'x', 0, 0, 0, 0, 0, 0, 0, 2, 'y'})
	if got, err := readTextFrame(input, 4); err != nil || got != "x" {
		t.Fatalf("first frame: read %q, error %v", got, err)
	}
	if got, err := readTextFrame(input, 4); err != nil || got != "" {
		t.Fatalf("empty frame: read %q, error %v", got, err)
	}
	if got, err := readTextFrame(input, 4); !errors.Is(err, io.ErrUnexpectedEOF) || got != "" {
		t.Fatalf("truncated frame: read %q, error %v", got, err)
	}
}
