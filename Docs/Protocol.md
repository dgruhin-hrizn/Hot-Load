# Local protocol v1

All participants run as the same macOS user. The default directory is `~/Library/Application Support/GPU Coordinator` with mode 0700. IDs match `[a-z][a-z0-9-]{0,47}`. Use one bounded submission loop per ID. Separate workers with the same ID see the same target and can collectively exceed it.

1. Hold a shared BSD flock on `client-ID.lock` while busy. Close the file on idle or cancellation. Use `request-ID.lock` for observation only and `ready-ID.lock` for installed standby state. Never unlink an active lock file. Backends without explicit job boundaries can atomically refresh `pulse-ID` with `UNIX_SECONDS 1` every 100 ms during execution. A pulse expires after 450 ms.
2. Read the atomically replaced `state.json`. A valid version is 1. Check a finite Unix timestamp with an age of 0 to 2 seconds and an integer `targets[ID]` from 1 to 100. Release limits on missing, invalid or stale data. The writer uses compact, sorted JSON for native compatibility. It checks activity every 125 ms and refreshes the heartbeat about every 650 ms.
3. The `allocations` dictionary tracks priority reservations. `targets` controls pacing. A protected app normally gets a target of 100 even when its reservation is smaller. The optional `cooling` object describes hardware readings, thermal pressure, the current scale and reduced IDs. Thermal pacing scales targets of cooperative clients only. It can include protected apps by explicit choice. Clients should always read `targets` and never apply the scale twice. Other fields are informational. The coordinator can apply a limit only if the worker actually reads it.
4. Measure completed batch time, including synchronization. For a target of P, yield approximately `elapsed × (100 − P) / P`. Check cancellation and updated targets during long waits. Keep batches short. Never block a thread needed for GPU completion or event signaling. Native gates cap each added delay at 100 ms, so very low shares may be unreachable.
5. Optionally write `rate-ID` as `UNIX_SECONDS TOKENS_PER_SECOND` via atomic replacement roughly twice a second. Report aggregate recent output speed for the ID. Samples older than two seconds are ignored. Report no request IDs, text or model names.

## Snapshot recovery

The Python and Swift clients open `state.json` as a regular file, reject symbolic links and snapshots larger than 1 MiB, and avoid waiting for a pipe writer. They release pacing if the read fails and retry on the next budget refresh. The Python status tool reports offline during that gap. Swift desktop adapters discard the previous workload mapping on idle or an invalid refresh so a later job cannot report steps against a removed app.

## CPU workers

Version 1 adds an independent shared lock named `cpu-ID.lock` and a separate `cpuTargets` dictionary with the same freshness and validation rules. Hold that lock only during busy CPU phases. GPU-only clients can ignore both. CPU-only work must never acquire the GPU lock. Overlapping pipelines may use both on separate workers. Avoid nesting CPU and GPU sleeps around one unit of work. An older coordinator has no CPU targets, so the CPU worker runs freely.

~~~python
from gpucoord import Client

with Client("encode", role="cpu") as worker:
    for chunk in chunks:
        with worker.batch():
            encode(chunk)
~~~

Swift clients can call `GPUClient("encode", cpu: true, root: directory)`, then `begin()`, `batch { ... }` and `idle()`. Run on a dedicated worker thread. Each resource has its own 1–100 priority and optional maximum in policy.json. The fields are `weight`, `cpuWeight`, `gpuMax` and `cpuMax`. Missing CPU weights inherit GPU priorities until the first edit. Off bypasses ceilings. Existing C++ and Rust integrations remain GPU-only.

## Included Mac apps

Select the app in **Workloads → Add workload → Watch installed Mac apps…**. A native app can use the Swift SDK with its own bundle identifier:

~~~swift
let gpu = GPUClient(application: .main)
let cpu = GPUClient(application: .main, cpu: true)
~~~

Hold each lease with `begin()` and `idle()` on its own worker while that resource is busy. These clients use `app-gpu-BUNDLEID.lock` and `app-cpu-BUNDLEID.lock`. The coordinator resolves the bundle identifier against the user's configured app and macOS's running-app list. Its `includedApps` snapshot field maps currently open, included bundle identifiers to policy IDs. The client looks up that policy ID in the relevant targets dictionary. A missing mapping or target releases pacing. Use a workload-ID client when publishing throughput samples.

