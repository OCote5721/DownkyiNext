//go:build windows && downkyi_updater

package main

import (
	"bytes"
	"debug/pe"
	"runtime"
	"testing"
)

// Windows can classify an unmanifested Updater.exe as an installer and
// refuse CreateProcess with ERROR_ELEVATION_REQUIRED (740). Check the
// actual embedded PE, not just the source XML or the host executable.
func TestEmbeddedUpdateHelper(t *testing.T) {
	helper, err := pe.NewFile(bytes.NewReader(helperBinary))
	if err != nil {
		t.Fatal(err)
	}
	defer helper.Close()
	want := map[string]uint16{"amd64": pe.IMAGE_FILE_MACHINE_AMD64, "arm64": pe.IMAGE_FILE_MACHINE_ARM64}
	if helper.Machine != want[runtime.GOARCH] {
		t.Fatalf("unexpected helper machine %#x", helper.Machine)
	}
	section := helper.Section(".rsrc")
	if section == nil {
		t.Fatal("embedded helper lacks manifest resources")
	}
	data, err := section.Data()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(data, []byte(`requestedExecutionLevel level="asInvoker" uiAccess="false"`)) {
		t.Fatal("helper must launch without elevation")
	}
}
