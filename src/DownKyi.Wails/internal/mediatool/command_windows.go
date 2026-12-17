package mediatool

import (
	"context"
	"os/exec"
	"syscall"

	"golang.org/x/sys/windows"
)

// CommandContext runs FFmpeg and FFprobe without allocating a console for the GUI.
func CommandContext(ctx context.Context, program string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, program, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: windows.CREATE_NO_WINDOW, HideWindow: true}
	return cmd
}
