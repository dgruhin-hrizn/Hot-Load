# Changelog

## 1.4.0 · Unreleased

- Activity aligns CPU and GPU load, temperature, fans, scheduling targets, pause evidence and available performance readings across a rolling 15-minute window.
- Pin a moment, jump from a scheduling change to the nearest sample, or export a numbered report with relative times. No additional adapter setup or persistent recording is required.

## 1.3.3 · December 13, 2026

- Pacing diagnostics compare the last shared CPU or GPU target with the first uninterrupted solo sample. The report distinguishes full recovery, saved maximums, thermal limits and memory pressure.
- When a check finds no limit, it explains whether scheduling was off, only demand appeared, workers ran separately, CPU and GPU work overlapped on different resources or workers stayed unrestricted during competition. The numbered export includes the same guidance.

## 1.3.2 · December 12, 2026

- Python and Swift workers release limits on invalid snapshot files, avoid blocking on pipes and recover on the next valid refresh. Swift app integrations discard stale workload mappings.
- The Splash gate validates the snapshot heartbeat and reports completed GPU waits to Diagnostics. Cancelled waits and late wakeups do not inflate the measured pause. Existing Splash integrations need a rebuild.

## 1.3.1 · December 12, 2026

- Test one configured connection from Diagnostics, Applications or Set up sharing. See the endpoint, test time and a specific fix for transport, HTTP, API and metrics failures. Live worker status and measured pauses remain separate from server reachability.
- Changing a port, adapter or scanning scope cancels obsolete checks and clears cached demand and token counters. Stopping oMLX observation also cancels pending activity checks.
- Connection reports omit raw response bodies, credentials and network error text. No new settings or automatic probes are required.

## 1.3.0 · December 12, 2026

