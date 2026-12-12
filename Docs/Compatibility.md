# Hot Load 1.0.0 compatibility and test results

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
| CPU launcher | Separate CPU budgets and child rescue | Applies to opted-in workers |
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

## 1.1 development checks

The local suite passed 21 Python tests, Swift and C++ checks, and both reference adapter contracts. The CPU launcher produced the same FFmpeg file with a 50% cap and after recovery. Blender and HandBrakeCLI have launch templates only. The fleet test used SSH and a temporary loopback fixture on a second Mac. A matching request was received once and an incorrect model was rejected. This does not measure real distributed inference.

The updater test extracted both signed editions into private temporary folders, verified them, exercised a reversible filesystem exchange and rejected modified files and mismatched versions. Run ./Tools/check_updates.sh with the absolute directory of the two archives matching the checkout. This test leaves Applications alone. A production unattended upgrade is unverified.
