# Hot Load compatibility and test results

## 1.0.0 release

December 12, 2026 · one Apple Silicon Mac Studio. The tests used temporary state, local fixtures and dedicated engine processes. No production models, endpoints, user files or live fan overrides were required.

| Integration | Verified | Coverage limits |
| --- | --- | --- |
| llama.cpp | Patched llama-server, GGUF generation, active metrics, protected and two-sided pacing with MLX | Tiny 15M test model only |
| Strata | Built Metal runtime, ran ALU kernels at a 40% target and checked pulse and measured wait | Full model serving untested |
| MLX-LM | Generated 300+ tokens with a small random-weight model and measured pauses against a synthetic budget | No quality or production performance claims |
| Ollama | Real loopback version probe, relay, local GGUF import, streaming generation and idle release | Observation only |
| whisper.cpp | v1.8.2 server, quantized tiny English model, real multipart transcription and idle release | Short jobs can finish between 125 ms polls |
| oMLX and Splash | Synthetic burst adapter, compiled C++ gate, live coordinator and release tests | No production inference |
| ComfyUI | Separate pacing plugin test suite, step and pause telemetry | No live workflow or render timing run |
| LM Studio, Jan, vLLM/Metal, Draw Things | Fixture responses, metrics or compatible request routes | No live app runs |
| SDKs | Swift, C++, Rust and Python lease, pacing or expiration tests | Version 1 contract only |
| CPU launcher | Concurrent FFmpeg encodes, independent CPU/GPU targets and child rescue | Applies to opted-in workers |
| Agents | Stdio handshake, tool discovery, read-only access, invalid IDs, bounded demand, timeout and disconnect | Tested with a local protocol harness |
| macOS | Dashboard previews, signed app replacement, live status and unchanged policy | No login item registration, sleep cycle or cross-device testing |
| Cooling | Simulated faults and handback, read-only fan mode observations before and after upgrade | No hardware writes |
| Distribution | Both signed ZIPs unpacked, signatures, stapled tickets and Gatekeeper verified. Homebrew loaded a temporary local tap and passed a dry run. | Remote installation depends on publishing matching assets |

## Reproducing the tests

Run ./test.sh with Cargo installed. After building, these optional commands use your own executables and test files. Use the [adapter guide](Adapters.md) for the patched llama.cpp build. Use a non-sensitive PCM WAV for whisper.cpp. The harness repeats short audio to give the scheduler time to observe demand.

~~~sh
python3 -B Tools/live_relay.py ollama /path/to/ollama /path/to/tiny.gguf
python3 -B Tools/live_relay.py whisper /path/to/whisper-server /path/to/tiny.bin --wav /path/to/sample.wav
python3 -B Tools/benchmark.py /path/to/llama-server /path/to/tiny.gguf --tokens 1000
python3 -B Tools/benchmark.py /path/to/llama-server /path/to/tiny.gguf --tokens 1000 --pace-both
~~~

## Inference alongside MLX matrix multiplication

These are individual 1,000-token trials on one machine. More is better in both columns. Solo generation ranged from 1,320 to 1,351 tok/s. The background test measures completed matrices per second, not image rendering speed.

| Configuration | Tokens/s | Matrices/s |
| --- | ---: | ---: |
| Sharing off | 364.0 | 743.9 |
| Protected inference, 50% reservation | 879.1 | 369.2 |
| Protected inference, 80% reservation | 1,127.8 | 203.0 |
| Protected inference, Adaptive starting at 50% | 910.1 | 356.8 |
| Sharing off in second run | 360.1 | 744.8 |
| Both paced at 50% | 315.9 | 337.3 |
| Both paced, inference at 80% | 779.7 | 177.8 |
| Both paced, Adaptive starting at 50% | 431.3 | 310.5 |

For latency-sensitive work, try **Keep at full speed** on the interactive worker first. Pacing both sides can cause overlapping waits. Compare equivalent models, input sizes and work phases. The scheduler benchmark in Diagnostics tests transitions and tick latency only.

## CPU encoding

