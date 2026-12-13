# Hot Load for Go

Use a current Go release. The source targets Go 1.21, but the stock Go 1.21.13 linker produced binaries that failed to launch on macOS 27.2. Go 1.27.5 passed on that Mac and is pinned in CI. This module uses the standard library and Hot Load's [local protocol](../../Docs/Protocol.md). The Mac app already understands these signals. No new helper, network listener or administrator permission is needed.

From your own module, run `go get github.com/dgruhin-hrizn/Hot-Load/Adapters/Go@main`. Commit the resolved version in go.mod. Import it as `hotload "github.com/dgruhin-hrizn/Hot-Load/Adapters/Go"`.

In Hot Load, add a workload for each independent worker and copy its app ID. Use that ID in place of the examples below. Add a cooperating background worker to see it yield during requests.

## I call an inference server

Give your inference code a dedicated client. This works with a server that you cannot change. The wrapper holds a local request lock during the HTTP exchange. It passes through the original request and streamed bytes. The SDK stores no URLs, headers or text.

```go
client := &http.Client{
    Transport: hotload.Transport{ID: "chat"},
    Timeout: 5 * time.Minute,
}
resp, err := client.Do(req)
if err != nil { return err }
defer resp.Body.Close()
_, err = io.Copy(dst, resp.Body)
return err
```

Default matches are POSTs to /api/chat, /api/generate, /completion, /v1/chat/completions, /v1/completions and /v1/responses. Set Base to keep your existing transport. Supply Match for custom routes or host restrictions. The default checks the path on any host using this client. Keep the request context alive while streaming. Always close the response body. Demand ends on EOF, error, close or cancellation. A queued request can signal priority before generation starts.

## I own the server

Wrap only generation routes. This preserves the original response writer and its streaming interfaces.

```go
mux.Handle("/api/chat", hotload.Observe("chat", "", chatHandler))
```

Use either client or server observation. Each concurrent request holds its own lock until completion. The dashboard should show **Priority requested**. This can make other participating workloads yield. It cannot limit stock Ollama's GPU submissions.

## I own the compute loop

For actual pacing, begin a lease when work starts and close it as soon as the queue drains. Call Batch on a serial worker. Include the GPU completion barrier in the callback. Use hotload.CPU for a separate CPU phase.

```go
worker, err := hotload.Begin("render", hotload.GPU, "")
if err != nil { log.Printf("Hot Load unavailable, continuing unrestricted") }
defer worker.Close()
for _, chunk := range chunks {
    started := time.Now()
    err := worker.Batch(ctx, func(ctx context.Context) error {
        return submitAndWait(ctx, chunk)
    })
    if err != nil { return err }
    worker.ReportStep(time.Since(started))
}
return nil
```

A nil lease still runs the callback. Invalid, missing or stale budgets release pacing. Use ReportRate for aggregate tokens per second. Call it about twice a second. Keep work units short and handle cancellation inside the callback. Avoid stacking CPU and GPU delays for the same work.

## Verify

From this directory run `go test -race ./...` and `go vet ./...`. To include the private coordinator integration test, set HOT_LOAD_TEST_BINARY to the absolute path of the coordinator executable. The tests use temporary state and a loopback test server. They do not contact an inference engine.
