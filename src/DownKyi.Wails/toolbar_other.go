//go:build !darwin && !windows

package main

func (s *DesktopService) syncToolbar(int, bool, bool, string, int) bool { return false }

func (*DesktopService) openQueueMenu(int, float64, float64, float64, []QueueMenuItem) int { return -2 }

func (*DesktopService) confirmAction(string, string, string, string, string, bool) int { return -2 }
