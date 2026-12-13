//go:build darwin || linux

package hotload

import (
	"context"
	"io"
	"net/http"
	"sync"
)

// Observe wraps a generation handler. Each invocation holds a request lease
// until the handler returns, including during streaming. It passes both original
// objects through unchanged and never reads the request or response body.
// Register only on generation routes. A missing coordinator must not block serving.
func Observe(id, directory string, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		lease, _ := Begin(id, Request, directory)
		defer lease.Close()
		next.ServeHTTP(w, r)
	})
}

// Transport signals demand during generation POSTs sent through a dedicated
// inference client. The optional Match function replaces the default path list.
// Configure before use. Match must be safe for concurrent calls.
type Transport struct {
	ID        string
	Directory string
	Base      http.RoundTripper
	Match     func(*http.Request) bool
}

func generation(r *http.Request) bool {
	if r.Method != http.MethodPost {
		return false
	}
	switch r.URL.Path {
	case "/api/generate", "/api/chat", "/v1/chat/completions", "/v1/completions", "/v1/responses", "/completion":
		return true
	}
	return false
}

func (t Transport) RoundTrip(r *http.Request) (*http.Response, error) {
	base := t.Base
	if base == nil {
		base = http.DefaultTransport
	}
	match := t.Match
	if match == nil {
		match = generation
	}
	if !match(r) {
		return base.RoundTrip(r)
	}
	lease, err := Begin(t.ID, Request, t.Directory)
	if err != nil {
		return base.RoundTrip(r)
	}
	release := sync.OnceFunc(func() { lease.Close() })
	stop := context.AfterFunc(r.Context(), release)
	finish := func() { stop(); release() }
	keep := false
	defer func() {
		if !keep {
			finish()
		}
	}()
	resp, err := base.RoundTrip(r)
	if err == nil && resp != nil && resp.Body != nil && resp.Body != http.NoBody && resp.StatusCode != http.StatusSwitchingProtocols && resp.ContentLength != 0 {
		resp.Body = &responseBody{ReadCloser: resp.Body, finish: finish}
		keep = true
	}
	return resp, err
}

func (t Transport) CloseIdleConnections() {
	base := t.Base
	if base == nil {
		base = http.DefaultTransport
	}
	if c, ok := base.(interface{ CloseIdleConnections() }); ok {
		c.CloseIdleConnections()
	}
}

type responseBody struct {
	io.ReadCloser
	finish func()
}

func (b *responseBody) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	if err != nil {
		b.finish()
	}
	return n, err
}
func (b *responseBody) Close() error {
	b.finish()
	return b.ReadCloser.Close()
}
