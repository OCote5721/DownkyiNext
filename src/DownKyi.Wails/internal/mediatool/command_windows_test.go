package mediatool

import (
	"fmt"
	"os"
	"strings"
	"testing"

	"golang.org/x/sys/windows"
)

func TestCommandWithoutConsole(t *testing.T) {
	if os.Getenv("DOWNKYI_TEST_CONSOLE_CHILD") == "1" {
		hwnd, _, _ := windows.NewLazySystemDLL("kernel32.dll").NewProc("GetConsoleWindow").Call()
		fmt.Printf("console=%d\n", hwnd)
		return
	}
	cmd := CommandContext(t.Context(), os.Args[0], "-test.run=^TestCommandWithoutConsole$")
	cmd.Env = append(os.Environ(), "DOWNKYI_TEST_CONSOLE_CHILD=1")
	output, err := cmd.CombinedOutput()
	if err != nil || !strings.Contains(string(output), "console=0\n") {
		t.Fatalf("expected captured output without a console, got %q (%v)", output, err)
	}
}
