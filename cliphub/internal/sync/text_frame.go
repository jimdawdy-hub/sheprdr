package sync

import (
	"encoding/binary"
	"errors"
	"io"
	"unicode/utf8"
)

const maxTextFrameBytes = 1 << 20

var (
	errTextFrameLimit = errors.New("clipboard byte limit must be between 1 and 1048576")
	errTextFrameSize  = errors.New("clipboard text exceeds the configured byte limit")
	errTextFrameUTF8  = errors.New("clipboard text is not valid UTF-8")
)

// Frames contain a four-byte big-endian length followed by UTF-8 bytes.
// The caller must discard the stream after any framing error.
func writeTextFrame(w io.Writer, text string, maxBytes int) error {
	if err := validateTextFrame(text, maxBytes); err != nil {
		return err
	}
	var header [4]byte
	binary.BigEndian.PutUint32(header[:], uint32(len(text)))
	if err := writeAll(w, header[:]); err != nil {
		return err
	}
	n, err := io.WriteString(w, text)
	if err == nil && n != len(text) {
		return io.ErrShortWrite
	}
	return err
}

func validateTextFrame(text string, maxBytes int) error {
	if maxBytes < 1 || maxBytes > maxTextFrameBytes {
		return errTextFrameLimit
	}
	if len(text) > maxBytes {
		return errTextFrameSize
	}
	if !utf8.ValidString(text) {
		return errTextFrameUTF8
	}
	return nil
}

func readTextFrame(r io.Reader, maxBytes int) (string, error) {
	if maxBytes < 1 || maxBytes > maxTextFrameBytes {
		return "", errTextFrameLimit
	}
	var header [4]byte
	if _, err := io.ReadFull(r, header[:]); err != nil {
		return "", err
	}
	size := binary.BigEndian.Uint32(header[:])
	if size > uint32(maxBytes) {
		return "", errTextFrameSize
	}
	text := make([]byte, size)
	if _, err := io.ReadFull(r, text); err != nil {
		return "", err
	}
	if !utf8.Valid(text) {
		return "", errTextFrameUTF8
	}
	return string(text), nil
}
