package main

import (
	"slices"
	"strings"
	"testing"
)

func TestInstalledFonts(t *testing.T) {
	names, err := installedFonts()
	if err != nil || len(names) == 0 || !slices.IsSorted(names) {
		t.Fatalf("font enumeration: %d families, %v", len(names), err)
	}
	seen := map[string]bool{}
	for _, name := range names {
		key := strings.ToLower(name)
		if seen[key] || strings.HasPrefix(name, "@") || strings.HasPrefix(key, "wingdings") || key == "webdings" {
			t.Fatalf("unexpected font %q", name)
		}
		seen[key] = true
	}
	t.Logf("%d font families", len(names))
}
