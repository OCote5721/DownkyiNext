package download

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"strings"
)

// FailureInfo is the allowlist shared by diagnostics and Wails' Error.cause.
// Never include request URLs, server messages, account details or vouchers.
type FailureInfo struct {
	Failure    string        `json:"failure,omitempty"`
	Source     string        `json:"source,omitempty"`
	HTTPStatus int           `json:"httpStatus,omitempty"`
	APICode    *int          `json:"apiCode,omitempty"`
	Streams    *StreamCounts `json:"streams,omitempty"`
}

type StreamCounts struct {
	Video    int `json:"video"`
	Audio    int `json:"audio"`
	Segments int `json:"segments"`
}

type requestFailure struct {
	FailureInfo
	message string
	cause   error
}

func (e *requestFailure) Error() string { return e.message }
func (e *requestFailure) Unwrap() error { return e.cause }

func FailureDetails(err error) FailureInfo {
	var e *requestFailure
	if errors.As(err, &e) {
		return e.FailureInfo
	}
	return FailureInfo{}
}

func responseFailure(kind, message string, status int, code *int) *requestFailure {
	return &requestFailure{FailureInfo: FailureInfo{Failure: kind, HTTPStatus: status, APICode: code}, message: message}
}

func apiFailure(kind, message string, code int) *requestFailure {
	return responseFailure(kind, message, http.StatusOK, &code)
}

var errLoginRequired = apiFailure("login-required", "请重新扫码登录 B 站账号", -101)

const requestLimited = "B 站限制了当前请求，请稍后重试"
const invalidResponse = "B 站返回的数据异常，请稍后重试"

func isRequestTimeout(err error) bool {
	var network net.Error
	return errors.Is(err, context.DeadlineExceeded) || errors.As(err, &network) && network.Timeout()
}

func transportFailure(err error, status int) error {
	if errors.Is(err, context.Canceled) {
		return context.Canceled
	}
	var network net.Error
	failure := responseFailure("network", "无法连接 B 站，请检查网络连接", status, nil)
	if isRequestTimeout(err) {
		failure = responseFailure("timeout", "请求 B 站超时，请检查网络连接", status, nil)
	} else if status != 0 && !errors.As(err, &network) {
		failure = responseFailure("invalid-response", invalidResponse, status, nil)
	}
	failure.cause = err
	return failure
}

// Transfer endpoints and local RPC servers do not share the Bili API's
// verification semantics. Only pass fixed source names, never a URL.
func transferHTTPFailure(source string, status int, message string) *requestFailure {
	kind := "http"
	if status == http.StatusRequestTimeout || status == http.StatusGatewayTimeout {
		kind = "timeout"
	}
	return &requestFailure{FailureInfo: FailureInfo{Source: source, Failure: kind, HTTPStatus: status}, message: message}
}

func connectionFailure(source, message string, err error) error {
	if errors.Is(err, context.Canceled) {
		return context.Canceled
	}
	kind := "network"
	if isRequestTimeout(err) {
		kind = "timeout"
	}
	return &requestFailure{FailureInfo: FailureInfo{Source: source, Failure: kind}, message: message, cause: err}
}

func httpFailure(status int) error {
	switch status {
	case http.StatusPreconditionFailed, http.StatusTooManyRequests:
		return responseFailure("risk-control", requestLimited, status, nil)
	case http.StatusRequestTimeout, http.StatusGatewayTimeout:
		return responseFailure("timeout", "请求 B 站超时，请稍后重试", status, nil)
	default:
		return responseFailure("http", fmt.Sprintf("B 站返回 HTTP %d，请稍后重试", status), status, nil)
	}
}

// A challenge may arrive with code 0 in place of an otherwise valid payload.
func hasVoucher(raw json.RawMessage) bool {
	if !bytes.Contains(raw, []byte(`"v_voucher"`)) {
		return false
	}
	var marker struct {
		Voucher string `json:"v_voucher"`
	}
	return json.Unmarshal(raw, &marker) == nil && strings.TrimSpace(marker.Voucher) != ""
}

func apiCodeFailure(code int, message string) error {
	switch code {
	case -101:
		return errLoginRequired
	case -352, -412, -509:
		return apiFailure("risk-control", requestLimited, code)
	case -403, -10403:
		return apiFailure("access-denied", "当前无法访问该内容，请在 B 站确认观看权限", code)
	}
	lower := strings.ToLower(message)
	for _, word := range []string{"wbi", "w_rid", "wts", "签名"} {
		if strings.Contains(lower, word) {
			return apiFailure("signature", "B 站请求签名失效，请重新解析", code)
		}
	}
	return apiFailure("api", fmt.Sprintf("B 站返回 %d · %s", code, message), code)
}

func (p playback) streamFailure(kind, message string) error {
	e := apiFailure(kind, message, 0)
	e.Streams = &StreamCounts{Video: len(p.DASH.Video), Audio: len(p.audioTracks()), Segments: len(p.Segments)}
	return e
}

// Called only after selection failed. Account limits are independent of user preferences.
func (p playback) unavailableVideo() error {
	if len(p.DASH.Video) == 0 && len(p.Segments) == 0 {
		return p.streamFailure("no-video", "B 站未返回视频流，请稍后重试")
	}
	restricted := false
	for _, v := range p.DASH.Video {
		if v.Quality <= 0 || len(v.addresses()) == 0 {
			continue
		}
		if p.allowsVideo(v.Quality) {
			return p.streamFailure("track-unavailable", "选定的视频流不可用，请重新解析分集")
		}
		restricted = true
	}
	if len(p.Segments) > 0 {
		if p.Quality == 0 || p.allowsVideo(p.Quality) {
			return p.streamFailure("track-unavailable", "选定的视频流不可用，请重新解析分集")
		}
		restricted = restricted || p.Quality > 0
	}
	if restricted {
		return p.streamFailure("quality-restricted", "返回的画质均超出当前权限，请确认登录状态和观看权限")
	}
	return p.streamFailure("invalid-stream", "B 站返回的视频流信息不完整，请重新解析分集")
}
