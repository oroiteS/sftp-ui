package transfer

import "testing"

// TestResumeOffsets covers stat/cursor disagreement, mtime tolerance and an unpublished final packet.
func TestResumeOffsets(t *testing.T) {
	const mb = 1 << 20
	original := checkpoint{Direction: "upload", SourceSize: 8 * mb, SourceMtimeUnix: 100, SafeOffset: 6 * mb, CleanPause: true}
	for _, tc := range []struct {
		name              string
		part, mtime, want int64
	}{
		{"clean", 6 * mb, 102, 6 * mb},
		{"short", 5 * mb, 100, 3 * mb},
		{"sparse", 7 * mb, 100, 4 * mb},
		{"tiny", mb, 100, 0},
		{"oversized", 9 * mb, 100, 0},
		{"older", 6 * mb, 97, 0},
		{"newer", 6 * mb, 103, 0},
	} {
		current := original
		current.SourceMtimeUnix = tc.mtime
		if got := original.offset(current, tc.part, 2); got != tc.want {
			t.Errorf("%s: got %d, want %d", tc.name, got, tc.want)
		}
	}
	original.SafeOffset = original.SourceSize
	if got := original.offset(original, 8*mb, 2); got != 8*mb {
		t.Fatal(got)
	}
	original.CleanPause = false
	if got := original.offset(original, 8*mb, 2); got != 6*mb {
		t.Fatal(got)
	}
	original.Direction = "download"
	if got := original.offset(original, 8*mb, 2); got != 8*mb {
		t.Fatal(got)
	}
}
