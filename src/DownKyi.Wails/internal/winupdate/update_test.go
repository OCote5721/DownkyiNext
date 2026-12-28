package winupdate

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"debug/pe"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

const slot = ".downkyi-update-1234"

func fixture(t *testing.T, names ...string) []byte {
	t.Helper()
	var buf bytes.Buffer
	z := zip.NewWriter(&buf)
	for _, name := range append([]string{Program, "LICENSE"}, names...) {
		f, err := z.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if name == Program {
			b := make([]byte, 128)
			copy(b, "MZ")
			binary.LittleEndian.PutUint32(b[60:], 64)
			copy(b[64:], "PE")
			binary.LittleEndian.PutUint16(b[68:], pe.IMAGE_FILE_MACHINE_AMD64)
			if _, err = f.Write(b); err != nil {
				t.Fatal(err)
			}
		} else if _, err = f.Write([]byte("new")); err != nil {
			t.Fatal(err)
		}
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func roots(t *testing.T) (*os.Root, *os.Root) {
	t.Helper()
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { root.Close() })
	if err = root.Mkdir(slot, 0700); err != nil {
		t.Fatal(err)
	}
	work, err := root.OpenRoot(slot)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { work.Close() })
	return root, work
}

func TestRejectUnexpectedPayload(t *testing.T) {
	for _, name := range []string{"../out", "tools/other.exe", "tools/../outside", "LICENSE", "license", "tools/ffmpeg.exe", "C:/x", "tools\\other.dll", "wrong-digest", "wrong-arch", "incomplete-full"} {
		t.Run(name, func(t *testing.T) {
			_, w := roots(t)
			b := fixture(t, name)
			arch := "amd64"
			if name == "wrong-arch" || name == "wrong-digest" || name == "incomplete-full" {
				b = fixture(t)
			}
			sum := fmt.Sprintf("sha256:%x", sha256.Sum256(b))
			if name == "wrong-digest" {
				sum = "invalid"
			}
			if name == "wrong-arch" {
				arch = "arm64"
			}
			if _, err := Stage(w, bytes.NewReader(b), int64(len(b)), sum, arch, name == "incomplete-full"); err == nil {
				t.Fatal("unexpected package accepted")
			}
		})
	}
}

func TestPortableUpdate(t *testing.T) {
	for _, mode := range []string{"standard", "full", "interrupted", "launch failure", "startup timeout"} {
		t.Run(mode, func(t *testing.T) {
			root, w := roots(t)
			if err := root.Mkdir("tools", 0700); err != nil {
				t.Fatal(err)
			}
			for _, name := range []string{"LICENSE", Program, "notes.txt", "tools/ffmpeg.exe", "tools/aria2c.exe"} {
				if err := root.WriteFile(name, []byte("old"), 0600); err != nil {
					t.Fatal(err)
				}
			}
			full := mode != "standard"
			b := fixture(t)
			if full {
				names := append([]string(nil), mediaFiles...)
				for _, lib := range libraries {
					names = append(names, "tools/"+lib+"-62.dll")
				}
				b = fixture(t, names...)
			}
			files, err := Stage(w, bytes.NewReader(b), int64(len(b)), fmt.Sprintf("sha256:%x", sha256.Sum256(b)), "amd64", full)
			if err != nil {
				t.Fatal(err)
			}
			if mode == "interrupted" {
				if err = w.Remove("new/" + Program); err != nil {
					t.Fatal(err)
				}
			}
			err = Apply(root, slot, files, func() error {
				switch mode {
				case "launch failure":
					return errors.New("failed to launch")
				case "interrupted":
					t.Fatal("attempt to run incomplete package")
				case "startup timeout":
					return ErrUnconfirmed
				}
				return nil
			})
			rollback := mode == "interrupted" || mode == "launch failure"
			if (err != nil) != (rollback || mode == "startup timeout") {
				t.Fatal(err)
			}
			check := func(name, want string) {
				t.Helper()
				data, e := root.ReadFile(name)
				if e != nil || string(data) != want {
					t.Fatalf("%s got %q, %v", name, data, e)
				}
			}
			check("notes.txt", "old")
			check("tools/aria2c.exe", "old")
			if rollback {
				check(Program, "old")
				check("LICENSE", "old")
			} else {
				check("LICENSE", "new")
				check(slot+"/old/"+Program, "old")
			}
			if rollback || !full {
				check("tools/ffmpeg.exe", "old")
				if _, e := root.Stat("tools/ffprobe.exe"); !errors.Is(e, os.ErrNotExist) {
					t.Fatal("new tools survived rollback")
				}
			} else {
				check("tools/ffmpeg.exe", "new")
				check("tools/ffprobe.exe", "new")
			}
		})
	}
}

func TestRefuseRedirectedTools(t *testing.T) {
	r, _ := roots(t)
	if err := os.Symlink(t.TempDir(), filepath.Join(r.Name(), "tools")); err != nil {
		t.Skip(err)
	}
	if Preflight(r, []string{"tools/ffmpeg.exe", Program}) == nil {
		t.Fatal("followed symlink")
	}
}
