package download

import (
	"bytes"
	"context"
	"errors"
	"io"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

func TestSharedMediaLimit(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s := New()
		s.ConfigureNetwork(Network{SpeedKiB: 4})
		start := time.Now()
		var wg sync.WaitGroup
		for i := range 4 {
			wg.Go(func() {
				ctx, cancel := context.WithCancel(t.Context())
				defer cancel()
				idle := time.AfterFunc(30*time.Second, cancel)
				defer idle.Stop()
				data := bytes.Repeat([]byte{byte(i)}, 1024)
				r := &mediaReader{ctx, bytes.NewReader(data), &s.limit, idle}
				got, err := io.ReadAll(r)
				if err != nil || !bytes.Equal(got, data) {
					t.Errorf("reader %d: %v, bytes %d", i, err, len(got))
				}
			})
		}
		wg.Wait()
		if elapsed := time.Since(start); elapsed < 999*time.Millisecond || elapsed > 1001*time.Millisecond {
			t.Fatalf("4 x 1 KiB @ 4 KiB/s took %v", elapsed)
		}
	})
}

func TestLimitChangeAndCancel(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s := New()
		s.ConfigureNetwork(Network{SpeedKiB: 1})
		original := s.limit.Load()
		done := make(chan error, 2)
		go func() { done <- original.wait(t.Context(), 1024) }()
		synctest.Wait()
		ctx, cancel := context.WithCancel(t.Context())
		go func() { done <- original.wait(ctx, 1024) }()
		synctest.Wait()
		cancel()
		if err := <-done; !errors.Is(err, context.Canceled) {
			t.Fatal(err)
		}
		s.ConfigureNetwork(Network{SpeedKiB: 1, UserAgent: "test"})
		if s.limit.Load() != original {
			t.Fatal("unrelated preference reset the clock")
		}
		start := time.Now()
		s.ConfigureNetwork(Network{SpeedKiB: 2})
		if err := <-done; err != nil || time.Since(start) != 0 {
			t.Fatal("rate change did not wake current reader", err)
		}
		if err := s.limit.Load().wait(t.Context(), 1024); err != nil || time.Since(start) != 500*time.Millisecond {
			t.Fatal("new rate not applied", err)
		}
		s.ConfigureNetwork(Network{})
		if s.limit.Load() != nil {
			t.Fatal("zero should disable pacing")
		}
	})
	for _, bad := range []int{-1, 1048577} {
		if (Network{SpeedKiB: bad}).Validate() == nil {
			t.Fatalf("accepted rate %d", bad)
		}
	}
}
