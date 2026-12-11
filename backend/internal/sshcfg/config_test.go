package sshcfg

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

// TestIncludesAndFallback checks recursive globs, precedence, wildcard exclusions and identity expansion.
func TestIncludesAndFallback(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("PATH", home)
	base := filepath.Join(home, ".ssh")
	if e := os.MkdirAll(filepath.Join(base, "conf"), 0700); e != nil {
		t.Fatal(e)
	}
	for file, data := range map[string]string{"config": "Include conf/*.conf\nHost * !excluded\n Port 2223\n", "conf/one.conf": "Include nested\nHost alpha beta *.invalid !bad\n HostName %h.internal\n User deploy\n IdentityFile \"~/.ssh/key space\"\n ForwardAgent yes\n IdentitiesOnly yes\n", "nested": "Host excluded\n Port=2000\nInclude config\n"} {
		if e := os.WriteFile(filepath.Join(base, file), []byte(data), 0600); e != nil {
			t.Fatal(e)
		}
	}
	hosts, e := List()
	if e != nil || len(hosts) != 3 || hosts[1].Alias != "alpha" || hosts[0].Port != 2000 {
		t.Fatal(hosts, e)
	}
	h, e := Resolve(context.Background(), "alpha")
	if e != nil || h.HostName != "alpha.internal" || h.Port != 2223 || h.User != "deploy" || !h.ForwardAgent || !h.IdentitiesOnly || h.IdentityFiles[0] != filepath.Join(base, "key space") {
		t.Fatal(h, e)
	}
}
