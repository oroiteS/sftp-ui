package main

import (
	"archive/tar"
	"archive/zip"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"testing"
	"time"
)

// TestArchiveRoundTrip verifies both formats, both scopes, and literal shell-special path names.
func TestArchiveRoundTrip(t *testing.T) {
	f := server(t)
	p := client(t)
	id := p.connect(f)
	for _, scope := range []string{"local", "remote"} {
		for _, format := range []string{"zip", "tar.gz"} {
			t.Run(scope+"_"+format, func(t *testing.T) {
				dir := t.TempDir()
				name := "a b'$input"
				writeFile(t, filepath.Join(dir, name, "file"), "archived")
				out := "output.'special." + format
				r := p.call("archive.compress", object{"scope": scope, "connectionId": id, "workingDir": dir, "targets": []string{name}, "outputName": out, "format": format})
				dest := filepath.Join(dir, "out $'")
				x := p.call("archive.extract", object{"scope": scope, "connectionId": id, "archivePath": r["outputPath"], "destDir": dest})
				if x["destDir"] != dest {
					t.Fatal(x)
				}
				content(t, filepath.Join(dest, name, "file"), "archived")
			})
		}
	}
}

// TestArchiveExtensions checks plain tar, tgz, and containment of local extraction.
func TestArchiveExtensions(t *testing.T) {
	p := client(t)
	dir := t.TempDir()
	writeFile(t, filepath.Join(dir, "a"), "x")
	p.call("archive.compress", object{"scope": "local", "workingDir": dir, "targets": []string{"a"}, "format": "tar.gz", "outputName": "b.tgz"})
	file := filepath.Join(dir, "a.tar")
	f, e := os.Create(file)
	must(t, e)
	w := tar.NewWriter(f)
	must(t, w.WriteHeader(&tar.Header{Name: "a", Size: 1, Mode: 0644}))
	_, e = w.Write([]byte("x"))
	must(t, e)
	must(t, w.Close())
	must(t, f.Close())
	for _, name := range []string{"a.tar", "b.tgz"} {
		dest := filepath.Join(dir, name+".out")
		p.call("archive.extract", object{"scope": "local", "archivePath": filepath.Join(dir, name), "destDir": dest})
		content(t, filepath.Join(dest, "a"), "x")
	}
	dest := filepath.Join(dir, "safe")
	f, e = os.Create(filepath.Join(dir, "unsafe.zip"))
	must(t, e)
	z := zip.NewWriter(f)
	entry, e := z.Create("../escape")
	must(t, e)
	_, e = entry.Write([]byte("outside"))
	must(t, e)
	must(t, z.Close())
	must(t, f.Close())
	r := p.response(p.send("archive.extract", object{"scope": "local", "archivePath": filepath.Join(dir, "unsafe.zip"), "destDir": dest}))
	if r.Error == nil {
		t.Fatal("accepted traversal")
	}
	if _, e := os.Stat(filepath.Join(dir, "escape")); !os.IsNotExist(e) {
		t.Fatal("wrote outside extraction root")
	}
}

// TestRemoteArchiveErrors distinguishes missing commands, disabled exec and invalid extensions.
func TestRemoteArchiveErrors(t *testing.T) {
	f := server(t)
	p := client(t)
	id := p.connect(f)
	args := object{"scope": "remote", "connectionId": id, "workingDir": f.root, "targets": []string{"x"}, "outputName": "x.zip", "format": "zip"}
	f.missing.Store(true)
	r := p.response(p.send("archive.compress", args))
	errorKey(t, r, -32010, "ERR_REMOTE_COMMAND_MISSING")
	if r.Error.Data["command"] != "zip" || r.Error.Data["suggestion"] != "tar.gz" || r.Error.Data["detail"] == "" {
		t.Fatal(r)
	}
	f.deny.Store(true)
	errorKey(t, p.response(p.send("archive.compress", args)), -32011, "ERR_REMOTE_EXEC_UNSUPPORTED")
	errorKey(t, p.response(p.send("archive.extract", object{"scope": "local", "archivePath": "/x.rar", "destDir": "/tmp"})), -32012, "ERR_ARCHIVE_UNSUPPORTED_FORMAT")
}

