# Connect a workload

Use a single workload ID across observers and clients for the same work. A connected lease, a relay and a server metric all count once when their IDs agree. If you run multiple servers, register distinct IDs and ports. Select **Keep at full speed** for an interactive client whose own pacing would be counterproductive.

## Local servers

Open **Workloads → Add workload → Local AI server…**. Adding a server enables checks on its listed loopback port. The library switch checks additional registry entries for this visit only. Names and default ports are suggestions. Add an entry before changing the port in its row menu. A generic OpenAI-compatible server can answer `/v1/models` without identifying the underlying product.

- **llama.cpp** supports live observation through [server metrics](https://github.com/ggml-org/llama.cpp/tree/master/tools/server). Enable `--metrics` on a trusted local server. The coordinator reads `llamacpp:requests_processing`. It does not fetch slots, prompts or generated text.
- **Strata** uses `/metrics/prometheus`. Both its Strata markers and the active-request gauge must be present. llama.cpp and Strata often default to port 8080. Give simultaneous servers distinct ports.
- **vLLM** uses `/metrics`. The coordinator reads `vllm:num_requests_running` and differences of `vllm:generation_tokens_total`. Rates are aggregate estimates. When a counter resets, labels change, or a series appears or disappears, Hot Load keeps showing request activity and waits for a fresh measurement window before reporting tokens/sec. Delayed counters can produce uneven samples. Confirm that your Metal backend exposes these metrics.
- **Ollama** can be detected via `/api/version`. Resident models do not imply a running request. For activity use the relay.
- **LM Studio** can be detected via `/api/v0/models`. Run `python3 Adapters/lms_watch.py` alongside a trusted local [lms CLI](https://lmstudio.ai/docs/cli/local-models/ps) supporting `ps --json` with [processing status](https://github.com/lmstudio-ai/lmstudio-js/blob/main/packages/lms-shared-types/src/ModelProcessingStatus.ts). The watcher samples approximately once a second. A missing or incompatible CLI releases demand. The relay is an alternative.

Authentication, disabled metrics and short tasks can prevent detection. The general probes send no credentials. Stop watching a server by removing its entry and closing the library.

## Streaming relay

Run one relay per upstream with a distinct listening port. For example, to observe Ollama requests use

```sh
python3 Adapters/relay.py ollama --listen 19770 --upstream 11434
```

Point the calling client at `http://127.0.0.1:19770` and keep the path it used before. The relay observes the HTTP request lifetime, which includes queueing and server work. It preserves response streaming and releases its demand lease when forwarding ends. Direct calls bypass it. No app's settings are rewritten.

The relay accepts native local clients on loopback. It rejects browser-origin requests, redirects, management routes, chunked uploads and bodies over 64 MiB. Request bodies are buffered in memory. Responses stream through without generation parsing. The upstream timeout is 300 seconds per blocking socket operation. This is an optional convenience adapter for a trusted Mac. It is unsuitable as a network gateway or an authorization boundary.

Use the same pattern for Jan or MLX-LM with OpenAI-compatible routes, whisper.cpp `/inference`, and Draw Things with a compatible local `/sdapi/v1/txt2img` or `/sdapi/v1/img2img` endpoint. See [the allowlist](../Adapters/relay.py). A second option for command-line tools is `python3 Adapters/gpucoord.py whisper -- whisper-cli ...`. Desktop-only workflows can use frontmost or open-app observation.

## MLX-LM

Use `Adapters` on your Python path and import `paced_stream` from `mlx_stream` in place of `mlx_lm.stream_generate`. It passes through the normal arguments and generation responses. The default ID is `mlx-lm`. Close the iterator when cancelling. Only calls through this wrapper participate. It does not alter the installed server. The wrapper groups very short steps before synchronizing.

## Native llama.cpp and Strata

Use separate, clean source checkouts. The preparation helper checks the exact source hash and inserts an optional C++17 client. It refuses unknown revisions. Review the diff before building. Neither hook runs unless you provide a valid `GPU_COORDINATOR_ID` for that process. Omit it or revert to the original build to disable pacing.

```sh
git clone https://github.com/ggml-org/llama.cpp.git llama-lab
git -C llama-lab checkout 62e9a6c5690a52758c4c0e0ae2512b3f5ddb6d1c
python3 Adapters/prepare_engine.py llama llama-lab
cmake -S llama-lab -B llama-build -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_OPENMP=OFF -DCMAKE_BUILD_TYPE=Release
cmake --build llama-build --target llama-server --parallel 4
GPU_COORDINATOR_ID=llama llama-build/bin/llama-server --host 127.0.0.1 --metrics -m /path/to/model.gguf
```

The hook groups short decode steps, drains pending work before resting and reports recent generation speed. It leaves model loading and other processes outside the gate. The reference test ran a real local GGUF. An inference-only observer needs no source change.

```sh
git clone https://github.com/Niko1221/Strata.git strata-lab
git -C strata-lab checkout 7db50583baa0cb355bcb156cd51651260c771546
python3 Adapters/prepare_engine.py strata strata-lab
cmake -S strata-lab/engine/metal -B strata-build -DCMAKE_BUILD_TYPE=Release
cmake --build strata-build --target alu_bench --parallel 4
GPU_COORDINATOR_ID=strata ./strata-build/alu_bench
```

This is a runtime smoke test. Follow upstream instructions for the full model engine. Set the same environment variable on the actual engine process using the rebuilt runtime. The adapter uses six host-side completion paths, including segmented graphs after all shared-event signals. The filler worker and unsupported paths are excluded. Validated by compiling the Metal runtime and running its ALU benchmark. Full-model Strata generation remains unverified.

## ComfyUI, oMLX and Splash

Use the [separate ComfyUI prompt plugin](https://github.com/dgruhin-hrizn/ComfyUI-oMLX-Pacing) for covered PyTorch MPS operations. A custom node that launches an external process, direct Metal compute or a different backend may bypass this hook. A standalone fallback can remain active after the app quits.

For observed oMLX generation, use the oMLX options menu. This can also cover requests routed through oMLX to Splash if the activity API reports them. The observer reads the configured local key in memory. Only enable this for a trusted local port. See [privacy and exit behavior](../PRIVACY.md).

For native oMLX, [the optional launcher](../Adapters/run_omlx.py) wraps the EngineCore burst interface in a source environment. Use `python3 Adapters/run_omlx.py serve --help` to check CLI compatibility. The synthetic tests cover the burst API. Upstream changes can invalidate it.

For [Splash](https://github.com/incoai/splash), use a clean, separate 1.7.5 or 1.8.0 source checkout. Run `python3 Adapters/prepare_splash.py /path/to/checkout`, inspect the changes and build per upstream instructions. Enable the gated runtime with `GPU_COORDINATOR_SPLASH=1`. The C++20 gate checks completion timing and schedules a deferred wake rather than blocking completion handling. The native and Splash hooks use the shared `omlx` ID. These adapters are version-specific. Do not edit a signed app bundle.

The Splash gate checks the coordinator heartbeat inside the snapshot. An old snapshot copied into place cannot renew a limit. Completed deferrals report elapsed wait time under the shared `omlx` ID at most twice per second. Idle cancellation and time past the scheduled wake are excluded. Diagnostics cannot distinguish Splash from another adapter using that same ID. Existing patched builds need a rebuild to emit this evidence.

The release tests use synthetic fixtures for oMLX, Splash, LM Studio and vLLM. Tests of the relay cover local streaming and a standalone Ollama server. Compatibility of individual third-party UI clients depends on the routes they call.

## Hot Load 1.0 dashboard

Choose Dashboard → Applications. Add the engine and test it during work. Manage lets you correct a port, copy the relay command or remove a registration without uninstalling the engine. A relay only announces demand. Check for a measured pause to verify actual cooperation.

With Adaptive selected, Automation can learn a relative goal from eight stable solo readings within fifteen minutes. Pass a consistent nonsecret engine, model, configuration and generation phase identifier as rate_context to paced_stream or context to Client.report. The Python client hashes this value. Use distinct identifiers for different runs that should not be compared. Untagged metrics remain visible. Explicit targets take precedence.

Run the bundled command with Python 3.9 or newer. Use -B to keep the signed bundle untouched.

    python3 -B "/Applications/Hot Load.app/Contents/Resources/Adapters/hotload.py" status

For a stdio MCP host, use the same executable and arguments with mcp instead of status. This exposes workload IDs and performance measurements. Add --allow-requests only for trusted hosts. A request signals one configured GPU workload for 1–60 seconds. A replacement request, timeout or host disconnect releases it. It cannot execute commands or write preferences.

## Hot Load 1.1

Start a managed relay from Applications, then copy its temporary URL into the client. Restore the previous URL before stopping or quitting. For command-line FFmpeg, Blender and HandBrakeCLI, install the CPU launcher, copy its command and append arguments for a new job. Removing a registration does not uninstall the launcher. Remove the launcher first. Mac apps, native engines and third-party plugins remain unchanged.

Fleet uses existing trusted SSH aliases, verified host keys and Python 3 on both Macs. Use Refresh capacity for a point-in-time comparison. The score adds 20 points per GPU job to the current GPU load. Lower scores rank first. This is a heuristic. The CLI skips stale, unavailable or actively limited hosts. Only supply trusted, interchangeable OpenAI-compatible endpoints with the same model. Chat sends a model ID fingerprint to the listed hosts. Each checks its local /v1/models response. Only a compatible host with fresh capacity receives the prompt. The selected host checks again before submitting once to /v1/chat/completions. Authentication headers and streaming are unsupported. Add Fleet chat in Applications on the destination to announce work to the coordinator.

    fleet="/Applications/Hot Load.app/Contents/Resources/Adapters/fleet.py"
    python3 -I -B -S "$fleet" status local my-studio
    python3 -I -B -S "$fleet" choose local my-studio
    python3 -I -B -S "$fleet" chat local:8080 my-studio:8080 < request.json
