//go:build !windows

package main

import "github.com/wailsapp/wails/v3/pkg/application"

func configureBackdrop(*application.WebviewWindowOptions) bool                 { return false }
func activeBackdrop(*application.WebviewWindow, application.BackdropType) bool { return false }

func initialBackgroundColour(theme string) application.RGBA {
	if theme == "light" {
		return application.NewRGB(245, 245, 244)
	}
	return application.NewRGB(34, 33, 31)
}
