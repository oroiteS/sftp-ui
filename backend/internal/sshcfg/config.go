package sshcfg

import (
	"bufio"
	"context"
	"errors"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"unicode"

	"sftp-ui/backend/internal/rpc"
)

type Host struct {
	Alias         string   `json:"alias"`
	HostName      string   `json:"hostName"`
	User          string   `json:"user,omitempty"`
	Port          int      `json:"port"`
	IdentityFiles []string `json:"identityFiles,omitempty"`
	ProxyJump     string   `json:"proxyJump,omitempty"`
	ProxyCommand  string   `json:"proxyCommand,omitempty"`
	SourceFile    string   `json:"sourceFile,omitempty"`
}
type Resolved struct {
	Host
	ForwardAgent   bool `json:"forwardAgent"`
	IdentitiesOnly bool `json:"identitiesOnly"`
}
type directive struct {
	key      string
	args     []string
	source   string
	included []directive
}

// Expand replaces a leading home-directory abbreviation.
func Expand(p string) string {
	home, _ := os.UserHomeDir()
	if p == "~" {
		return home
	}
	if strings.HasPrefix(p, "~/") {
		return filepath.Join(home, p[2:])
	}
	return p
}

// words tokenizes OpenSSH options with quotes, escapes, comments and optional equals signs.
func words(line string) []string {
	var out []string
	var token strings.Builder
	var quote rune
	escaped := false
	flush := func() {
		if token.Len() > 0 {
			out = append(out, token.String())
			token.Reset()
		}
	}
	for _, r := range line {
		switch {
		case escaped:
			token.WriteRune(r)
			escaped = false
		case r == '\\':
			escaped = true
		case quote != 0:
			if r == quote {
				quote = 0
			} else {
				token.WriteRune(r)
			}
		case r == '"' || r == '\'':
			quote = r
		case r == '#':
			flush()
			return out
		case unicode.IsSpace(r) || (r == '=' && (len(out) == 0 || len(out) == 1 && token.Len() == 0)):
			flush()
		default:
			token.WriteRune(r)
		}
	}
	flush()
	return out
}

// directiveTail extracts the raw argument value after the first keyword and optional '='.
func directiveTail(line string) string {
	s := strings.TrimSpace(line)
	if s == "" || strings.HasPrefix(s, "#") {
		return ""
	}
	i := 0
	for i < len(s) && !unicode.IsSpace(rune(s[i])) && s[i] != '=' {
		i++
	}
	rest := strings.TrimLeftFunc(s[i:], unicode.IsSpace)
	if strings.HasPrefix(rest, "=") {
		rest = strings.TrimLeftFunc(rest[1:], unicode.IsSpace)
	}
	rest = strings.TrimSpace(rest)
	if len(rest) >= 2 && (rest[0] == '"' || rest[0] == '\'') && rest[len(rest)-1] == rest[0] && !strings.ContainsRune(rest[1:len(rest)-1], rune(rest[0])) {
		return rest[1 : len(rest)-1]
	}
	return rest
}

// read expands Include globs relative to ~/.ssh and breaks recursive include cycles.
func read(file, base string, active map[string]bool) ([]directive, error) {
	if active[file] || len(active) >= 32 {
		return nil, nil
	}
	active[file] = true
	defer delete(active, file)
	f, err := os.Open(file)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var entries []directive
	s := bufio.NewScanner(f)
	for s.Scan() {
		tokens := words(s.Text())
		if len(tokens) < 2 {
			continue
		}
		d := directive{key: strings.ToLower(tokens[0]), args: tokens[1:], source: file}
		if d.key == "proxycommand" {
			if raw := directiveTail(s.Text()); raw != "" {
				d.args = []string{raw}
			}
		}
		if d.key == "include" {
			for _, pattern := range d.args {
				p := Expand(pattern)
				if !filepath.IsAbs(p) {
					p = filepath.Join(base, p)
				}
				matches, err := filepath.Glob(p)
				if err != nil {
					return nil, err
				}
				for _, match := range matches {
					more, err := read(match, base, active)
					if err != nil {
						return nil, err
					}
					d.included = append(d.included, more...)
				}
			}
		}
		entries = append(entries, d)
	}
	return entries, s.Err()
}

// config reads the current user's configuration in file order.
func config() ([]directive, error) {
	base := Expand("~/.ssh")
	return read(filepath.Join(base, "config"), base, map[string]bool{})
}

// matches applies OpenSSH positive and negative host patterns.
func matches(alias string, patterns []string) bool {
	matched := false
	for _, p := range patterns {
		ok, _ := filepath.Match(strings.ToLower(strings.TrimPrefix(p, "!")), strings.ToLower(alias))
		if ok {
			if strings.HasPrefix(p, "!") {
				return false
			}
			matched = true
		}
	}
	return matched
}

