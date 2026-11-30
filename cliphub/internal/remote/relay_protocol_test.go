package remote

import (
	"bytes"
	"testing"
)

func TestRelayRequestHasBoundedIndependentFraming(t *testing.T) {
	const origin = "vm100"
	wire := []byte{'S', 'H', 'C', 1, 0, 5, 0, 0, 16, 0, 'v', 'm', '1', '0', '0'}
	decoded, err := ReadRelayRequest(bytes.NewReader(wire))
	if err != nil || decoded != (RelayRequest{Origin: origin, MaxBytes: 4096}) {
		t.Fatalf("did not decode bounded relay request: %+v %v", decoded, err)
	}
	var output bytes.Buffer
	if err := WriteRelayRequest(&output, decoded); err != nil || !bytes.Equal(output.Bytes(), wire) {
		t.Fatal("relay request encoding does not match the fixture")
	}
	wire[4] = 2
	input := bytes.NewReader(wire)
	if _, err := ReadRelayRequest(input); err == nil || input.Len() != len(origin) {
		t.Fatal("invalid origin length was not rejected before the body")
	}
	output.Reset()
	if err := WriteRelayRequest(&output, RelayRequest{Origin: origin, MaxBytes: 1<<20 + 1}); err == nil || output.Len() != 0 {
		t.Fatal("relay accepted an invalid clipboard limit")
	}
}
