package download

import (
	"context"
	"errors"
	"time"
)

type navigationCall struct {
	done       chan struct{}
	generation uint64
	value      navigation
	err        error
}

func (s *Service) navigation(ctx context.Context) (navigation, error) {
	for {
		if err := ctx.Err(); err != nil {
			return navigation{}, err
		}
		s.navMu.Lock()
		if time.Now().Before(s.navExpires) {
			value := s.navValue
			s.navMu.Unlock()
			return value, nil
		}
		call := s.navCall
		if call == nil {
			call = &navigationCall{done: make(chan struct{}), generation: s.navGeneration}
			s.navCall = call
			go s.fetchNavigation(call)
		}
		s.navMu.Unlock()
		select {
		case <-ctx.Done():
			return navigation{}, ctx.Err()
		case <-call.done:
			s.navMu.Lock()
			current := call.generation == s.navGeneration
			s.navMu.Unlock()
			if current {
				return call.value, call.err
			}
		}
	}
}

func (s *Service) fetchNavigation(call *navigationCall) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	value, err := apiValueAt[navigation](ctx, s.api, apiBase, "/x/web-interface/nav", nil, -101)
	var notify func()
	s.navMu.Lock()
	value.generation, value.fetched = call.generation, time.Now()
	call.value, call.err = value, err
	if s.navCall == call {
		s.navCall = nil
		if s.navValue.LoggedIn && (err == nil && !value.LoggedIn || errors.Is(err, errLoginRequired)) {
			notify = s.onAccountExpired
			s.navValue = navigation{}
		}
		if _, authErr := value.access(); err == nil && authErr == nil {
			s.navValue, s.navExpires = value, time.Now().Add(time.Minute)
		}
	}
	close(call.done)
	s.navMu.Unlock()
	if notify != nil {
		notify()
	}
}

func (s *Service) resetNavigation() {
	s.navMu.Lock()
	defer s.navMu.Unlock()
	s.navGeneration++
	s.navValue = navigation{}
	s.navExpires = time.Time{}
	s.navCall = nil
}

func (s *Service) SetOnAccountExpired(fn func()) {
	s.navMu.Lock()
	defer s.navMu.Unlock()
	s.onAccountExpired = fn
}

// A late response for an older session must not sign out a newly scanned account.
func (s *Service) expireAccount(generation uint64) {
	s.navMu.Lock()
	if generation != s.navGeneration || !s.navValue.LoggedIn {
		s.navMu.Unlock()
		return
	}
	s.navGeneration++
	s.navValue.generation = s.navGeneration
	s.navCall = nil
	// Keep the public WBI keys for anonymous access until the cache expires.
	s.navValue.LoggedIn = false
	s.navValue.UID, s.navValue.Name, s.navValue.VIP = 0, "", 0
	notify := s.onAccountExpired
	s.navMu.Unlock()
	if notify != nil {
		notify()
	}
}
