//go:build !windows && !darwin

package main

func (*DesktopService) installTray(func()) {}
