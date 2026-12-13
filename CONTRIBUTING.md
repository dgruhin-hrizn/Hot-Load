# Contributing to Hot Load

A useful change keeps interactive work responsive while the background job continues to make progress. Measure both. A faster reply that silently stalls another job is a regression worth reporting.

Security or privacy concerns belong in a [private report](SECURITY.md). Use synthetic examples for all public submissions.

## Share a result or report a problem

[Open an issue](https://github.com/dgruhin-hrizn/Hot-Load/issues/new/choose) with a short reproduction. A small public or synthetic workload is ideal. Include what you expected, what happened and whether you could reproduce it.

| Include | Example of the detail that helps |
| --- | --- |
| Environment | Chip family, macOS version, coordinator version, engine and adapter versions |
| Workload pair | One streaming request alongside a batch of matrix multiplications |
| Configuration | Mode, priorities, protected workers, token goal and the activity signal each app used |
| Interactive result | Time to first token, long gaps between tokens and sustained tokens per second |
| Background result | Batches per second or time to finish the same amount of work |
| Recovery | Did the background target return to 100% in Auto after the request ended? |

When possible, measure each job alone, both together with Off, then both with Auto. Change one setting at a time and repeat the unpaced run at the end. Include run length and any changes in power mode or thermal conditions. The [benchmark instructions](README.md#what-the-controls-change) give a repeatable starting point.

Please leave out prompts, generated content, model files, private workflow names, tokens, local paths, machine identifiers and raw logs. For a parser bug, a minimal invented response with the same field types is usually enough.

## Run the first test without a model

Fork the repository, clone your fork and open the checkout on an Apple Silicon Mac with macOS 14 or later, Xcode command line tools and Python 3.10+. From the repository root, run the following.

```sh
./build.sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s Tests -p test_integration.py -k test_protected -v
```

This test starts a temporary coordinator and a local fake server. It checks that two active workers each reserve 50%, the protected worker receives a 100% target, and its peer receives 50%. It then releases both and checks that no demand remains. The test uses a separate settings directory. You can leave your regular coordinator running.

For the full suite run `./test.sh`. The script builds the app and tests the scheduler, SDKs, relay and recovery behavior. Cargo and rustc 1.89+ enable the Rust test. A skipped Rust test is reported explicitly.

## Find the code

| To change | Start here | Check with |
| --- | --- | --- |
| Configured shares and idle redistribution | [Policy.swift](Sources/Policy.swift) | [Allocation tests](Tests/PolicyTests.swift) |
| Rate feedback, tolerance and limits | [Scheduling.swift](Sources/Scheduling.swift) | [Feedback tests](Tests/PolicyTests.swift) |
| Activity, protected targets and the state file | [Engine.swift](Sources/Engine.swift) | [Integration tests](Tests/test_integration.py) |
| Local server detection | [Registry](Registry/engines.json) and [Discovery.swift](Sources/Discovery.swift) | [Fake server fixtures](Tests/test_integration.py) |
| Menu bar controls | [Panel.swift](Sources/Panel.swift) and [CatalogPanel.swift](Sources/CatalogPanel.swift) | [Simulated previews](Sources/main.swift) |
| Worker pacing | [Adapters](Adapters) and [the protocol](Docs/Protocol.md) | [Client tests](Tests/test_clients.py) |
| Thermal profiles, pressure and recovery | [Controller](Sources/Thermals.swift) and [sensors](Sources/Sensors.swift) | [Simulated hardware](Tests/ThermalTests.swift) |
| Optional fan helper | [Guard](Sources/FanControl.swift) and [watchdog](Helper/Session.swift) | [Handback and socket tests](Tests/ThermalTests.swift) |
| Release contents | [Packaging](Tools/package.sh) | [Bundle inventory](Tools/check_bundle.py) |

The unified app includes a helper that requires explicit authorization for each fan session. Tests use fake fan devices and local sockets. Do not run a privileged helper or change real fan settings for a contribution. Describe the effects of changes on fresh installations, retained settings, permissions, network traffic and failure recovery. Disclose significant AI assistance and explain how you verified the result.

## Connect another engine

Choose the smallest integration that gives an accurate signal.

1. **Detection** means a local service answered. If it speaks a protocol we already support, try a registry entry.
2. **Observation** means a task is active. Prefer a running-request count, request lifecycle callback or [relay](Adapters/relay.py). Test a loaded but idle model. It should reserve nothing.
3. **Cooperation** means the worker can pause at a safe point after GPU completion. Start with a [client example](Docs/Protocol.md#client-examples). Check that cancellation works, a crash releases demand and a stale coordinator releases the limit.
4. **Adaptive feedback** needs a recent rate. Document what is counted, the sample interval and what happens when the counter resets. Never estimate tokens by counting arbitrary HTTP chunks.

For example, this entry lets the coordinator recognize an OpenAI-compatible local API. It still needs a relay or client to signal actual requests.

```json
[
  {
    "id": "local-chat",
    "name": "Local Chat",
    "kind": "openai",
    "port": 12345,
    "hint": "Use the relay to observe active requests."
  }
]
```

For a local trial, add the entry to the JSON array in `adapters.json` beside `policy.json`. The gear menu opens that folder. The coordinator loads the registry at startup. To contribute an entry, add it to [engines.json](Registry/engines.json) on your branch. Use a unique [workload ID](Docs/Protocol.md). Bundled IDs win collisions. Names may contain up to 40 characters and hints up to 100.

Available kinds are `client`, `openai`, `llama`, `strata`, `studio`, `ollama` and `vllm`. A client-only entry can omit the port. The registry accepts built-in probes only. It cannot specify code, arbitrary hosts, headers, URLs or shell commands.

For a new protocol, add a bounded loopback parser and fixtures for busy, idle, unavailable, malformed and expired responses. Keep native source patches opt-in and pinned to the source hash you tested.

## Experiments worth trying

These are open questions. A small reproducible test is a useful contribution on its own.

- **Short requests.** Can an explicit request-start signal reduce the time to first token compared with periodic checks? Include the delay before the background worker actually yields.
- **Long GPU batches.** How small can a batch be before synchronization costs outweigh the latency benefit? Report the longest gap between tokens and the background throughput for each batch size.
- **Long runs.** Does performance drift after several minutes with the same priorities? Compare early and late samples alongside macOS thermal state. Keep cooling settings constant so the measurements are comparable.

## Send a pull request

Create a branch in your fork, keep the change focused and [open a pull request against main](https://github.com/dgruhin-hrizn/Hot-Load/compare). Describe the problem, the behavior before and after, and how you tested it. For an integration, list the versions tested, how to turn it off and any unsupported paths. Distinguish fixture tests from actual engine runs. Documentation fixes and anonymized benchmark reports are welcome.
