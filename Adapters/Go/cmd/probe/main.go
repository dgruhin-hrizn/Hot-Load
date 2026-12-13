// Probe runs synthetic work in the private directory supplied by check_adapter.py.
package main

import (
	"context"
	hotload "github.com/dgruhin-hrizn/Hot-Load/Adapters/Go"
	"log"
	"os"
	"path/filepath"
	"strconv"
	"time"
)

func main() {
	root := os.Getenv("GPU_COORDINATOR_ROOT")
	if !filepath.IsAbs(root) {
		log.Fatal("private test directory required")
	}
	l, err := hotload.Begin(os.Getenv("GPU_COORDINATOR_ID"), hotload.Resource(os.Getenv("HOT_LOAD_TEST_RESOURCE")), root)
	if err != nil {
		log.Fatal(err)
	}
	defer l.Close()
	for {
		if _, err := os.Stat(filepath.Join(root, "stop")); !os.IsNotExist(err) {
			return
		}
		pending := filepath.Join(root, "pending")
		if err = os.WriteFile(pending, []byte(strconv.Itoa(l.Budget())), 0600); err != nil {
			log.Fatal(err)
		}
		if err = os.Rename(pending, filepath.Join(root, "observed")); err != nil {
			log.Fatal(err)
		}
		if err = l.Batch(context.Background(), func(context.Context) error { time.Sleep(5 * time.Millisecond); return nil }); err != nil {
			log.Fatal(err)
		}
	}
}
