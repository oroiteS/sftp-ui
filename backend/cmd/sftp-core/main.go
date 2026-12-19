package main

import (
	"context"
	"io"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"

	"sftp-ui/backend/internal/archive"
	"sftp-ui/backend/internal/diag"
	"sftp-ui/backend/internal/diff"
	"sftp-ui/backend/internal/rpc"
	"sftp-ui/backend/internal/sftpfs"
	"sftp-ui/backend/internal/sshcfg"
	"sftp-ui/backend/internal/sshpool"
	"sftp-ui/backend/internal/transfer"
)

// serve wires the protocol services and joins queued transfers during graceful shutdown.
func serve(parent context.Context, input io.Reader, output io.Writer) error {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	router := rpc.New(output)
	logger := &diag.Logger{}
	logger.Register(router)
	p := sshpool.New(router.Emit, logger)
	m := transfer.New(ctx, p, router.Emit, logger)
	sshcfg.Register(router)
	p.Register(router)
	sftpfs.Register(router, p)
	m.Register(router)
	archive.Register(router, p)
	diff.Register(router, p)
	rd, wr := io.Pipe()
	defer rd.Close()
	go func() { _, e := io.Copy(wr, input); wr.CloseWithError(e) }()
	stop := context.AfterFunc(ctx, func() { rd.Close() })
	defer stop()
	e := router.Serve(ctx, rd, func() {
		cancel()
		timeout := time.AfterFunc(2*time.Second, p.Close)
		m.Wait()
		if timeout.Stop() {
			p.Close()
		}
	})
	if parent.Err() != nil {
		return nil
	}
	return e
}

// main runs the embedded engine until the parent closes stdin or signals termination.
func main() {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	if e := serve(ctx, os.Stdin, os.Stdout); e != nil {
		log.Print(e)
		os.Exit(1)
	}
}
