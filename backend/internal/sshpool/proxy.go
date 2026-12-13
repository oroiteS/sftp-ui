package sshpool

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"sftp-ui/backend/internal/rpc"
)

const proxyStderrLimit = 4096

type proxyAddr struct {
	addr string
}

func (a proxyAddr) Network() string { return "proxycommand" }
func (a proxyAddr) String() string  { return a.addr }

// boundedBuffer records process stderr up to a fixed capacity without blocking writers.
type boundedBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *boundedBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if rem := proxyStderrLimit - b.buf.Len(); rem > 0 {
		if len(p) > rem {
			b.buf.Write(p[:rem])
		} else {
			b.buf.Write(p)
		}
	}
	return len(p), nil
}

func (b *boundedBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return strings.TrimSpace(b.buf.String())
}

// proxyConn adapts a ProxyCommand subprocess's stdin/stdout pipes to net.Conn.
type proxyConn struct {
	reader     *os.File
	writer     *os.File
	cmd        *exec.Cmd
	done       chan struct{}
	stderr     *boundedBuffer
	localAddr  net.Addr
	remoteAddr net.Addr
	closeOnce  sync.Once
}

func (c *proxyConn) Read(p []byte) (int, error)  { return c.reader.Read(p) }
func (c *proxyConn) Write(p []byte) (int, error) { return c.writer.Write(p) }
func (c *proxyConn) LocalAddr() net.Addr         { return c.localAddr }
func (c *proxyConn) RemoteAddr() net.Addr        { return c.remoteAddr }

func (c *proxyConn) SetDeadline(t time.Time) error {
	return errors.Join(c.SetReadDeadline(t), c.SetWriteDeadline(t))
}

func (c *proxyConn) SetReadDeadline(t time.Time) error {
	if err := c.reader.SetReadDeadline(t); err != nil && !errors.Is(err, os.ErrNoDeadline) {
		return err
	}
	return nil
}

func (c *proxyConn) SetWriteDeadline(t time.Time) error {
	if err := c.writer.SetWriteDeadline(t); err != nil && !errors.Is(err, os.ErrNoDeadline) {
		return err
	}
	return nil
}

// Close closes the pipes and terminates the entire ProxyCommand process group.
func (c *proxyConn) Close() error {
	var closeErr error
	c.closeOnce.Do(func() {
		closeErr = errors.Join(c.writer.Close(), c.reader.Close())
		select {
		case <-c.done:
			return
		default:
		}
		if c.cmd.Process != nil && c.cmd.Process.Pid > 0 {
			_ = syscall.Kill(-c.cmd.Process.Pid, syscall.SIGTERM)
			timer := time.NewTimer(200 * time.Millisecond)
			defer timer.Stop()
			select {
			case <-c.done:
				return
			case <-timer.C:
				_ = syscall.Kill(-c.cmd.Process.Pid, syscall.SIGKILL)
			}
			killTimer := time.NewTimer(500 * time.Millisecond)
			defer killTimer.Stop()
			select {
			case <-c.done:
			case <-killTimer.C:
			}
		}
	})
	return closeErr
}

// stderrDetail waits briefly for process stderr to flush and returns any diagnostic output.
func (c *proxyConn) stderrDetail() string {
	timer := time.NewTimer(100 * time.Millisecond)
	defer timer.Stop()
	select {
	case <-c.done:
	case <-timer.C:
	}
	return c.stderr.String()
}

// validateProxyToken rejects shell metacharacters before interpolating SSH tokens into ProxyCommand.
func validateProxyToken(name, value string) error {
	if strings.ContainsAny(value, "\x00\r\n\t ;&|$`'\"\\<>()") {
		return rpc.Invalid("Unsafe character in " + name + " for ProxyCommand")
	}
	return nil
}

// expandProxyCommand performs single-pass OpenSSH token substitution (%%, %h, %n, %p, %r).
func expandProxyCommand(tmpl, alias, host, user string, port int) (string, error) {
	cleanHost := strings.Trim(host, "[]")
	origHost := alias
	if origHost == "" {
		origHost = cleanHost
	}
	var out strings.Builder
	out.Grow(len(tmpl) + 32)
	for i := 0; i < len(tmpl); i++ {
		if tmpl[i] != '%' || i+1 >= len(tmpl) {
			out.WriteByte(tmpl[i])
			continue
		}
		i++
		switch tmpl[i] {
		case '%':
			out.WriteByte('%')
		case 'h':
			if err := validateProxyToken("hostName", cleanHost); err != nil {
				return "", err
			}
			out.WriteString(cleanHost)
		case 'n':
			if err := validateProxyToken("alias", origHost); err != nil {
				return "", err
			}
			out.WriteString(origHost)
		case 'p':
			out.WriteString(strconv.Itoa(port))
		case 'r':
			if err := validateProxyToken("user", user); err != nil {
				return "", err
			}
			out.WriteString(user)
		default:
			out.WriteByte('%')
			out.WriteByte(tmpl[i])
		}
	}
	return out.String(), nil
}

// dialProxyCommand spawns the ProxyCommand via /bin/sh -c and bridges its stdio as a net.Conn.
func dialProxyCommand(ctx context.Context, command, targetAddr string) (*proxyConn, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	inR, inW, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	outR, outW, err := os.Pipe()
	if err != nil {
		inR.Close()
		inW.Close()
		return nil, err
	}
	stderr := &boundedBuffer{}
	cmd := exec.Command("/bin/sh", "-c", command)
	cmd.Stdin = inR
	cmd.Stdout = outW
	cmd.Stderr = stderr
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		inR.Close()
		inW.Close()
		outR.Close()
		outW.Close()
		return nil, fmt.Errorf("start ProxyCommand: %w", err)
	}
	// Close child-side pipe ends in parent so EOF propagates cleanly on exit.
	inR.Close()
	outW.Close()
	pc := &proxyConn{
		reader:     outR,
		writer:     inW,
		cmd:        cmd,
		done:       make(chan struct{}),
		stderr:     stderr,
		localAddr:  proxyAddr{addr: "local"},
		remoteAddr: proxyAddr{addr: targetAddr},
	}
	go func() {
		_ = cmd.Wait()
		close(pc.done)
	}()
	return pc, nil
}
