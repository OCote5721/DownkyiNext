package main

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"downkyinext.local/app/queue"
)

type diagnosticReport struct {
	Build       BuildInfo         `json:"build"`
	OS          string            `json:"os"`
	Arch        string            `json:"arch"`
	Queue       queue.Diagnostics `json:"queue"`
	ToolsActive bool              `json:"toolsActive"`
	ToolError   bool              `json:"toolError"`
}

func (s *DesktopService) ExportDiagnostics() (bool, error) {
	path, err := s.app.Dialog.SaveFile().AttachToWindow(s.window).SetMessage("仅保存运行环境、任务统计和最近 100 条脱敏事件，不会上传。").
		SetFilename("DownKyiNext-diagnostics-"+time.Now().Format("20060102-150405")+".json").
		AddFilter("JSON 诊断日志", "*.json").PromptForSingleSelection()
	if err != nil {
		return false, errors.New("无法打开保存窗口")
	}
	if path == "" {
		return false, nil
	}
	if !strings.EqualFold(filepath.Ext(path), ".json") {
		return false, errors.New("请使用 .json 扩展名")
	}
	tools := s.ToolQueueSnapshot()
	report := diagnosticReport{
		Build: currentBuild, OS: runtime.GOOS, Arch: runtime.GOARCH, Queue: s.jobs.Diagnostics(),
		ToolsActive: tools.Active, ToolError: tools.LastError != "",
	}
	if err := writeDiagnostics(path, report); err != nil {
		return false, errors.New("无法保存诊断日志，请检查目录权限和可用空间")
	}
	return true, nil
}

func writeDiagnostics(path string, report diagnosticReport) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".diagnostics-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	enc := json.NewEncoder(file)
	enc.SetIndent("", "  ")
	if err := errors.Join(enc.Encode(report), file.Sync(), file.Close()); err != nil {
		return err
	}
	return os.Rename(file.Name(), path)
}
