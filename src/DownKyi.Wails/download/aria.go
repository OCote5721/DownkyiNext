package download

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

type External struct {
	Endpoint        string `json:"endpoint"`
	Secret          string `json:"secret"`
	RemoteDirectory string `json:"remoteDirectory"`
	Split           int    `json:"split"`
	SpeedKiB        int    `json:"speedKiB"`
	Allocation      string `json:"allocation"`
	Proxy           string `json:"proxy"`
}

type ariaRPCError struct {
	message     string
	missing     bool
	unsupported bool
}

func (e ariaRPCError) Error() string { return e.message }

func (external External) call(ctx context.Context, verb string, output any, args ...any) error {
	u, err := url.Parse(external.Endpoint)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || u.User != nil {
		return errors.New("Aria2 RPC 地址无效")
	}
	gid := ""
	if len(args) > 0 {
		gid, _ = args[0].(string)
	}
	if external.Secret != "" {
		args = append([]any{"token:" + external.Secret}, args...)
	}
	if args == nil {
		args = []any{}
	}
	request, err := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": "downkyi", "method": "aria2." + verb, "params": args})
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, u.String(), bytes.NewReader(request))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	client := &http.Client{Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	response, err := client.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return connectionFailure("aria2-rpc", "无法连接 Aria2 RPC", err)
	}
	defer response.Body.Close()
	var result struct {
		ID    string `json:"id"`
		Error *struct {
			Code    int    `json:"code"`
			Message string `json:"message"`
		} `json:"error"`
		Value json.RawMessage `json:"result"`
	}
	decodeErr := json.NewDecoder(io.LimitReader(response.Body, 2<<20)).Decode(&result)
	// aria2 reports a missing task as JSON-RPC error inside HTTP 400.
	if decodeErr == nil && result.Error != nil && result.ID == "downkyi" && (response.StatusCode == http.StatusOK || response.StatusCode == http.StatusBadRequest) {
		message := strings.ReplaceAll(strings.ToLower(strings.TrimSpace(result.Error.Message)), "gid#", "gid ")
		missing := len(gid) == 16 && message == "gid "+strings.ToLower(gid)+" is not found"
		unsupported := result.Error.Code == -32601 || strings.Contains(message, "no such method") || strings.Contains(message, "method not found")
		rpc := ariaRPCError{result.Error.Message, missing, unsupported}
		return &requestFailure{FailureInfo: FailureInfo{Source: "aria2-rpc", Failure: "aria2", HTTPStatus: response.StatusCode}, message: rpc.Error(), cause: rpc}
	}
	if response.StatusCode != http.StatusOK {
		return transferHTTPFailure("aria2-rpc", response.StatusCode, fmt.Sprintf("Aria2 RPC 返回 HTTP %d", response.StatusCode))
	}
	if decodeErr != nil {
		return fmt.Errorf("读取 Aria2 RPC 响应: %w", decodeErr)
	}
	if result.ID != "downkyi" || result.Error != nil || len(result.Value) == 0 {
		return errors.New("Aria2 RPC 响应无效")
	}
	if output == nil {
		return nil
	}
	return json.Unmarshal(result.Value, output)
}

func (external External) Version(ctx context.Context) (string, error) {
	var output struct {
		Version string `json:"version"`
	}
	err := external.call(ctx, "getVersion", &output)
	return output.Version, err
}

func missingGID(err error) bool {
	var rpc ariaRPCError
	return errors.As(err, &rpc) && rpc.missing
}

type ariaTask struct {
	GID   string
	Key   string
	Total int64
}

type ariaStatus struct {
	Status    string `json:"status"`
	Total     string `json:"totalLength"`
	Completed string `json:"completedLength"`
	Code      string `json:"errorCode"`
	Error     string `json:"errorMessage"`
}

func (external External) status(ctx context.Context, gid string) (ariaStatus, error) {
	var status ariaStatus
	err := external.call(ctx, "tellStatus", &status, gid, []string{"status", "totalLength", "completedLength", "errorCode", "errorMessage"})
	return status, err
}

