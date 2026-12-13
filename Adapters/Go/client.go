//go:build darwin || linux

// Package hotload coordinates one serial worker with Hot Load over local protocol v1.
// Use a separate lease for each active resource. Methods must run on the same
// serial worker. A context may be cancelled from another goroutine.
package hotload

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"syscall"
	"time"
)

type Resource string

const (
	GPU Resource = "gpu"
	CPU Resource = "cpu"
	// Request signals demand without claiming that the worker can yield.
	Request Resource = "request"
)

var validID = regexp.MustCompile("^[a-z][a-z0-9-]{0,47}$")

type Lease struct {
	file                 *os.File
	root, id             string
	resource             Resource
	nextRead, nextReport time.Time
	target               int
}

// Begin announces demand until Close. An empty directory selects the environment
// override, then the default macOS directory. On error callers may continue work
// with the returned nil lease, which always runs unrestricted.
func Begin(id string, resource Resource, directory string) (*Lease, error) {
	if !validID.MatchString(id) || (resource != GPU && resource != CPU && resource != Request) {
		return nil, errors.New("hotload: invalid workload or resource")
	}
	if directory == "" {
		directory = os.Getenv("GPU_COORDINATOR_ROOT")
	}
	if directory == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return nil, err
		}
		directory = filepath.Join(home, "Library", "Application Support", "GPU Coordinator")
	}
	if !filepath.IsAbs(directory) {
		return nil, errors.New("hotload: absolute directory required")
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nil, err
	}
	prefix := "client-"
	if resource == CPU {
		prefix = "cpu-"
	} else if resource == Request {
		prefix = "request-"
	}
	f, err := openRegular(filepath.Join(directory, prefix+id+".lock"), os.O_CREATE|os.O_RDWR)
	if err != nil {
		return nil, err
	}
	if err = syscall.Flock(int(f.Fd()), syscall.LOCK_SH|syscall.LOCK_NB); err != nil {
		f.Close()
		return nil, err
	}
	return &Lease{file: f, root: directory, id: id, resource: resource}, nil
}

func openRegular(path string, mode int) (*os.File, error) {
	f, err := os.OpenFile(path, mode|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0600)
	if err != nil {
		return nil, err
	}
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		f.Close()
		return nil, errors.New("hotload: expected regular file")
	}
	return f, nil
}

func (l *Lease) Close() error {
	if l == nil || l.file == nil {
		return nil
	}
	err := l.file.Close()
	l.file = nil
	return err
}

func (l *Lease) read(now time.Time) int {
	f, err := openRegular(filepath.Join(l.root, "state.json"), os.O_RDONLY)
	if err != nil {
		return 100
	}
	defer f.Close()
	const limit = 1 << 20
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil || len(data) > limit {
		return 100
	}
	var state struct {
		Version             int
		Timestamp           float64
		Targets, CPUTargets map[string]int
	}
	if json.Unmarshal(data, &state) != nil || state.Version != 1 {
		return 100
	}
	age := float64(now.UnixNano())/1e9 - state.Timestamp
	if age < 0 || age > 2 {
		return 100
	}
	p := state.Targets[l.id]
	if l.resource == CPU {
		p = state.CPUTargets[l.id]
	}
	if p < 1 || p > 100 {
		return 100
	}
	return p
}

// Budget returns the current pacing percentage. Missing or stale data releases limits.
func (l *Lease) Budget() int {
	if l == nil || l.file == nil || l.resource == Request {
		return 100
	}
	now := time.Now()
	if !now.Before(l.nextRead) {
		l.target = l.read(now)
		l.nextRead = now.Add(50 * time.Millisecond)
	}
	return l.target
}

func (l *Lease) emit(prefix string, value float64) {
	if l == nil || l.file == nil || !(value > 0) || value > 1e6 {
		return
	}
	f, err := os.CreateTemp(l.root, ".sample-")
	if err != nil {
		return
	}
	defer os.Remove(f.Name())
	_, err = fmt.Fprintf(f, "%.6f %.6f\n", float64(time.Now().UnixNano())/1e9, value)
	if f.Close() == nil && err == nil {
		_ = os.Rename(f.Name(), filepath.Join(l.root, prefix+"-"+l.id))
	}
}

// ReportRate publishes aggregate tokens per second for GPU work.
func (l *Lease) ReportRate(rate float64) {
	if l != nil && l.resource == GPU {
		l.emit("rate", rate)
	}
}

// ReportStep publishes the wall duration of a completed GPU step, including pauses.
func (l *Lease) ReportStep(d time.Duration) {
	if l != nil && l.resource == GPU {
		l.emit("step", d.Seconds())
	}
}

// Rest yields after completed work, checking for cancellation and target changes.
func (l *Lease) Rest(ctx context.Context, work time.Duration) error {
	start := time.Now()
	for work > 0 && ctx.Err() == nil {
		p := l.Budget()
		left := float64(work)*float64(100-p)/float64(p) - float64(time.Since(start))
		if left < 1 {
			break
		}
		t := time.NewTimer(time.Duration(math.Min(left, float64(25*time.Millisecond))))
		select {
		case <-ctx.Done():
			t.Stop()
			return ctx.Err()
		case <-t.C:
		}
		now := time.Now()
		if !now.Before(l.nextReport) {
			l.emit("pause-"+string(l.resource), float64(now.Sub(start))/1e6)
			l.nextReport = now.Add(500 * time.Millisecond)
		}
	}
	return ctx.Err()
}

// Batch times a synchronous unit of work, then yields. Await GPU completion
// inside work. Work must handle its own in-flight cancellation.
func (l *Lease) Batch(ctx context.Context, work func(context.Context) error) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	start := time.Now()
	if err := work(ctx); err != nil {
		return err
	}
	return l.Rest(ctx, time.Since(start))
}
