package archive

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"os"
	"path/filepath"
	"testing"
)

// TestReadFolderRejectsEscape verifies extraction refuses paths and links that leave its staging root.
func TestReadFolderRejectsEscape(t *testing.T) {
	for _, h := range []tar.Header{
		{Name: "../outside", Mode: 0600, Typeflag: tar.TypeReg},
		{Name: "/outside", Mode: 0600, Typeflag: tar.TypeReg},
		{Name: "nested/link", Linkname: "../../outside", Mode: 0777, Typeflag: tar.TypeSymlink},
		{Name: "link", Linkname: "/outside", Mode: 0777, Typeflag: tar.TypeSymlink},
		{Name: "link", Linkname: "../outside", Mode: 0600, Typeflag: tar.TypeLink},
	} {
		var buf bytes.Buffer
		z := gzip.NewWriter(&buf)
		w := tar.NewWriter(z)
		if err := w.WriteHeader(&h); err != nil {
			t.Fatal(err)
		}
		if err := w.Close(); err != nil {
			t.Fatal(err)
		}
		if err := z.Close(); err != nil {
			t.Fatal(err)
		}
		parent := t.TempDir()
		dst := filepath.Join(parent, "stage")
		if err := os.Mkdir(dst, 0700); err != nil {
			t.Fatal(err)
		}
		if err := ReadFolder(t.Context(), dst, &buf, t.Context().Err); err == nil {
			t.Fatalf("accepted %q -> %q", h.Name, h.Linkname)
		}
		if _, err := os.Lstat(filepath.Join(parent, "outside")); !os.IsNotExist(err) {
			t.Fatal("changed path outside staging directory")
		}
	}
}
