//go:build !windows

package mediatool

import (
	"context"
	"os/exec"
)

func CommandContext(ctx context.Context, program string, args ...string) *exec.Cmd {
	return exec.CommandContext(ctx, program, args...)
}
