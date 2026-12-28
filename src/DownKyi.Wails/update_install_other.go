//go:build !windows && !darwin

package main

import "context"

func handleUpdateHelper()   {}
func supportsInstall() bool { return false }
func confirmUpdateStartup() {}
func (*DesktopService) startInstaller(context.Context, pendingUpdate, func()) error {
	return errInstallLocation
}
