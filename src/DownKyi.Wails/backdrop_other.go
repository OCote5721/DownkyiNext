//go:build !windows

package main

import "github.com/wailsapp/wails/v3/pkg/application"

func configureBackdrop(*application.WebviewWindowOptions) bool { return false }
func transparencyEnabled() bool                                { return false }