- One Apple Silicon download and Homebrew cask replace Standard and Fan Boost. Monitoring needs no administrator access. Manual fan sessions require an explicit start and macOS authorization. Saved fan preferences never start a session.
- Existing direct installs need a one-time [app replacement](README.md#install-or-upgrade). The unified updater verifies both executables and uses one archive for future updates.

## 1.2.2 · December 12, 2026

- Adaptive counts a token measurement only once during continuous sharing, even when the adapter reports slowly. Each worker has its own one-second adjustment interval.
- Cached engine metrics keep their original measurement time. Switching ports or engine types starts a fresh counter comparison.

## 1.2.1 · December 12, 2026

- Since 1.0.0, the setup assistant previews CPU and GPU priorities and explains adapter capabilities. Diagnostics shows whether each worker paused during each limited period.
- Adaptive can learn a relative token goal from stable solo readings for the same engine, model and phase. Performance highlights sustained drops during overlap.

- Adaptive checks GPU limits before transferring shares. A worker at its maximum can no longer inflate a different worker’s boost. Invalid rates clear the affected adjustment.
- Learning a 65th model, engine and phase combination now evicts only the least recently reported combination. The 15-minute sample expiry still applies.

## 1.1.1 · development preview

- Fleet checks the model before choosing the least busy compatible host. Only the selected host receives the prompt.
- Added live recommendations and exposed Autopilot directly in the dashboard and menu bar. Restarting a request inside the cooldown no longer carries over the previous burst.
- Performance shows watched process footprint, CPU usage and estimated CPU power. It stops sampling process counters after the dashboard closes.
- The updater now checks the full minimum OS version and verifies the result after exchange. It attempts rollback on validation failure. Standard Homebrew receipts disable automatic installation.
- Added multi-worker stress checks and a signed cross-version upgrade harness.

## 1.1.0 · development preview

- Added managed relays, removable CPU launchers, an adapter contract harness and three creative CLI registrations.
- Added opt-in Autopilot, a competition simulator, seven-day local activity summaries and signed updates on idle quit.
- Added explicit SSH capacity checks and an optional fleet chat command. Tested with a temporary server on a second Mac. Production model routing remains unverified.

## 1.0.0 · December 12, 2026

- Added local status and opt-in MCP demand, priority transfer, login support, diagnostic reports, update checks, scheduler benchmark and Standard cask.
- Documented protocol v1, tested real engines separately from simulated integrations and added reproducible server relay checks.

### Development milestones

- 0.12 added profiles, first-match automation and context-specific adaptive goals.
- 0.11 added memory and swap history, optional pressure limits and solo versus concurrent measurements.
- 0.10 introduced a resizable six-page dashboard.
- 0.9 added discovery, connection checks, relay setup and repair controls.
- 0.8 compacted the menu bar and refined pacing feedback.

## 0.7.0 · December 12, 2026

- Overview now leads with current sharing decisions, connection checks when idle, and a shortcut to the relevant workload. Latest measurements open into 15-minute charts.
- Workloads separates saved priority from the live target, adds setup instructions to app cards and groups setup under Add workload.
- Fans shows who controls cooling and puts Return to macOS at the top during an override.
- Settings previews the menu bar layout. Priority presets now live beside the CPU and GPU selector.

## 0.6.0 · December 11, 2026

- Redesigned the menu bar with fixed-width, stacked labels and readings.
- Added CPU and GPU scheduling reasons and per-resource adapter status in Workloads.
- Added a 15-minute performance view with GPU sharing markers, token rates, render step times and progress estimates. An optional read-only ComfyUI log connection works with a running server.
- Added optional completed-wait and render-step measurements to the Python, Swift and C++ clients.

## 0.5.0 · December 11, 2026

- Added Overview, Workloads and Fans tabs. Overview shows recent CPU and GPU load, GPU temperature and fan speeds, with a shortcut to fan control.
- Fan Boost can now save and apply a fixed RPM in one action. An active session shows **Return to macOS** to restore automatic control.

## 0.4.4 · December 11, 2026

- Fixed the menu bar width and placed the icon, fan readings, CPU, GPU, and temperature in fixed positions. Missing readings use a dash in the same space.
- Added a menu bar layout with CPU load, GPU load, average GPU temperature, and fan RPM together.

## 0.4.3 · December 11, 2026

- Added CPU and GPU menu bar readings, with an optional fan RPM display. The animated fan sits beside the RPM reading.

## 0.4.2 · December 11, 2026

- Renamed the app and repository to Hot Load. Keeps the macOS bundle identifier and local settings paths for compatibility.

## 0.4.1 · December 11, 2026

- Added Include Apps for normal macOS launches. Open apps enter the CPU and GPU schedules when an adapter signals work. The list shows open, closed, and live adapter status for each resource.
- Added bundle identifier support to the Swift worker SDK.

## 0.4.0 · December 11, 2026

- Set CPU and GPU priorities independently. Each active pool reclaims idle shares and redistributes headroom under per-worker maximums. Fixed policies now open in Auto. Set each desired ceiling explicitly.
- Added a CPU load history, separate worker signals, Swift and Python CPU clients, and an opt-in launcher for single-process CPU batch tools. No running apps are attached automatically.
- Added cross-resource, cap, Off and launcher recovery tests. Updated the guide, screenshots and security notes.

## 0.3.4 · December 10, 2026

- Added Fixed RPM to the optional Fan Boost edition. Save a target within the shared hardware range, then authorize a hold until stopped. The hold has its own heartbeat and safety exits. It never starts from saved preferences.
- Separated fixed speeds from timed temperature curves. The curve preview explains what it would request and why speeds can stay unchanged.
- Replaced the gear flyout with an inline Settings page and kept the menu bar stationary during interaction. The live panel, scheduler and fan watchdog continue to update.
- Made the delayed-sensor regression test independent of the CI host’s sleep scheduling. Added simulated hold, handback, range and persistence tests.
- Added an original animated menu bar fan. It follows the fastest measured RPM, respects Reduce Motion and can be paused in Settings. The animation reuses the existing sensor sample.
- Stabilized menu width and temperature, RPM, target and mode columns. Thermals now separates live readings from fan and pacing profiles, with clearer curve markers and an always-visible Stop button on either Thermals tab during boost.
- Added hover instructions for priorities, scheduling modes, local engines, temperature sources, curves and boost controls.

## 0.3.2 · December 10, 2026

- Show measured fan speeds in the menu bar in both editions. Choose a display under Gear → Menu bar. Thermals and the hover text include per-fan targets and mode when available.
- Fixed a premature Fan Boost stop on hardware that reports the old target briefly after accepting a new one. The helper waits for confirmation without repeating a boost write and reports specific reasons for stopping.
- Verified Stop and heartbeat timeout on one dual-fan M5 Ultra Mac Studio using an instrumented helper. Both fans returned to automatic mode in both short tests. [Details and limitations](Docs/Thermals.md#hardware-test).

## 0.3.1 · December 10, 2026

- Added two Developer ID signed and Apple-notarized downloads for Apple Silicon. Standard contains no privileged helper. Fan Boost includes optional fan curves and keeps manual control off at launch.
- Made Cancel the default in the fan authorization dialog and added a warning about simulation-only testing.
- Signed the helper before embedding its digest in the app. Release checks verify the publisher, secure timestamps, hardened runtime, helper digest, stapled tickets and Gatekeeper acceptance.
- Added signed download hashes to the tagged source. GitHub attests the source archive and the release checksum manifest. The signing key stays outside GitHub.

## 0.3.0 · December 10, 2026

- Added a read-only thermal dashboard, calculated GPU average, hottest channel, fan RPM and optional workload pacing profiles. Monitor is the default. Existing scheduling preferences are retained.
- Made additional engine discovery a per-visit choice. Configured local observers continue to run. A credentialed oMLX probe now requires an explicit configured port. If activity disappears, verify the server configuration or use SDK signals.
- Restricted snapshot permissions and rejected duplicate or ambiguous relay headers. Added privacy, removal and private disclosure instructions.
- Added Apple Silicon CI, a standard bundle inventory check and a tag-based build provenance workflow.
- Added a separate experimental fan-enabled source build. Direct writes require a temporary authorized session. Automatic handback has simulated test coverage only. The public app contains no fan helper.

## [0.2.0](https://github.com/dgruhin-hrizn/Hot-Load/releases/tag/v0.2.0)

- Introduced the standalone coordinator, automatic and adaptive priorities, protected clients, the local file protocol, four SDKs and optional engine adapters.