// Some Motrix engines store unfinished transfers in SQLite instead of a
// .aria2 file. Only a method-not-found reply permits the standard fallback.
func (external External) hasCheckpoint(ctx context.Context, gid, destination string) (bool, error) {
	if _, err := os.Stat(destination + ".aria2"); err == nil {
		return true, nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return false, err
	}
	var state struct {
		Exists string `json:"exists"`
	}
	if err := external.call(ctx, "getCheckpointStatus", &state, gid); err != nil {
		var rpc ariaRPCError
		if errors.As(err, &rpc) && rpc.unsupported {
			return false, nil
		}
		return false, err
	}
	switch state.Exists {
	case "true":
		return true, nil
	case "false":
		return false, nil
	default:
		return false, errors.New("无法确认 Aria2 断点状态，已保留中转文件")
	}
}

func (s *Service) ariaStream(ctx context.Context, external External, destination string, stream stream, report func(int64, int64), paused func(chan<- struct{})) error {
	transferPath := destination + ".json"
	var transfer transferCheckpoint
	if readJSON(transferPath, &transfer) == nil && transfer.Key == stream.key && transfer.Finished {
		if info, err := os.Stat(destination); err == nil && info.Size() == transfer.Total && info.ModTime().UnixNano() == transfer.WriteTime {
			report(transfer.Total, transfer.Total)
			return nil
		}
	}
	checkpoint := destination + ".aria.json"
	var saved ariaTask
	if err := readJSON(checkpoint, &saved); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	attached := false
	resumeGID := ""
	if saved.GID != "" && !validAriaGID(saved.GID) {
		return errors.New("Aria2 任务 ID 无效，已保留中转文件")
	}
	if saved.GID != "" && saved.Key != stream.key {
		return errors.New("旧 Aria2 任务仍有记录，请先取消后再下载")
	}
	if saved.GID != "" {
		status, err := external.status(ctx, saved.GID)
		if err != nil && !missingGID(err) {
			return err
		}
		if missingGID(err) {
			partial, checkErr := external.hasCheckpoint(ctx, saved.GID, destination)
			if checkErr != nil {
				return checkErr
			}
			if partial {
				resumeGID = saved.GID
			} else if s.verifyMissingAria(ctx, destination, stream.addresses, saved.Total) {
				return finishAria(destination, transferPath, stream.key, report)
			}
			saved.GID = ""
		} else if status.Status == "paused" || status.Status == "active" || status.Status == "waiting" {
			attached = true
			if status.Status == "paused" {
				if err := external.call(context.WithoutCancel(ctx), "unpause", nil, saved.GID); err != nil {
					return err
				}
			}
		} else if status.Status == "error" || status.Status == "removed" {
			_ = external.call(ctx, "removeDownloadResult", nil, saved.GID)
			saved.GID = ""
		}
	}
	// Never changeUri on a live GID: this can crash the engine's write cache.
	submit := func() error {
		err := s.submitAria(ctx, external, destination, stream, &saved, resumeGID)
		resumeGID = ""
		return err
	}
	if saved.GID == "" {
		if err := submit(); err != nil {
			return err
		}
	}
	var resume chan struct{}
	for {
		if ctx.Err() != nil {
			return pauseAria(external, saved.GID)
		}
		status, err := external.status(ctx, saved.GID)
		if ctx.Err() != nil {
			return pauseAria(external, saved.GID)
		}
		if missingGID(err) {
			partial, checkErr := external.hasCheckpoint(ctx, saved.GID, destination)
			if checkErr != nil {
				return checkErr
			}
			if !partial && s.verifyMissingAria(ctx, destination, stream.addresses, saved.Total) {
				return finishAria(destination, transferPath, stream.key, report)
			}
			return errors.New("Aria2 任务已丢失，已保留中转文件，请重试")
		}
		if err != nil {
			return err
		}
		total, _ := strconv.ParseInt(status.Total, 10, 64)
		completed, _ := strconv.ParseInt(status.Completed, 10, 64)
		if total > 0 && saved.Total != total {
			saved.Total = total
			if err := writeJSON(checkpoint, saved); err != nil {
				return err
			}
		}
		if status.Status != "paused" && resume != nil {
			resume = nil
			paused(nil)
		}
		if status.Status != "paused" && status.Status != "complete" && (completed > 0 || total > 0) {
			report(completed, saved.Total)
		}
		switch status.Status {
		case "complete":
			if total <= 0 || total != completed {
				return errors.New("Aria2 报告的完成长度不匹配")
			}
			for attempt := 0; ; attempt++ {
				if info, err := os.Lstat(destination); err == nil && info.Mode().IsRegular() && info.Size() == total {
					break
				}
				if attempt >= 7 {
					return errors.New("Aria2 已完成，但本机中转文件无法核对，请检查共享目录")
				}
				select {
				case <-ctx.Done():
					return ctx.Err()
				case <-time.After(250 * time.Millisecond):
				}
			}
			return finishAria(destination, transferPath, stream.key, report)
		case "paused":
			if paused == nil {
				return ErrExternalPaused
			}
			if resume == nil {
				if completed > 0 || total > 0 {
					report(completed, saved.Total)
				}
				resume = make(chan struct{}, 1)
				paused(resume)
			}
		case "error", "removed":
			// Only a resumed, stopped task may retry once using newly resolved URLs.
			if attached && status.Status == "error" && (status.Code == "3" || status.Code == "22" || status.Code == "24") {
				attached = false
				_ = external.call(ctx, "removeDownloadResult", nil, saved.GID)
				if err := submit(); err != nil {
					return err
				}
				continue
			}
			return fmt.Errorf("Aria2 下载失败: %s", status.Error)
		case "active", "waiting":
		default:
			return errors.New("Aria2 返回了未知任务状态")
		}
		select {
		case <-ctx.Done():
			return pauseAria(external, saved.GID)
		case <-resume:
			// An external resume can race the queue button.
			if err := external.call(ctx, "unpause", nil, saved.GID); err != nil {
				if ctx.Err() != nil {
					return pauseAria(external, saved.GID)
				}
				now, statusErr := external.status(ctx, saved.GID)
				if statusErr != nil || now.Status == "paused" {
					return err
				}
			}
		case <-time.After(800 * time.Millisecond):
		}
	}
}