// TestDirectoryDiff verifies all statuses below shared directories, sorting, and ignored paths.
func TestDirectoryDiff(t *testing.T) {
	f := server(t)
	p := client(t)
	local := t.TempDir()
	now := time.Now().Truncate(time.Second)
	for _, root := range []string{local, f.root} {
		for _, name := range []string{"a", "b", "equal", "size", "node_modules/deep/junk", "generated/drop/file"} {
			file := filepath.Join(root, "src", name)
			data := "x"
			if root == local && name == "size" {
				data = "xx"
			}
			writeFile(t, file, data)
			mtime := now
			if root == local && name == "a" || root == f.root && name == "b" {
				mtime = now.Add(5 * time.Second)
			}
			if root == local && name == "equal" {
				mtime = now.Add(time.Second)
			}
			must(t, os.Chtimes(file, mtime, mtime))
		}
	}
	writeFile(t, filepath.Join(local, "src/only_here"), "1")
	writeFile(t, filepath.Join(f.root, "src/only_there"), "2")
	for _, root := range []string{local, f.root} {
		must(t, os.Chtimes(filepath.Join(root, "src"), now, now))
	}
	args := object{"connectionId": p.connect(f), "localDir": local, "remoteDir": f.root, "ignorePatterns": []string{"node_*", "src/generated"}}
	result := p.call("diff.compare", args)
	want := object{"totalCount": float64(7), "sameCount": float64(2), "localOnlyCount": float64(1), "remoteOnlyCount": float64(1), "localNewerCount": float64(1), "remoteNewerCount": float64(1), "sizeMismatchCount": float64(1)}
	if !reflect.DeepEqual(result["summary"], want) {
		t.Fatal(result)
	}
	expected := map[string]string{"src/a": "local_newer", "src/b": "remote_newer", "src/size": "size_mismatch", "src/only_here": "local_only", "src/only_there": "remote_only"}
	verifyDiffItems(t, result, expected)
	args["includeSame"] = true
	expected["src"] = "same"
	expected["src/equal"] = "same"
	verifyDiffItems(t, p.call("diff.compare", args), expected)
	args["mtimeToleranceSec"] = 0
	expected["src/equal"] = "local_newer"
	verifyDiffItems(t, p.call("diff.compare", args), expected)
}

// verifyDiffItems checks exact relative paths, statuses and deterministic wire order.
func verifyDiffItems(t *testing.T, result object, want map[string]string) {
	t.Helper()
	rows := result["items"].([]any)
	actual := map[string]string{}
	var order []string
	for _, row := range rows {
		it := row.(object)
		name := it["relativePath"].(string)
		actual[name] = it["status"].(string)
		order = append(order, name)
	}
	if len(rows) != len(want) || !slices.IsSorted(order) || !reflect.DeepEqual(actual, want) {
		t.Fatalf("unexpected rows %v, want %v", rows, want)
	}
}

// TestDiffPrunesOneSidedDirectory checks that only the subtree root contributes to rows, summary and scan progress.
func TestDiffPrunesOneSidedDirectory(t *testing.T) {
	for _, side := range []string{"remote", "local"} {
		t.Run(side, func(t *testing.T) {
			f := server(t)
			p := client(t)
			local := t.TempDir()
			root := f.root
			if side == "local" {
				root = local
			}
			for i := range 1024 {
				file := fmt.Sprintf(".venv/lib/python3.12/site-packages/pkg%03d/f%02d.py", i/32, i%32)
				writeFile(t, filepath.Join(root, file), "x")
			}
			r := p.call("diff.compare", object{"connectionId": p.connect(f), "localDir": local, "remoteDir": f.root, "ignorePatterns": []string{}, "includeSame": true})
			verifyDiffItems(t, r, map[string]string{".venv": side + "_only"})
			it := r["items"].([]any)[0].(object)
			meta := it[side+"Meta"].(object)
			other := "local"
			if side == "local" {
				other = "remote"
			}
			if it["isDir"] != true || it[other+"Meta"] != nil || meta["isDir"] != true || meta["path"] != filepath.Join(root, ".venv") {
				t.Fatal(it)
			}
			summary := r["summary"].(object)
			if summary["totalCount"] != float64(1) || summary[side+"OnlyCount"] != float64(1) {
				t.Fatal(summary)
			}
			progress := p.receive(func(f frame) bool {
				return f.Method == "diff.progress" && f.Params["scanId"] == r["scanId"] && f.Params["currentPath"] == ""
			}).Params
			localCount, remoteCount := float64(0), float64(1)
			if side == "local" {
				localCount, remoteCount = remoteCount, localCount
			}
			if progress["scannedLocal"] != localCount || progress["scannedRemote"] != remoteCount {
				t.Fatal(progress)
			}
		})
	}
}
