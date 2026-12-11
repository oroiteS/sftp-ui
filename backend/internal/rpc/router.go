package rpc

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"log"
	"os"
	"strconv"
	"sync"
	"sync/atomic"
)

type Handler func(context.Context, json.RawMessage) (any, error)
type Emitter func(string, any)
type Router struct {
	handlers map[string]Handler
	encoder  *json.Encoder
	output   sync.Mutex
	mu       sync.Mutex
	requests map[string]context.CancelFunc
	wg       sync.WaitGroup
}

var sequence atomic.Uint64

// CoreVersion is overridden at release build time via -ldflags "-X sftp-ui/backend/internal/rpc.CoreVersion=...".
var CoreVersion = "0.1.0"

// ID creates a process-unique identifier for protocol resources.
func ID(prefix string) string { return prefix + "-" + strconv.FormatUint(sequence.Add(1), 10) }

// New creates a router with the two system methods installed.
func New(w io.Writer) *Router {
	r := &Router{handlers: map[string]Handler{}, encoder: json.NewEncoder(w), requests: map[string]context.CancelFunc{}}
	Bind(r, "system.ping", func(ctx context.Context, p struct{}) (any, error) {
		return M{"version": CoreVersion, "protocolVersion": "1.0", "pid": os.Getpid()}, nil
	})
	Bind(r, "system.cancel", func(ctx context.Context, p struct{ RequestID string }) (any, error) {
		if p.RequestID == "" {
			return nil, Invalid("requestId is required")
		}
		r.mu.Lock()
		cancel := r.requests[p.RequestID]
		if cancel != nil {
			cancel()
		}
		r.mu.Unlock()
		return M{"cancelled": cancel != nil}, nil
	})
	return r
}

// Bind decodes an object parameter into its method-specific structure.
func Bind[P any](r *Router, name string, handler func(context.Context, P) (any, error)) {
	r.handlers[name] = func(ctx context.Context, raw json.RawMessage) (any, error) {
		var p P
		if len(raw) > 0 {
			if raw[0] != '{' {
				return nil, Invalid("params must be an object")
			}
			if err := json.Unmarshal(raw, &p); err != nil {
				return nil, Invalid(err.Error())
			}
		}
		return handler(ctx, p)
	}
}

// write serializes complete NDJSON frames across all response and event producers.
func (r *Router) write(frame M) {
	frame["jsonrpc"] = "2.0"
	r.output.Lock()
	defer r.output.Unlock()
	if err := r.encoder.Encode(frame); err != nil {
		log.Print(err)
	}
}

// Emit writes one notification without a request identifier.
func (r *Router) Emit(method string, params any) { r.write(M{"method": method, "params": params}) }

type afterKey struct{}

// AfterReply schedules an operation that may emit notifications referencing the response.
func AfterReply(ctx context.Context, fn func()) {
	if slot, ok := ctx.Value(afterKey{}).(*func()); ok {
		*slot = fn
	} else {
		fn()
	}
}

// dispatch registers cancellation before the next input frame can be read.
func (r *Router) dispatch(parent context.Context, line []byte) {
	var frame struct {
		JSONRPC string
		ID      *string
		Method  string
		Params  json.RawMessage
	}
	if err := json.Unmarshal(line, &frame); err != nil || frame.JSONRPC != "2.0" || frame.ID == nil || *frame.ID == "" || frame.Method == "" {
		r.write(M{"id": frame.ID, "error": Fault("INVALID_REQUEST", "Invalid JSON-RPC frame", M{"detail": "Expected jsonrpc 2.0, a string id and a method"})})
		return
	}
	id := *frame.ID
	handler := r.handlers[frame.Method]
	if handler == nil {
		r.write(M{"id": id, "error": Fault("METHOD_NOT_FOUND", "Unknown method", M{"method": frame.Method})})
		return
	}
	ctx, cancel := context.WithCancel(parent)
	r.mu.Lock()
	if r.requests[id] != nil {
		r.mu.Unlock()
		cancel()
		r.write(M{"id": id, "error": Fault("INVALID_REQUEST", "Duplicate id", M{"detail": id})})
		return
	}
	r.requests[id] = cancel
	r.mu.Unlock()
	run := func() {
		defer cancel()
		var after func()
		value, err := handler(context.WithValue(ctx, afterKey{}, &after), frame.Params)
		r.mu.Lock()
		delete(r.requests, id)
		r.mu.Unlock()
		if ctx.Err() != nil {
			err = ctx.Err()
		}
		if err != nil {
			r.write(M{"id": id, "error": Classify(err, "", id)})
			return
		}
		r.write(M{"id": id, "result": value})
		if after != nil {
			after()
		}
	}
	if frame.Method == "system.ping" || frame.Method == "system.cancel" {
		run()
		return
	}
	r.wg.Go(run)
}

// Serve reads individual lines until EOF and releases outstanding work before returning.
// shutdown must cancel background operations and close network clients to unblock I/O.
func (r *Router) Serve(ctx context.Context, input io.Reader, shutdown func()) error {
	ctx, cancel := context.WithCancel(ctx)
	scanner := bufio.NewScanner(input)
	scanner.Buffer(make([]byte, 65536), 16<<20)
	for scanner.Scan() {
		if ctx.Err() != nil {
			break
		}
		r.dispatch(ctx, scanner.Bytes())
	}
	cancel()
	shutdown()
	r.wg.Wait()
	return scanner.Err()
}