## Client examples

[Go examples](../Adapters/Go/) cover CPU and GPU leases, cancellation, streaming requests and demand-only server middleware.

Python uses only the standard library. From a checkout with `Adapters` on the module path, wrap real work like this.

```python
from gpucoord import Client

with Client("worker") as client:
    for batch in batches:
        with client.batch(synchronize=wait_for_gpu, cancel=cancelled):
            submit(batch)
```

C++17 uses [GPUClient.hpp](../Adapters/GPUClient.hpp). The optional absolute `GPU_COORDINATOR_ROOT` override is useful in an isolated test.

```cpp
gpucoord::Client client("worker");
client.begin();
for (auto &batch : batches) {
    double start = client.now();
    submit(batch);
    if (client.budget() < 100) {
        wait_for_gpu();
        client.rest(client.now() - start);
    }
}
client.idle();
```

Swift uses [GPUClient.swift](../Adapters/GPUClient.swift) on a serial worker.

```swift
let client = GPUClient("worker")!
client.begin()
defer { client.idle() }
for batch in batches {
    client.batch(synchronize: waitForGPU) { submit(batch) }
}
```

Rust uses the [local crate](../Adapters/Rust). The lease is released on drop. Supply the root explicitly.

```rust
let mut client = gpu_coordinator_client::Client::begin("worker", root).ok();
for batch in batches {
    let start = std::time::Instant::now();
    submit_and_wait(batch);
    if let Some(c) = &mut client {
        c.rest(start.elapsed(), || false);
    }
}
```

For tests use `--serve --test-directory /absolute/temporary/directory` with SDK signals only. Use `--serve --lab /absolute/temporary/directory` for explicit loopback server probes. Both disable built-in observation of existing apps. Never point test commands at a live coordinator directory.

### Optional performance measurements in 0.6.0

A worker can atomically replace a private file alongside its lease with two ASCII numbers, Unix timestamp and positive value, separated by whitespace. Use the workload ID as the suffix. The coordinator accepts fresh samples only for an active worker on the matching resource.

| Filename prefix | Value |
| --- | --- |
| `pause-gpu-` or `pause-cpu-` | Milliseconds spent in a completed pacing wait. Valid for up to two seconds during continuous limiting on that resource. Returning to 100% or losing the worker connection clears the evidence. A new limit needs a fresh report. |
| `step-` | Wall-clock seconds for one completed render step, including any pacing. Fresh for three seconds. |
| `rate-` | Current tokens per second. Fresh for two seconds. During continuous sharing under the same policy, Adaptive adjusts each worker at most once per second and only on a newer timestamp. Send a new timestamp for each measurement even if the value stays the same. |

The Python, Swift and C++ batch clients report measured waits at most twice a second. A renderer can call Python `client.report_step(seconds)`, Swift `report(stepSeconds:)` or C++ `reportStep(seconds)` at the end of a step. Legacy clients can participate without emitting these measurements.

## Stable v1 compatibility contract

Clients must tolerate unknown snapshot fields. Required inputs for a GPU client are version, timestamp and targets. CPU clients use cpuTargets instead of targets. A missing value means no restriction. Workload identity is local to the account. Do not assume one client’s target guarantees a physical share or that the sum of final targets is 100.

A rate may optionally end with a third field of 32 hex characters identifying a comparable context. Untagged two-field samples work without learned goals. Python uses the first 32 hex digits of SHA-256 over the context string. Never reuse a context across unrelated measurements. A new tag starts a separate history. Changing the tag or switching between tagged and untagged reports clears that worker’s previous Adaptive boost, even if the token goal is unchanged. A fresh reading can start a new adjustment immediately. Other workers keep their own feedback while the group and priorities stay the same. Reference windows are in memory. The optional references and memoryLimited snapshot fields describe learned solo rates and IDs limited by pressure.

For adapter contributions, add metadata to Registry/engines.json and a test for active work, idle release and a missing coordinator. Include expiry and cancellation tests for cooperation. Run ./test.sh with the Rust toolchain installed. See [coverage](Compatibility.md) for the distinction between real engine runs and fixture coverage.
