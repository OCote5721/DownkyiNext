package download

import (
	"errors"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
	"time"
)

type Network struct {
	SpeedKiB  int    `json:"speedKiB"`
	UserAgent string `json:"userAgent"`
	ProxyURL  string `json:"proxyURL"`
}

type transportSettings struct {
	transport *http.Transport
	userAgent string
	proxyURL  string
}

type networkTransport struct {
	settings atomic.Pointer[transportSettings]
}

func (n *networkTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	settings := n.settings.Load()
	if settings.userAgent != "" {
		request = request.Clone(request.Context())
		request.Header.Set("User-Agent", settings.userAgent)
	}
	return settings.transport.RoundTrip(request)
}

func (network Network) Validate() error {
	if network.SpeedKiB < 0 || network.SpeedKiB > 1048576 {
		return errors.New("内建下载器限速应为 0 到 1048576 KiB/s")
	}
	if strings.ContainsAny(network.UserAgent, "\r\n") {
		return errors.New("User-Agent 不能包含换行")
	}
	if network.ProxyURL != "" {
		u, err := url.Parse(network.ProxyURL)
		if err != nil || u.User != nil || u.Hostname() == "" || (u.Scheme != "http" && u.Scheme != "https" && u.Scheme != "socks5") {
			return errors.New("HTTP 代理请输入 http、https 或 socks5 地址")
		}
	}
	return nil
}

func (s *Service) ConfigureNetwork(network Network) {
	if s.network == nil || network.Validate() != nil {
		return
	}
	s.setMediaLimit(network.SpeedKiB)
	network.UserAgent = strings.TrimSpace(network.UserAgent)
	if current := s.network.settings.Load(); current != nil && current.userAgent == network.UserAgent && current.proxyURL == network.ProxyURL {
		return
	}
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.ResponseHeaderTimeout = 20 * time.Second
	if network.ProxyURL != "" {
		proxy, _ := url.Parse(network.ProxyURL)
		transport.Proxy = http.ProxyURL(proxy)
	}
	old := s.network.settings.Swap(&transportSettings{transport: transport, userAgent: network.UserAgent, proxyURL: network.ProxyURL})
	if old != nil {
		old.transport.CloseIdleConnections()
	}
	s.resetNavigation()
}

func (s *Service) resolvedUserAgent() string {
	if s.network != nil {
		if custom := s.network.settings.Load().userAgent; custom != "" {
			return custom
		}
	}
	return DefaultUserAgent
}
