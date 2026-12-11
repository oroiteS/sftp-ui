package rpc

import (
	"bytes"
	"context"
	"encoding/json"
	"strings"
	"testing"
)

// TestFraming checks one response per line and recovery after malformed input.
func TestFraming(t *testing.T) {
	var out bytes.Buffer
	r := New(&out)
	input := strings.Join([]string{"{", "{\"jsonrpc\":\"2.0\",\"id\":\"1\",\"method\":\"wrong\"}", "{\"jsonrpc\":\"2.0\",\"id\":\"2\",\"method\":\"system.ping\",\"params\":[]}", "{\"jsonrpc\":\"2.0\",\"id\":\"3\",\"method\":\"system.ping\"}"}, "\n") + "\n"
	if e := r.Serve(context.Background(), strings.NewReader(input), func() {}); e != nil {
		t.Fatal(e)
	}
	lines := strings.Split(strings.TrimSuffix(out.String(), "\n"), "\n")
	if len(lines) != 4 {
		t.Fatal(out.String())
	}
	for i, line := range lines {
		var f struct {
			ID      *string
			JSONRPC string
			Error   *Error
			Result  struct{ ProtocolVersion string }
		}
		if e := json.Unmarshal([]byte(line), &f); e != nil || f.JSONRPC != "2.0" {
			t.Fatal(line)
		}
		if i < 3 && f.Error.Code != []int{-32600, -32601, -32602}[i] {
			t.Fatal(line)
		}
		if i == 3 && f.Result.ProtocolVersion != "1.0" {
			t.Fatal(line)
		}
	}
}
