//go:build !darwin

package main

// Non-macOS clients update their Vue menu directly.
func (*DesktopService) UpdateQueueMenu(int, int, []bool) {}