Run `python3 -B Tools/live_encode.py` with FFmpeg and libx264 installed. The installed signed app completed a 180-frame 720p encode in 0.71, 1.14 and 0.71 seconds at 100%, 50% and 100% CPU targets. All three files were byte-identical. The test checks for actual wait telemetry and idle release.

The local suite also runs two simultaneous FFmpeg encodes when libx264 is available. With no CPU caps, it checks that the first encoder starts at 100%, both report pauses at 25% and 75% targets, and the survivor returns to 100% without stale pause evidence. The test compares both 480-frame outputs byte for byte and checks idle release. Synthetic GPU leases hold the opposite 75% and 25% split throughout. This verifies independent scheduling decisions and CPU waits. It does not measure GPU execution or guarantee a CPU utilization percentage.

After building, run just this check with `python3 -B -m unittest discover -s Tests -p test_encode_sharing.py -v`. It uses a private coordinator, a temporary home and generated video. It skips when FFmpeg or libx264 is missing.

## 1.1 development checks

The local suite passed 21 Python tests, Swift and C++ checks, and both reference adapter contracts. The CPU launcher produced the same FFmpeg file with a 50% cap and after recovery. Later direct CLI tests verified both launch paths as described below. The fleet test used SSH and a temporary loopback fixture on a second Mac. A matching request was received once and an incorrect model was rejected. This does not measure real distributed inference.

The updater test extracted both signed editions into private temporary folders, verified them, exercised a reversible filesystem exchange and rejected modified files and mismatched versions. Run ./Tools/check_updates.sh with the absolute directory of the two archives matching the checkout. This test leaves Applications alone. A production unattended upgrade is unverified.

## 1.1.1 validation

The 1.1.0 CPU adapter ran HandBrakeCLI x264 on a generated clip (2.57 seconds unrestricted and 3.29 seconds capped at 50%). Two warmed Blender Cycles CPU renders took 1.45 and 1.42 seconds unrestricted, then 2.44 and 2.40 seconds under a 50% cap in alternating trials. Capped trials reported waits. All outputs were readable. These tests used command-line tools and direct CPU launch, not GPU encoding or GUI integration.

For 1.1.1, two separate Macs ran temporary llama.cpp b13171 servers using the same tiny 15M GGUF with different model aliases and synthetic load readings. Each host generated 16 tokens for its matching alias, including when the only compatible host ranked busier. The unknown-model request was refused. Both server logs showed one generation apiece. This checks routing behavior. It does not measure distributed throughput or imply that two servers with the same model name have equivalent weights.

A private 240-transition test exercised twelve independent IDs on CPU and GPU with Auto, Off and Adaptive policies, changes in membership, caps and return to idle. The observed 95th percentile was 133 ms and maximum was 150 ms.

A second run on the installed 1.1.1 build took 132 ms at the 95th percentile and 142 ms at most across 480 transitions. These timings start after the synthetic clients change activity and end when the private coordinator publishes the expected policy and membership. They measure scheduling responsiveness. Actual work can take longer to respond because adapters wait for an opportunity to pause.

To repeat either check, run one command from the project root. The first uses a local build. The second starts an isolated instance of the installed executable with temporary settings, leaving the running app alone.

```sh
python3 -B Tools/stress.py --cycles 240
python3 -B Tools/stress.py --app "/Applications/Hot Load.app" --cycles 480
```

In a separate check with two synthetic clients, the background GPU pacing target moved from 100% alone to 15% during the initial interactive burst and 30% during sustained activity. The interactive target remained at 100%. Switching to equal priorities produced 50% for each. The remaining client returned to 100% when its peer finished. These targets guide cooperative pacing and do not reserve physical GPU cores.

Both signed 1.1.0 editions upgraded to their corresponding 1.1.1 candidates in temporary directories. The harness checked wrong-edition refusal, retention of the previous version, downgrade rejection and a new engine heartbeat. This exercises the installer separately from the GitHub download and application quit sequence.

The process power measurement uses differences between macOS resource counters for the same process identity. Hot Load suppresses missing, reset and stale samples. A short isolated test process showed 0.0% CPU while sleeping and about one core while busy. Treat power as an operating system estimate. Work performed by helper processes is outside the displayed process.