func (s *Service) submitAria(ctx context.Context, external External, destination string, stream stream, saved *ariaTask, resumeGID string) error {
	checkpoint := destination + ".aria.json"
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if resumeGID == "" {
		if info, err := os.Stat(destination); err == nil && info.Size() > 0 {
			if _, err := os.Stat(destination + ".aria2"); errors.Is(err, os.ErrNotExist) {
				return errors.New("已有 Aria2 中转文件但无法核验完整性")
			}
		}
		var gid [8]byte
		if _, err := rand.Read(gid[:]); err != nil {
			return err
		}
		resumeGID = hex.EncodeToString(gid[:])
	}
	*saved = ariaTask{GID: resumeGID, Key: stream.key}
	if err := writeJSON(checkpoint, saved); err != nil {
		return err
	}
	dir := filepath.Dir(destination)
	if external.RemoteDirectory != "" {
		dir = ariaPath(external.RemoteDirectory, filepath.Base(dir))
	}
	options := map[string]any{"gid": saved.GID, "dir": dir, "out": filepath.Base(destination), "continue": "true", "allow-overwrite": "false", "auto-file-renaming": "false", "header": []string{"Referer: " + referer, "User-Agent: " + s.resolvedUserAgent()}}
	if external.Split > 0 {
		options["split"] = strconv.Itoa(min(external.Split, 16))
		options["max-connection-per-server"] = options["split"]
	}
	if external.SpeedKiB > 0 {
		options["max-download-limit"] = strconv.Itoa(external.SpeedKiB) + "K"
	}
	if external.Allocation == "none" || external.Allocation == "prealloc" || external.Allocation == "falloc" || external.Allocation == "trunc" {
		options["file-allocation"] = external.Allocation
	}
	if external.Proxy != "" {
		options["all-proxy"] = external.Proxy
	}
	// Wait for the bounded RPC before a concurrent pause/cancel queries this GID.
	var reported string
	if err := external.call(context.WithoutCancel(ctx), "addUri", &reported, stream.addresses, options); err != nil {
		return err
	}
	if reported != saved.GID {
		return errors.New("Aria2 返回了不同的任务 ID")
	}
	return nil
}

