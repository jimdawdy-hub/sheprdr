package remote

import (
	"encoding/binary"
	"errors"
	"io"

	clipboard "github.com/jimdawdy-hub/sheprdr/cliphub/internal/sync"
)

const relayHeader = "SHC\x01"

var errRelayRequest = errors.New("invalid graphical clipboard relay request")

type RelayRequest struct {
	Origin   string
	MaxBytes int
}

func WriteRelayRequest(w io.Writer, request RelayRequest) error {
	if !clipboard.ValidOrigin(request.Origin) || request.MaxBytes < 1 || request.MaxBytes > 1<<20 {
		return errRelayRequest
	}
	var frame [10 + 256]byte
	copy(frame[:4], relayHeader)
	binary.BigEndian.PutUint16(frame[4:6], uint16(len(request.Origin)))
	binary.BigEndian.PutUint32(frame[6:10], uint32(request.MaxBytes))
	length := 10 + copy(frame[10:], request.Origin)
	n, err := w.Write(frame[:length])
	if err == nil && n != length {
		return io.ErrShortWrite
	}
	return err
}

func ReadRelayRequest(r io.Reader) (RelayRequest, error) {
	var header [10]byte
	if _, err := io.ReadFull(r, header[:]); err != nil {
		return RelayRequest{}, err
	}
	length := binary.BigEndian.Uint16(header[4:6])
	limit := binary.BigEndian.Uint32(header[6:10])
	if string(header[:4]) != relayHeader || length < 1 || length > 256 || limit < 1 || limit > 1<<20 {
		return RelayRequest{}, errRelayRequest
	}
	var origin [256]byte
	if _, err := io.ReadFull(r, origin[:length]); err != nil {
		return RelayRequest{}, err
	}
	request := RelayRequest{Origin: string(origin[:length]), MaxBytes: int(limit)}
	if !clipboard.ValidOrigin(request.Origin) {
		return RelayRequest{}, errRelayRequest
	}
	return request, nil
}
