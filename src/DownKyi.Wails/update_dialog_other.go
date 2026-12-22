//go:build !darwin

package main

import "context"

// Non-macOS platforms present the update dialog in Vue.
func (*DesktopService) PresentUpdate(context.Context, string) bool { return false }
