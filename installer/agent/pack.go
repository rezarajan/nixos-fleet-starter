package main

// A folder as an initrd: the kernel unpacks any number of them, one after another.

import (
	"bytes"
	"compress/gzip"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
)

func pack(out io.Writer, dir string) error {
	gz := gzip.NewWriter(out)
	pad := func(n int) error {
		_, err := gz.Write(make([]byte, (4-n%4)%4))
		return err
	}
	ino := 0
	entry := func(name string, mode uint32, data []byte) error {
		ino++
		nlink := 1
		if mode&0o040000 != 0 {
			nlink = 2
		}
		h := fmt.Sprintf("070701%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x",
			ino, mode, 0, 0, nlink, 0, len(data), 0, 0, 0, 0, len(name)+1, 0)
		if _, err := io.WriteString(gz, h+name+"\x00"); err != nil {
			return err
		}
		if err := pad(len(h) + len(name) + 1); err != nil {
			return err
		}
		if _, err := io.Copy(gz, bytes.NewReader(data)); err != nil {
			return err
		}
		return pad(len(data))
	}
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(dir, path)
		if err != nil || rel == "." {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		perm := uint32(info.Mode().Perm())
		switch {
		case d.IsDir():
			return entry(rel, 0o040000|perm, nil)
		case info.Mode().IsRegular():
			b, err := os.ReadFile(path)
			if err != nil {
				return err
			}
			return entry(rel, 0o100000|perm, b)
		}
		return nil // nothing else belongs in an identity
	})
	if err != nil {
		return err
	}
	if err := entry("TRAILER!!!", 0, nil); err != nil {
		return err
	}
	return gz.Close()
}