var ErrExternalPaused = errors.New("Aria2 任务已暂停，可从队列继续")

func pauseAria(external External, gid string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	status, err := external.status(ctx, gid)
	if missingGID(err) {
		return context.Canceled
	}
	if err != nil {
		return err
	}
	if status.Status == "active" || status.Status == "waiting" {
		if err := external.call(ctx, "forcePause", nil, gid); err != nil && !missingGID(err) {
			return err
		}
	}
	return context.Canceled
}

func ariaPath(dir, leaf string) string {
	separator := "/"
	if strings.Contains(dir, `\`) {
		separator = `\`
	}
	return strings.TrimRight(dir, `/\`) + separator + leaf
}

func finishAria(destination, checkpoint, key string, report func(int64, int64)) error {
	info, err := os.Stat(destination)
	if err != nil {
		return err
	}
	report(info.Size(), info.Size())
	return writeJSON(checkpoint, transferCheckpoint{Key: key, Total: info.Size(), Finished: true, WriteTime: info.ModTime().UnixNano()})
}

func (s *Service) verifyMissingAria(ctx context.Context, destination string, addresses []string, total int64) bool {
	if _, err := os.Stat(destination + ".aria2"); !errors.Is(err, os.ErrNotExist) {
		return false
	}
	file, err := os.Open(destination)
	if err != nil {
		return false
	}
	defer file.Close()
	stat, err := file.Stat()
	if err != nil || stat.Size() <= 1 || (total > 0 && stat.Size() != total) {
		return false
	}
	offset := max(1, stat.Size()-32768)
	local, err := io.ReadAll(io.NewSectionReader(file, offset, stat.Size()-offset))
	if err != nil {
		return false
	}
	for _, address := range addresses {
		response, err := s.mediaResponse(ctx, address, offset, "")
		if err != nil {
			continue
		}
		encoding := response.Header.Get("Content-Encoding")
		valid := (encoding == "" || strings.EqualFold(encoding, "identity")) && response.StatusCode == http.StatusPartialContent && response.Header.Get("Content-Range") == fmt.Sprintf("bytes %d-%d/%d", offset, stat.Size()-1, stat.Size())
		remote, err := io.ReadAll(io.LimitReader(response.Body, int64(len(local)+1)))
		response.Body.Close()
		if valid && err == nil && bytes.Equal(local, remote) {
			return true
		}
	}
	return false
}

func validAriaGID(gid string) bool {
	if len(gid) != 16 {
		return false
	}
	_, err := hex.DecodeString(gid)
	return err == nil
}

func CancelExternal(ctx context.Context, external External, work string) error {
	entries, err := os.ReadDir(work)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if !strings.HasSuffix(entry.Name(), ".aria.json") {
			continue
		}
		path := filepath.Join(work, entry.Name())
		var task ariaTask
		if err := readJSON(path, &task); err != nil {
			return err
		}
		if !validAriaGID(task.GID) {
			return errors.New("Aria2 任务 ID 无效，已保留中转文件")
		}
		status, err := external.status(ctx, task.GID)
		if missingGID(err) {
			continue
		}
		if err != nil {
			return err
		}
		switch status.Status {
		case "removed", "complete", "error":
		case "active", "waiting", "paused":
			if err := external.call(ctx, "forceRemove", nil, task.GID); err != nil && !missingGID(err) {
				return err
			}
			status, err = external.status(ctx, task.GID)
			if missingGID(err) {
				continue
			}
			if err != nil {
				return err
			}
			if status.Status != "removed" && status.Status != "complete" && status.Status != "error" {
				return errors.New("Aria2 尚未确认任务停止")
			}
		default:
			return errors.New("Aria2 任务状态未知，已保留中转文件")
		}
		_ = external.call(ctx, "removeDownloadResult", nil, task.GID)
	}
	return nil
}

func ValidRPC(external External) bool {
	u, err := url.Parse(external.Endpoint)
	if err != nil || u.User != nil || u.Hostname() == "" || (u.Scheme != "http" && u.Scheme != "https") {
		return false
	}
	host := strings.ToLower(u.Hostname())
	return host == "localhost" || host == "127.0.0.1" || host == "::1" || external.RemoteDirectory != ""
}
