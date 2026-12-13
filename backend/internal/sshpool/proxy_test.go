package sshpool

import (
	"testing"
)

func TestExpandProxyCommand(t *testing.T) {
	got, err := expandProxyCommand("/usr/bin/nc -X 5 -x 127.0.0.1:11080 %h %p # %r %n %%", "lab-5880", "10.110.2.49", "yky", 11117)
	if err != nil {
		t.Fatal(err)
	}
	want := "/usr/bin/nc -X 5 -x 127.0.0.1:11080 10.110.2.49 11117 # yky lab-5880 %"
	if got != want {
		t.Fatalf("got %q want %q", got, want)
	}

	gotIPv6, err := expandProxyCommand("nc %h %p", "", "[::1]", "root", 2222)
	if err != nil {
		t.Fatal(err)
	}
	if gotIPv6 != "nc ::1 2222" {
		t.Fatalf("unexpected ipv6 expansion: %q", gotIPv6)
	}

	if _, err := expandProxyCommand("nc %h %p", "a", "bad;rm -rf /", "root", 22); err == nil {
		t.Fatal("expected shell metacharacters in hostName to be rejected")
	}
	if _, err := expandProxyCommand("nc %r %p", "a", "10.0.0.1", "bad$(id)", 22); err == nil {
		t.Fatal("expected shell metacharacters in user to be rejected")
	}
}
