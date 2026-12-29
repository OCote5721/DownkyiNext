package download

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

type transferCheckpoint struct {
	Key       string
	ETag      string
	Modified  string
	Total     int64
	Finished  bool
	WriteTime int64
}

func (c transferCheckpoint) validator() string {
	if c.ETag != "" {
		return c.ETag
	}
	return c.Modified
}

type mediaStatus int

func (code mediaStatus) Error() string {
	return fmt.Sprintf("媒体服务器返回 HTTP %d", int(code))
}

func needsNewAddress(err error) bool {
	var status mediaStatus
	return errors.As(err, &status) && (status == 401 || status == 403 || status == 404 || status == 410)
}

func temporaryTransfer(err error) bool {
	var status mediaStatus
	var network *net.OpError
	var dns *net.DNSError
	return errors.Is(err, io.ErrUnexpectedEOF) || errors.As(err, &network) || errors.As(err, &dns) ||
		errors.Is(err, context.DeadlineExceeded) || errors.As(err, &status) && (status == 408 || status == 502 || status == 503 || status == 504)
}

func (s *Service) fetchStream(ctx context.Context, destination string, stream stream, report func(int64, int64)) error {
	checkpoint := destination + ".json"
	var previous transferCheckpoint
	_ = readJSON(checkpoint, &previous)
	if previous.Key == stream.key && previous.Finished {
		if info, err := os.Stat(destination); err == nil && info.Size() == previous.Total && info.ModTime().UnixNano() == previous.WriteTime {
			report(previous.Total, previous.Total)
			return nil
		}
	}
	var last, expired error
	for _, address := range stream.addresses {
		last = s.copyStream(ctx, destination, checkpoint, address, stream.key, report)
		if last == nil {
			return nil
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if needsNewAddress(last) {
			expired = last
		}
	}
	if expired != nil {
		last = expired
	}
	return fmt.Errorf("下载 %s: %w", filepath.Base(destination), last)
}

func (s *Service) copyStream(ctx context.Context, destination, checkpoint, address, key string, report func(int64, int64)) error {
	requestCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	var previous transferCheckpoint
	var offset int64
	if readJSON(checkpoint, &previous) == nil && previous.Key == key && !previous.Finished && previous.validator() != "" {
		if stat, err := os.Stat(destination); err == nil && stat.Size() < previous.Total {
			offset = stat.Size()
		}
	}
	response, err := s.mediaResponse(requestCtx, address, offset, previous.validator())
	if err != nil {
		return err
	}
	if offset > 0 && (response.StatusCode == http.StatusRequestedRangeNotSatisfiable || response.StatusCode == http.StatusPartialContent && !matchesRange(response, offset, previous)) {
		response.Body.Close()
		offset = 0
		response, err = s.mediaResponse(requestCtx, address, 0, "")
		if err != nil {
			return err
		}
	}
	defer response.Body.Close()

	current := previous
	flags := os.O_WRONLY | os.O_CREATE | os.O_APPEND
	switch response.StatusCode {
	case http.StatusOK:
		offset, flags = 0, os.O_WRONLY|os.O_CREATE|os.O_TRUNC
		current = transferCheckpoint{Key: key, Total: response.ContentLength,
			ETag: strongETag(response.Header.Get("ETag")), Modified: response.Header.Get("Last-Modified")}
	case http.StatusPartialContent:
		if offset <= 0 || !matchesRange(response, offset, previous) {
			return errors.New("媒体续传区间与本地检查点不匹配")
		}
	default:
		status := mediaStatus(response.StatusCode)
		failure := transferHTTPFailure("media", response.StatusCode, status.Error())
		failure.cause = status // Preserve URL refresh and bounded retry decisions.
		return failure
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && !strings.EqualFold(encoding, "identity") {
		return errors.New("媒体服务器返回了不支持的压缩格式")
	}
	if strings.HasPrefix(strings.ToLower(response.Header.Get("Content-Type")), "text/html") {
		return errors.New("媒体服务器返回了网页，请重新解析分集")
	}
	// Publish lengths from both DASH headers before waiting for either body.
	if current.Total > 0 && (offset > 0 || previous.Total == 0) {
		report(offset, current.Total)
	}
	// An empty fallback response must not truncate a usable partial file.
	idle := time.AfterFunc(30*time.Second, cancel)
	defer idle.Stop()
	body := bufio.NewReader(&mediaReader{ctx: requestCtx, body: response.Body, limit: &s.limit, idle: idle})
	if _, err := body.Peek(1); err != nil {
		if ctx.Err() == nil && requestCtx.Err() != nil {
			return context.DeadlineExceeded
		}
		if errors.Is(err, io.EOF) {
			return fmt.Errorf("媒体响应为空: %w", io.ErrUnexpectedEOF)
		}
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	file, err := os.OpenFile(destination, flags, 0o600)
	if err != nil {
		return err
	}
	if err := writeJSON(checkpoint, current); err != nil {
		file.Close()
		return err
	}
	report(offset, current.Total)
	count, copyErr := io.Copy(file, &reportReader{source: body, report: func(n int64) {
		report(offset+n, current.Total)
	}})
	if ctx.Err() == nil && requestCtx.Err() != nil {
		copyErr = fmt.Errorf("媒体连接长时间没有收到数据: %w", context.DeadlineExceeded)
	}
	if err := errors.Join(copyErr, file.Sync(), file.Close()); err != nil {
		return err
	}
	if offset+count == 0 || (current.Total >= 0 && offset+count != current.Total) {
		return fmt.Errorf("收到的媒体文件长度不完整: %w", io.ErrUnexpectedEOF)
	}
	info, err := os.Stat(destination)
	if err != nil {
		return err
	}
	current.Total, current.Finished, current.WriteTime = info.Size(), true, info.ModTime().UnixNano()
	report(current.Total, current.Total)
	return writeJSON(checkpoint, current)
}

func (s *Service) mediaResponse(ctx context.Context, address string, offset int64, validator string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", DefaultUserAgent)
	req.Header.Set("Referer", referer)
	req.Header.Set("Accept-Encoding", "identity")
	if offset > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
		req.Header.Set("If-Range", validator)
	}
	response, err := s.media.Do(req)
	var requestError *url.Error
	if errors.As(err, &requestError) {
		return nil, connectionFailure("media", requestError.Err.Error(), requestError.Err)
	}
	return response, err
}

func strongETag(tag string) string {
	if strings.HasPrefix(tag, `"`) && strings.HasSuffix(tag, `"`) {
		return tag
	}
	return ""
}

func matchesRange(response *http.Response, offset int64, state transferCheckpoint) bool {
	if response.StatusCode != http.StatusPartialContent {
		return false
	}
	expected := fmt.Sprintf("bytes %d-%d/%d", offset, state.Total-1, state.Total)
	if response.Header.Get("Content-Range") != expected || (response.ContentLength >= 0 && response.ContentLength != state.Total-offset) {
		return false
	}
	if state.ETag != "" {
		return response.Header.Get("ETag") == state.ETag
	}
	return state.Modified != "" && response.Header.Get("Last-Modified") == state.Modified
}

func readJSON(path string, value any) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(data, value)
}

func writeJSON(path string, value any) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".checkpoint-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if err := errors.Join(json.NewEncoder(file).Encode(value), file.Sync(), file.Close()); err != nil {
		return err
	}
	return os.Rename(file.Name(), path)
}

func numberedName(name, extension string, number int) string {
	if number > 1 {
		name += " (" + strconv.Itoa(number) + ")"
	}
	return name + extension
}
