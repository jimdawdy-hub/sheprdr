package sync

import (
	"encoding/binary"
	"errors"
	"io"
	"strings"
	"unicode/utf8"
)

const (
	updateVersion   = 1
	maxOriginBytes  = 256
	updateHeaderLen = 1 + 2 + 16 + 8 + 8
)

var errUpdateShape = errors.New("invalid clipboard update")

type SessionID [16]byte

type Update struct {
	Origin   string
	Session  SessionID
	Sequence uint64
	Lease    uint64
	Text     string
}

// WriteUpdate sends a version byte, origin byte length, session, sequence,
// focus lease, origin, and the existing bounded UTF-8 text frame.
func WriteUpdate(w io.Writer, update Update, maxBytes int) error {
	if err := validateUpdate(update, maxBytes); err != nil {
		return err
	}
	var header [updateHeaderLen]byte
	header[0] = updateVersion
	binary.BigEndian.PutUint16(header[1:3], uint16(len(update.Origin)))
	copy(header[3:19], update.Session[:])
	binary.BigEndian.PutUint64(header[19:27], update.Sequence)
	binary.BigEndian.PutUint64(header[27:35], update.Lease)
	if err := writeAll(w, header[:]); err != nil {
		return err
	}
	if err := writeAll(w, []byte(update.Origin)); err != nil {
		return err
	}
	return writeTextFrame(w, update.Text, maxBytes)
}

// ReadUpdate requires the caller to discard the stream after a framing error.
func ReadUpdate(r io.Reader, maxBytes int) (Update, error) {
	if maxBytes < 1 || maxBytes > maxTextFrameBytes {
		return Update{}, errTextFrameLimit
	}
	var header [updateHeaderLen]byte
	if _, err := io.ReadFull(r, header[:]); err != nil {
		return Update{}, err
	}
	originLen := int(binary.BigEndian.Uint16(header[1:3]))
	var update Update
	copy(update.Session[:], header[3:19])
	update.Sequence = binary.BigEndian.Uint64(header[19:27])
	update.Lease = binary.BigEndian.Uint64(header[27:35])
	if header[0] != updateVersion || originLen < 1 || originLen > maxOriginBytes ||
		update.Session == (SessionID{}) || update.Sequence == 0 {
		return Update{}, errUpdateShape
	}
	var origin [maxOriginBytes]byte
	if _, err := io.ReadFull(r, origin[:originLen]); err != nil {
		return Update{}, err
	}
	update.Origin = string(origin[:originLen])
	if !ValidOrigin(update.Origin) {
		return Update{}, errUpdateShape
	}
	text, err := readTextFrame(r, maxBytes)
	if err != nil {
		return Update{}, err
	}
	update.Text = text
	return update, nil
}

func validateUpdate(update Update, maxBytes int) error {
	if !ValidOrigin(update.Origin) || update.Session == (SessionID{}) || update.Sequence == 0 {
		return errUpdateShape
	}
	return validateTextFrame(update.Text, maxBytes)
}

func ValidOrigin(origin string) bool {
	return len(origin) <= maxOriginBytes && strings.TrimSpace(origin) != "" &&
		utf8.ValidString(origin) && !strings.ContainsRune(origin, 0)
}

func writeAll(w io.Writer, data []byte) error {
	n, err := w.Write(data)
	if err == nil && n != len(data) {
		return io.ErrShortWrite
	}
	return err
}