// evaluate uses first-value precedence, except for additive identity files.
func evaluate(alias string, entries []directive) Resolved {
	h := Resolved{Host: Host{Alias: alias, HostName: alias, Port: 22}}
	seen := map[string]bool{}
	active := true
	var walk func([]directive)
	walk = func(ds []directive) {
		for _, d := range ds {
			switch d.key {
			case "host":
				active = matches(alias, d.args)
				continue
			case "match":
				active = len(d.args) == 1 && d.args[0] == "all"
				continue
			case "include":
				if active {
					walk(d.included)
				}
				continue
			}
			if !active || seen[d.key] && d.key != "identityfile" {
				continue
			}
			seen[d.key] = true
			v := d.args[0]
			switch d.key {
			case "hostname":
				h.HostName = strings.ReplaceAll(v, "%h", alias)
			case "user":
				h.User = v
			case "port":
				if n, e := strconv.Atoi(v); e == nil {
					h.Port = n
				}
			case "identityfile":
				if v != "none" {
					h.IdentityFiles = append(h.IdentityFiles, Expand(v))
				}
			case "proxyjump":
				if !strings.EqualFold(v, "none") {
					h.ProxyJump = v
				}
			case "proxycommand":
				if !strings.EqualFold(v, "none") {
					h.ProxyCommand = v
				}
			case "forwardagent":
				h.ForwardAgent = v == "yes"
			case "identitiesonly":
				h.IdentitiesOnly = v == "yes"
			}
		}
	}
	walk(entries)
	for i, p := range h.IdentityFiles {
		h.IdentityFiles[i] = strings.NewReplacer("%h", h.HostName, "%r", h.User, "%p", strconv.Itoa(h.Port), "%d", Expand("~"), "%%", "%").Replace(p)
	}
	return h
}

// List enumerates literal aliases once, preserving configuration order and origin.
func List() ([]Host, error) {
	entries, err := config()
	if err != nil {
		return nil, err
	}
	out := []Host{}
	seen := map[string]bool{}
	var walk func([]directive)
	walk = func(ds []directive) {
		for _, d := range ds {
			if d.key == "include" {
				walk(d.included)
			}
			if d.key != "host" {
				continue
			}
			for _, a := range d.args {
				if strings.ContainsAny(a, "*?!") || seen[strings.ToLower(a)] {
					continue
				}
				seen[strings.ToLower(a)] = true
				h := evaluate(a, entries).Host
				h.SourceFile = d.source
				out = append(out, h)
			}
		}
	}
	walk(entries)
	return out, nil
}

// Resolve uses OpenSSH's effective options, with a local fallback when ssh cannot run.
func Resolve(ctx context.Context, alias string) (Resolved, error) {
	if alias == "" || strings.HasPrefix(alias, "-") || strings.ContainsAny(alias, " \t\r\n\x00") {
		return Resolved{}, rpc.Invalid("Invalid SSH alias")
	}
	args := []string{"-G"}
	if u, uerr := user.Current(); uerr == nil {
		home := Expand("~")
		if home != "" && home != u.HomeDir {
			cfgPath := filepath.Join(home, ".ssh", "config")
			if _, statErr := os.Stat(cfgPath); statErr == nil {
				args = append(args, "-F", cfgPath)
			} else {
				args = append(args, "-F", os.DevNull)
			}
		}
	}
	args = append(args, "--", alias)
	output, err := exec.CommandContext(ctx, "ssh", args...).Output()
	if ctx.Err() != nil {
		return Resolved{}, ctx.Err()
	}
	if err != nil {
		entries, e := config()
		if e != nil {
			return Resolved{}, e
		}
		return evaluate(alias, entries), nil
	}
	var entries []directive
	for line := range strings.SplitSeq(string(output), "\n") {
		k, v, ok := strings.Cut(line, " ")
		if ok {
			entries = append(entries, directive{key: k, args: []string{strings.TrimSpace(v)}})
		}
	}
	return evaluate(alias, entries), nil
}

// Register installs configuration discovery and resolution methods.
func Register(r *rpc.Router) {
	rpc.Bind(r, "ssh.listConfigHosts", func(ctx context.Context, p struct{}) (any, error) { h, e := List(); return rpc.M{"hosts": h}, e })
	rpc.Bind(r, "ssh.resolveAlias", func(ctx context.Context, p struct{ Alias string }) (any, error) { return Resolve(ctx, p.Alias) })
}
