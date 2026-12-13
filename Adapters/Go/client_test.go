//go:build darwin || linux

package hotload

import (
	"context"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

func start(t *testing.T, dir, id string, r Resource) *Lease {
	t.Helper()
	l, err := Begin(id, r, dir)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	return l
}
func write(t *testing.T, dir, file string, data any) {
	t.Helper()
	b, err := json.Marshal(data)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(dir, file), b, 0600); err != nil {
		t.Fatal(err)
	}
}
func TestResources(t *testing.T) {
	dir := t.TempDir()
	cpu := start(t, dir, "job", CPU)
	gpu := start(t, dir, "job", GPU)
	req := start(t, dir, "job", Request)
	for _, tc := range []struct {
		p                     any
		offset, version, want int
	}{
		{25, 0, 1, 25}, {30, -5, 1, 100}, {35, 5, 1, 100}, {30, 0, 2, 100}, {true, 0, 1, 100}, {-1, 0, 1, 100}, {101, 0, 1, 100}, {1.5, 0, 1, 100},
	} {
		write(t, dir, "state.json", map[string]any{"version": tc.version, "timestamp": float64(time.Now().UnixNano())/1e9 + float64(tc.offset), "targets": map[string]any{"job": tc.p}, "cpuTargets": map[string]int{"job": 70}})
		gpu.nextRead = time.Time{}
		if gpu.Budget() != tc.want || req.Budget() != 100 {
			t.Fatal(tc)
		}
		if tc.want == 25 && cpu.Budget() != 70 {
			t.Fatal("wrong CPU budget")
		}
	}
	gpu.ReportRate(math.NaN())
	cpu.ReportRate(40)
	req.ReportStep(time.Second)
	for _, name := range []string{"rate-job", "step-job"} {
		if _, err := os.Stat(filepath.Join(dir, name)); !os.IsNotExist(err) {
			t.Fatal(name)
		}
	}
	gpu.ReportRate(42)
	gpu.ReportStep(2 * time.Second)
	for _, name := range []string{"rate-job", "step-job"} {
		if _, err := os.Stat(filepath.Join(dir, name)); err != nil {
			t.Fatal(err)
		}
	}
}
func TestFailureAndCancellation(t *testing.T) {
	dir := t.TempDir()
	for _, id := range []string{"../job", "Bad", "", strings.Repeat("a", 49)} {
		l, err := Begin(id, GPU, dir)
		if err == nil || l.Budget() != 100 || l.Close() != nil {
			t.Fatal(id)
		}
	}
	if err := os.Symlink("/dev/null", filepath.Join(dir, "client-job.lock")); err != nil {
		t.Fatal(err)
	}
	if _, err := Begin("job", GPU, dir); err == nil {
		t.Fatal("symlink")
	}
	l := start(t, dir, "job", CPU)
	write(t, dir, "state.json", map[string]any{"version": 1, "timestamp": float64(time.Now().UnixNano()) / 1e9, "cpuTargets": map[string]int{"job": 1}})
	ctx, cancel := context.WithTimeout(context.Background(), 40*time.Millisecond)
	defer cancel()
	startTime := time.Now()
	if err := l.Rest(ctx, time.Second); !errors.Is(err, context.DeadlineExceeded) || time.Since(startTime) > time.Second {
		t.Fatal(err)
	}
	if err := l.Batch(ctx, func(context.Context) error { t.Fatal("cancelled callback ran"); return nil }); err == nil {
		t.Fatal("expected cancellation")
	}
	l.Close()
	if l.Budget() != 100 {
		t.Fatal("stale budget after close")
	}
}
func TestObserve(t *testing.T) {
	dir := t.TempDir()
	busy := func() bool {
		f, err := os.Open(filepath.Join(dir, "request-chat.lock"))
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		return errors.Is(syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB), syscall.EWOULDBLOCK)
	}
	w := httptest.NewRecorder()
	r := httptest.NewRequest("POST", "/generate", nil)
	h := Observe("chat", dir, http.HandlerFunc(func(out http.ResponseWriter, in *http.Request) {
		if out != w || in != r || !busy() {
			t.Fatal("request lease or identity")
		}
		out.(http.Flusher).Flush()
	}))
	h.ServeHTTP(w, r)
	if busy() || !w.Flushed {
		t.Fatal("idle release or flush")
	}
	second := start(t, dir, "chat", Request)
	h.ServeHTTP(w, r)
	if !busy() {
		t.Fatal("lost overlapping request")
	}
	second.Close()
	if busy() {
		t.Fatal("leaked lease")
	}
}
func TestCoordinator(t *testing.T) {
	bin := os.Getenv("HOT_LOAD_TEST_BINARY")
	if bin == "" {
		t.Skip("set HOT_LOAD_TEST_BINARY to run isolated integration")
	}
	dir := t.TempDir()
	write(t, dir, "policy.json", map[string]any{"mode": "Auto", "apps": []map[string]any{
		{"id": "render", "source": "client", "adapter": "client", "name": "Render", "weight": 40, "cpuWeight": 70},
		{"id": "chat", "source": "client", "adapter": "client", "name": "Chat", "weight": 60, "cpuWeight": 30},
	}})
	cmd := exec.Command(bin, "--serve", "--test-directory", dir)
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { cmd.Process.Kill(); cmd.Wait() }()
	gpu := start(t, dir, "render", GPU)
	cpu := start(t, dir, "render", CPU)
	wait := func(g, c int, request bool) {
		t.Helper()
		deadline := time.Now().Add(4 * time.Second)
		for time.Now().Before(deadline) {
			b, _ := os.ReadFile(filepath.Join(dir, "state.json"))
			var state struct {
				Targets, CPUTargets map[string]int
				Status              map[string]string
			}
			if json.Unmarshal(b, &state) == nil && state.Targets["render"] == g && state.CPUTargets["render"] == c && gpu.Budget() == g && cpu.Budget() == c && (!request || state.Status["chat"] == "Priority requested") {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Fatalf("expected GPU %d CPU %d", g, c)
	}
	wait(100, 100, false)
	// Drive request activity through actual HTTP streams. Closing one request
	// must leave the other lease and independent CPU plan intact.
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("partial"))
		w.(http.Flusher).Flush()
		<-r.Context().Done()
	}))
	defer srv.Close()
	client := http.Client{Transport: Transport{ID: "chat", Directory: dir}, Timeout: 20 * time.Second}
	defer client.CloseIdleConnections()
	stream := func() *http.Response {
		t.Helper()
		resp, err := client.Post(srv.URL+"/api/chat", "application/json", nil)
		if err != nil {
			t.Fatal(err)
		}
		return resp
	}
	first := stream()
	defer first.Body.Close()
	second := stream()
	defer second.Body.Close()
	wait(40, 100, true)
	first.Body.Close()
	other := start(t, dir, "chat", CPU)
	wait(40, 70, true)
	second.Body.Close()
	wait(100, 70, false)
	other.Close()
	wait(100, 100, false)
}
