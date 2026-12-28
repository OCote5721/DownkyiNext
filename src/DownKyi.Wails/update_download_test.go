package main

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"debug/pe"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestUpdatePackages(t *testing.T) {
	const tag = "0.1.0-beta"
	const prefix = "DownKyiNext-0.1.0-beta-build50-"
	digest := "sha256:" + strings.Repeat("1", 64)
	var assets []UpdatePackage
	for _, suffix := range []string{"windows-amd64", "windows-amd64-full", "windows-arm64", "macos-arm64", "windows-arm64-full", "windows-arm64/other"} {
		assets = append(assets, UpdatePackage{Name: prefix + suffix + ".zip", Digest: digest})
	}
	for _, d := range []string{"", "sha256:1234", strings.Replace(digest, "sha256", "md5", 1)} {
		assets = append(assets, UpdatePackage{Name: prefix + "windows-arm64.zip", Digest: d})
	}
	for _, tc := range []struct {
		tag, platform, arch string
		count               int
	}{
		{tag, "darwin", "arm64", 1}, {tag, "windows", "arm64", 1}, {"v" + tag, "windows", "amd64", 2},
		{tag + "-build50", "windows", "arm64", 1}, {tag + "-build51", "windows", "arm64", 0},
		{tag, "windows", "386", 0}, {"0.1.1-beta", "darwin", "arm64", 0},
	} {
		if got := matchPackages(tc.tag, assets, tc.platform, tc.arch); len(got) != tc.count {
			t.Errorf("%+v got %+v", tc, got)
		}
	}
}

func TestUpdatePreview(t *testing.T) {
	updatePreviewTag = "0.1.0-beta"
	t.Cleanup(func() { updatePreviewTag = "" })
	releases := []githubRelease{{Tag: updatePreviewTag, Prerelease: true}, {Tag: "0.1.5-beta", Prerelease: true}}
	for _, channel := range []string{"DEV", "BETA", "RELEASE"} {
		info, err := availableRelease(BuildInfo{"0.1.1", 53, channel}, releases)
		want := map[string]string{"DEV": updatePreviewTag, "BETA": "0.1.5-beta", "RELEASE": ""}[channel]
		if err != nil || info.Tag != want || info.Preview != (channel == "DEV") {
			t.Errorf("%s %+v %v", channel, info, err)
		}
	}
}

