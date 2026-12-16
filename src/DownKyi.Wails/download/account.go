package download

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"
)

const passport = "https://passport.bilibili.com"

var cookieNames = []string{"SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid"}
var sessionURL = &url.URL{Scheme: "https", Host: "api.bilibili.com", Path: "/"}

type SessionCookie struct {
	Name    string    `json:"name"`
	Value   string    `json:"value"`
	Expires time.Time `json:"expires"`
}

type Account struct {
	LoggedIn bool   `json:"loggedIn"`
	UID      int64  `json:"uid"`
	Name     string `json:"name"`
}

type LoginCode struct {
	URL string `json:"url"`
	Key string `json:"qrcode_key"`
}

type LoginState struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
	URL     string `json:"url,omitempty"`
}

func (s *Service) Account(ctx context.Context) (Account, error) {
	if !hasSession(s.api.Jar.Cookies(sessionURL)) {
		return Account{}, nil
	}
	nav, err := s.navigation(ctx)
	if errors.Is(err, errLoginRequired) || err == nil && !nav.LoggedIn {
		return Account{}, nil
	}
	return Account{LoggedIn: nav.LoggedIn, UID: nav.UID, Name: nav.Name}, err
}

func (s *Service) StartLogin(ctx context.Context) (LoginCode, error) {
	code, err := apiValueAt[LoginCode](ctx, s.api, passport, "/x/passport-login/web/qrcode/generate", nil, 0)
	if err != nil {
		return LoginCode{}, err
	}
	if code.Key == "" || !validAccountURL(code.URL) {
		return LoginCode{}, errors.New("B 站返回的登录二维码无效")
	}
	return code, nil
}

func (s *Service) PollLogin(ctx context.Context, key, profile string) (LoginState, error) {
	s.sessionMu.Lock()
	defer s.sessionMu.Unlock()
	jar, _ := cookiejar.New(nil)
	client := &http.Client{Jar: jar, Timeout: s.api.Timeout, Transport: s.api.Transport, CheckRedirect: s.api.CheckRedirect}
	state, err := apiValueAt[LoginState](ctx, client, passport, "/x/passport-login/web/qrcode/poll", url.Values{"qrcode_key": {key}}, 0)
	if err != nil || state.Code != 0 {
		state.URL = ""
		return state, err
	}
	var cookies []SessionCookie
	if validAccountURL(state.URL) {
		callback, _ := url.Parse(state.URL)
		values := callback.Query()
		expiry := time.Time{}
		if seconds, err := strconv.ParseInt(values.Get("Expires"), 10, 64); err == nil && seconds > 0 && seconds < 253402300799 {
			if seconds < 1_000_000_000 {
				seconds += time.Now().Unix()
			}
			expiry = time.Unix(seconds, 0)
		}
		for _, name := range cookieNames {
			if value := values.Get(name); value != "" {
				cookies = append(cookies, SessionCookie{name, value, expiry})
			}
		}
	}
	if !slices.ContainsFunc(cookies, func(c SessionCookie) bool { return c.Name == "SESSDATA" }) {
		for _, cookie := range jar.Cookies(sessionURL) {
			if slices.Contains(cookieNames, cookie.Name) {
				cookies = append(cookies, SessionCookie{cookie.Name, cookie.Value, cookie.Expires})
			}
		}
	}
	if !slices.ContainsFunc(cookies, func(c SessionCookie) bool { return c.Name == "SESSDATA" && c.Value != "" }) {
		return LoginState{}, errors.New("扫码成功，但 B 站没有返回登录会话")
	}
	if err := s.saveSession(profile, cookies); err != nil {
		return LoginState{}, err
	}
	state.URL = ""
	return state, nil
}

func (s *Service) loadCookies(cookies []SessionCookie) {
	var session []*http.Cookie
	for _, name := range cookieNames {
		session = append(session, &http.Cookie{Name: name, Domain: ".bilibili.com", Path: "/", MaxAge: -1})
	}
	s.api.Jar.SetCookies(sessionURL, session)
	session = nil
	for _, cookie := range cookies {
		if slices.Contains(cookieNames, cookie.Name) && cookie.Value != "" {
			session = append(session, &http.Cookie{Name: cookie.Name, Value: strings.ReplaceAll(cookie.Value, ",", "%2C"), Domain: ".bilibili.com", Path: "/", Expires: cookie.Expires, Secure: true})
		}
	}
	s.api.Jar.SetCookies(sessionURL, session)
	s.resetNavigation()
}

