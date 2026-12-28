package main

import "testing"

func TestResolveDarkTheme(t *testing.T) {
	for _, tc := range []struct {
		theme      string
		systemDark bool
		want       bool
	}{
		{"dark", false, true},
		{"dark", true, true},
		{"light", false, false},
		{"light", true, false},
		{"system", false, false},
		{"system", true, true},
		{"", true, true},
	} {
		if got := resolveDarkTheme(tc.theme, tc.systemDark); got != tc.want {
			t.Errorf("resolveDarkTheme(%q, %v) = %v, want %v", tc.theme, tc.systemDark, got, tc.want)
		}
	}
}

func TestWindowsBackgroundColour(t *testing.T) {
	light := windowsBackgroundColour(false)
	if light.Red != 243 || light.Green != 243 || light.Blue != 243 {
		t.Fatalf("light = %+v, want #f3f3f3", light)
	}
	dark := windowsBackgroundColour(true)
	if dark.Red != 32 || dark.Green != 32 || dark.Blue != 32 {
		t.Fatalf("dark = %+v, want #202020", dark)
	}
}