func TestUpdateDigestSource(t *testing.T) {
	digest := "sha256:" + strings.Repeat("2", 64)
	name := "DownKyiNext-0.1.2-beta-build55-" + strings.ReplaceAll(runtime.GOOS, "darwin", "macos") + "-" + runtime.GOARCH + ".zip"
	if len(matchPackages("0.1.2-beta", []UpdatePackage{{Name: name, Digest: digest}}, runtime.GOOS, runtime.GOARCH)) == 0 {
		t.Skip("unsupported target")
	}
	client := &http.Client{Transport: releaseTransport(func(r *http.Request) (*http.Response, error) {
		body := fmt.Sprintf(`[{"tag_name":"0.1.2-beta","assets":[{"name":"%s","digest":"%s","size":999}]}]`, name, digest)
		if r.URL.String() != releasesAPI {
			body = fmt.Sprintf(`<clipboard-copy aria-label="Copy to clipboard digest for %s" type="button" value="%s"></clipboard-copy>`, name, digest)
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	info, err := checkReleases(t.Context(), client, BuildInfo{"0.1.1", 53, "DEV"})
	if err != nil || len(info.Packages) != 1 || info.Packages[0].Digest != digest || info.Packages[0].Size != 999 {
		t.Fatalf("API %+v %v", info, err)
	}
	fallback := publishedAssets(t.Context(), client, currentBuild, info.Tag)
	if len(fallback) != 1 || fallback[0].Digest != digest || fallback[0].Name != name {
		t.Fatalf("fallback %+v", fallback)
	}
}

func TestSaveUpdate(t *testing.T) {
	var data bytes.Buffer
	z := zip.NewWriter(&data)
	w, err := z.Create("DownKyiNext.exe")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = w.Write(testPE(pe.IMAGE_FILE_MACHINE_ARM64)); err != nil {
		t.Fatal(err)
	}
	if err = z.Close(); err != nil {
		t.Fatal(err)
	}
	digest := func(b []byte) string { return fmt.Sprintf("sha256:%x", sha256.Sum256(b)) }
	for _, tc := range []string{"ok", "wrong arch", "wrong hash", "wrong size", "not zip", "cancel", "timeout", "http error", "redirect"} {
		t.Run(tc, func(t *testing.T) {
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			path := filepath.Join(t.TempDir(), "测试.zip")
			if err := os.WriteFile(path, []byte("keep"), 0600); err != nil {
				t.Fatal(err)
			}
			payload := data.Bytes()
			if tc == "not zip" {
				payload = []byte("not zip")
			}
			pkg := UpdatePackage{Name: "DownKyiNext-0.1.2-beta-windows-arm64.zip", Digest: digest(payload)}
			if tc == "wrong arch" {
				pkg.Name = strings.Replace(pkg.Name, "arm64", "amd64", 1)
			}
			if tc == "wrong hash" {
				pkg.Digest = digest(nil)
			}
			if tc == "wrong size" {
				pkg.Size = 1
			}
			client := updateClient()
			client.Transport = releaseTransport(func(r *http.Request) (*http.Response, error) {
				if r.URL.String() != releasesPage+"/download/0.1.2-beta/"+pkg.Name || r.Header.Get("Cookie") != "" || r.Header.Get("Authorization") != "" {
					t.Fatal("unexpected request")
				}
				resp := &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(payload)), ContentLength: int64(len(payload))}
				switch tc {
				case "http error":
					resp.StatusCode = 404
				case "timeout":
					return nil, context.DeadlineExceeded
				case "redirect":
					resp.StatusCode = 302
					resp.Header = http.Header{"Location": {"https://example.invalid/file.zip"}}
				}
				return resp, nil
			})
			verified := false
			err := saveUpdate(ctx, client, "0.1.2-beta", pkg, path, func(n, total int64, verify bool) {
				if tc == "cancel" {
					cancel()
				}
				if verify {
					verified = n == int64(len(payload)) && total == n
				}
			})
			if tc == "wrong arch" && !errors.Is(err, errUpdateArch) {
				t.Fatalf("architecture mismatch: %v", err)
			}
			if (tc == "ok") != (err == nil) || tc == "ok" && !verified || tc == "cancel" && !errors.Is(err, context.Canceled) || tc == "wrong hash" && !errors.Is(err, errUpdateDigest) {
				t.Fatalf("err=%v verifying=%v", err, verified)
			}
			got, err := os.ReadFile(path)
			if err != nil || tc == "ok" && !bytes.Equal(got, payload) || tc != "ok" && string(got) != "keep" {
				t.Fatalf("destination changed unexpectedly %v", err)
			}
			files, err := os.ReadDir(filepath.Dir(path))
			if err != nil || len(files) != 1 {
				t.Fatalf("partial files left %v", files)
			}
		})
	}
}

func TestRejectUnknownUpdate(t *testing.T) {
	s := new(DesktopService)
	if _, err := s.DownloadUpdate(t.Context(), "0.1.0-beta", "other.zip"); err == nil {
		t.Fatal("accepted unknown file")
	}
}

func testPE(machine uint16) []byte {
	data := make([]byte, 160)
	copy(data, "MZ")
	binary.LittleEndian.PutUint32(data[60:], 128)
	copy(data[128:], "PE\x00\x00")
	binary.LittleEndian.PutUint16(data[132:], machine)
	return data
}

func TestUpdateArch(t *testing.T) {
	arm, x64 := testPE(pe.IMAGE_FILE_MACHINE_ARM64), testPE(pe.IMAGE_FILE_MACHINE_AMD64)
	badOffset := testPE(pe.IMAGE_FILE_MACHINE_ARM64)
	binary.LittleEndian.PutUint32(badOffset[60:], 0xffffffff)
	for _, tc := range []struct {
		arch  string
		files map[string][]byte
		ok    bool
	}{
		{"windows-arm64", map[string][]byte{"DownKyiNext.exe": arm}, true},
		{"windows-amd64", map[string][]byte{"DownKyiNext.exe": x64}, true},
		{"windows-amd64-full", map[string][]byte{"DownKyiNext.exe": x64, "tools/ffmpeg.exe": arm}, true},
		{"windows-arm64", map[string][]byte{"DownKyiNext.exe": x64}, false},
		{"windows-arm64", map[string][]byte{"DownKyiNext.exe": arm, "downkyinext.exe": x64}, false},
		{"windows-arm64", map[string][]byte{"tools/DownKyiNext.exe": arm}, false},
		{"windows-arm64", map[string][]byte{"DownKyiNext.exe": badOffset}, false},
		{"windows-arm64", map[string][]byte{"DownKyiNext.exe": arm[:130]}, false},
		{"macos-arm64", map[string][]byte{"DownKyi Next.app/Contents/Info.plist": nil}, true},
	} {
		t.Run(tc.arch, func(t *testing.T) {
			var b bytes.Buffer
			z := zip.NewWriter(&b)
			for name, data := range tc.files {
				w, err := z.Create(name)
				if err != nil {
					t.Fatal(err)
				}
				if _, err := w.Write(data); err != nil {
					t.Fatal(err)
				}
			}
			if err := z.Close(); err != nil {
				t.Fatal(err)
			}
			r, err := zip.NewReader(bytes.NewReader(b.Bytes()), int64(b.Len()))
			if err != nil {
				t.Fatal(err)
			}
			err = checkUpdateArch("DownKyiNext-0.1.2-beta-build56-"+tc.arch+".zip", r)
			if (err == nil) != tc.ok {
				t.Fatalf("want accepted %t, got %v", tc.ok, err)
			}
		})
	}
}
