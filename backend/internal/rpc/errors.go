package rpc

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"net"
	"strings"
)

type M = map[string]any
type Error struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
	Data    M      `json:"data"`
}

var codes = map[string]int{"INVALID_REQUEST": -32600, "METHOD_NOT_FOUND": -32601, "INVALID_PARAMS": -32602, "AUTH_FAILED": -32001, "HOST_KEY_MISMATCH": -32002, "HOST_KEY_REJECTED": -32003, "CONNECTION_NOT_FOUND": -32004, "CONNECTION_LOST": -32005, "PERMISSION_DENIED": -32006, "NOT_FOUND": -32007, "ALREADY_EXISTS": -32008, "REMOTE_COMMAND_MISSING": -32010, "REMOTE_EXEC_UNSUPPORTED": -32011, "ARCHIVE_UNSUPPORTED_FORMAT": -32012, "CANCELLED": -32020, "INTERNAL": -32099}

// Error returns the human-readable RPC error message.
func (e *Error) Error() string { return e.Message }

// Fault builds a protocol error with its machine-readable key and associated metadata.
func Fault(key, message string, data M) *Error {
	if data == nil {
		data = M{}
	}
	data["errorKey"] = "ERR_" + key
	return &Error{codes[key], message, data}
}

// Invalid describes invalid or missing method parameters.
func Invalid(detail string) *Error { return Fault("INVALID_PARAMS", detail, M{"detail": detail}) }

// Classify preserves typed errors and maps transport and filesystem failures to protocol errors.
func Classify(err error, path, id string) *Error {
	var typed *Error
	if errors.As(err, &typed) {
		return typed
	}
	var network net.Error
	switch {
	case errors.Is(err, context.Canceled):
		return Fault("CANCELLED", "Request cancelled", M{"requestId": id})
	case errors.Is(err, fs.ErrNotExist):
		return Fault("NOT_FOUND", err.Error(), M{"path": path})
	case errors.Is(err, fs.ErrExist):
		return Fault("ALREADY_EXISTS", err.Error(), M{"path": path})
	case errors.Is(err, fs.ErrPermission):
		return Fault("PERMISSION_DENIED", err.Error(), M{"path": path, "detail": err.Error()})
	case errors.Is(err, io.EOF), errors.Is(err, io.ErrUnexpectedEOF), errors.Is(err, net.ErrClosed), errors.As(err, &network), strings.Contains(err.Error(), "connection lost"):
		return Fault("CONNECTION_LOST", err.Error(), M{"detail": err.Error()})
	default:
		return Fault("INTERNAL", err.Error(), M{"detail": err.Error()})
	}
}

// At annotates filesystem errors with the path used for an operation.
func At(path string, err error) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, context.Canceled) {
		return context.Canceled
	}
	return Classify(err, path, "")
}
