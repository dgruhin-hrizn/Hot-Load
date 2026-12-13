//go:build darwin || linux

package hotload

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func held(dir string) bool {
	f, err := os.Open(filepath.Join(dir, "request-chat.lock"))
	if err != nil {
		return false
	}
	defer f.Close()
	return errors.Is(syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB), syscall.EWOULDBLOCK)
}
func TestStreamingTransport(t *testing.T) {
	dir := t.TempDir()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if held(dir) != (r.URL.Path == "/api/chat") {
			t.Error("wrong request state", r.URL.Path)
		}
		w.Write([]byte("one"))
		w.(http.Flusher).Flush()
		if r.URL.Path == "/api/chat" && r.URL.RawQuery == "block" {
			select {
			case <-r.Context().Done():
			case <-time.After(3 * time.Second):
				t.Error("stream did not cancel")
			}
			return
		}
		w.Write([]byte("two"))
	}))
	defer srv.Close()
	c := &http.Client{Transport: Transport{ID: "chat", Directory: dir}, Timeout: 5 * time.Second}
	defer c.CloseIdleConnections()
	for _, path := range []string{"/api/tags", "/api/chat"} {
		resp, err := c.Post(srv.URL+path, "application/json", nil)
		if err != nil {
			t.Fatal(err)
		}
		if held(dir) != (path == "/api/chat") {
			t.Fatal("lease ended before body")
		}
		data, err := io.ReadAll(resp.Body)
		if string(data) != "onetwo" || err != nil || held(dir) {
			t.Fatal("body or end-of-stream")
		}
		resp.Body.Close()
	}
	for _, cancelFirst := range []bool{true, false} {
		ctx, cancel := context.WithCancel(context.Background())
		req, err := http.NewRequestWithContext(ctx, "POST", srv.URL+"/api/chat?block", nil)
		if err != nil {
			cancel()
			t.Fatal(err)
		}
		resp, err := c.Do(req)
		if err != nil {
			cancel()
			t.Fatal(err)
		}
		if cancelFirst {
			cancel()
		} else {
			resp.Body.Close()
		}
		deadline := time.Now().Add(time.Second)
		for held(dir) && time.Now().Before(deadline) {
			time.Sleep(time.Millisecond)
		}
		if held(dir) {
			t.Error("stuck lease")
		}
		cancel()
		resp.Body.Close()
	}
}

type failedRoundTrip struct{}

func (failedRoundTrip) RoundTrip(*http.Request) (*http.Response, error) {
	return nil, errors.New("offline")
}
func TestTransportFailure(t *testing.T) {
	dir := t.TempDir()
	tr := Transport{ID: "chat", Directory: dir, Base: failedRoundTrip{}}
	req := httptest.NewRequest("POST", "/v1/chat/completions", nil)
	if _, err := tr.RoundTrip(req); err == nil || held(dir) {
		t.Fatal("expected error and release")
	}
}