func sessionPath(profile string) string { return filepath.Join(profile, "session.dat") }

func (s *Service) LoadSession(profile string) error {
	data, err := os.ReadFile(sessionPath(profile))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	data, err = unprotect(data)
	if err != nil {
		return err
	}
	var cookies []SessionCookie
	if err := json.Unmarshal(data, &cookies); err != nil {
		return err
	}
	s.loadCookies(cookies)
	return nil
}

func (s *Service) saveSession(profile string, cookies []SessionCookie) error {
	data, err := json.Marshal(cookies)
	if err != nil {
		return err
	}
	data, err = protect(data)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(profile, 0o700); err != nil {
		return err
	}
	file, err := os.CreateTemp(profile, ".session-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err := file.Write(data); err != nil {
		file.Close()
		return err
	}
	if err := errors.Join(file.Sync(), file.Close()); err != nil {
		return err
	}
	if err := os.Rename(file.Name(), sessionPath(profile)); err != nil {
		return err
	}
	s.loadCookies(cookies)
	return nil
}

func (s *Service) Logout(profile string) error {
	s.sessionMu.Lock()
	defer s.sessionMu.Unlock()
	if err := os.Remove(sessionPath(profile)); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	s.loadCookies(nil)
	return nil
}

func validAccountURL(value string) bool {
	u, err := url.Parse(value)
	return err == nil && u.Scheme == "https" && u.User == nil && biliHost(u.Hostname())
}

func hasSession(cookies []*http.Cookie) bool {
	return slices.ContainsFunc(cookies, func(c *http.Cookie) bool { return c.Name == "SESSDATA" && c.Value != "" })
}

// ImportSession copies credentials from the native profile into the Wails
// account store only when the Wails profile has no saved session.
func (s *Service) ImportSession(directory, profile, platform string) (bool, error) {
	s.sessionMu.Lock()
	defer s.sessionMu.Unlock()
	if _, err := os.Stat(sessionPath(profile)); err == nil {
		return false, nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return false, err
	}
	path := filepath.Join(directory, "Account", "session.json")
	if platform == "windows" {
		path = filepath.Join(directory, "account.dat")
	}
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if platform == "windows" {
		data, err = unprotect(data)
		if err != nil {
			return false, errors.New("旧登录会话需要在原 Windows 用户下导入")
		}
	}
	var old []struct {
		Name    string
		Value   string
		Domain  string
		Expires json.RawMessage
	}
	if err := json.Unmarshal(data, &old); err != nil {
		return false, errors.New("无法读取旧版登录会话")
	}
	var cookies []SessionCookie
	for _, cookie := range old {
		if !slices.Contains(cookieNames, cookie.Name) || cookie.Value == "" || cookie.Domain != "" && !biliHost(strings.TrimPrefix(cookie.Domain, ".")) {
			continue
		}
		var expiry time.Time
		if len(cookie.Expires) > 0 && string(cookie.Expires) != "null" {
			if json.Unmarshal(cookie.Expires, &expiry) != nil {
				var seconds float64
				if json.Unmarshal(cookie.Expires, &seconds) != nil {
					continue
				}
				expiry = time.Unix(978307200+int64(seconds), 0)
			}
		}
		if !expiry.IsZero() && expiry.Before(time.Now()) {
			continue
		}
		cookies = append(cookies, SessionCookie{Name: cookie.Name, Value: cookie.Value, Expires: expiry})
	}
	if !slices.ContainsFunc(cookies, func(cookie SessionCookie) bool { return cookie.Name == "SESSDATA" }) {
		return false, nil
	}
	return true, s.saveSession(profile, cookies)
}

func EncodeRPCSecret(value string) (string, error) {
	if value == "" {
		return "", nil
	}
	data, err := protect([]byte(value))
	if err != nil {
		return "", err
	}
	return "protected:" + base64.StdEncoding.EncodeToString(data), nil
}

func DecodeRPCSecret(value string) (string, error) {
	encoded, ok := strings.CutPrefix(value, "protected:")
	if !ok {
		return value, nil
	}
	data, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return "", err
	}
	decoded, err := unprotect(data)
	return string(decoded), err
}
