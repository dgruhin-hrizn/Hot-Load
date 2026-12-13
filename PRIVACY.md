# Privacy and permissions

Hot Load 1.4.0 · December 13, 2026

**No account, analytics, ads, crash uploader, cloud backend or mandatory update check.** The coordinator has no service that receives your data. A fresh installation uses local files and hardware readings. It makes no HTTP probes until you choose an integration, check the engine library or request release checks. An upgrade keeps previously configured observers. The app runs as a normal, unsandboxed macOS process.

## What crosses a boundary

| Feature | Data the coordinator can see | Destination and control |
| --- | --- | --- |
| Scheduling | IDs, labels, weights, recent activity, throughput and requested duty cycles | Files shared with other processes under your macOS account. Remove a row to stop scheduling that ID. |
| Hardware | System GPU utilization, thermal pressure, GPU temperature channels, fan speeds, minimum and maximum RPM, targets and available modes | Read locally via macOS and IOKit. The latest summary goes into the state file. The one-minute load graph lives in memory. |
| Optional CPU launcher | Direct child PID, start time, status and cumulative CPU time | Read locally for activity and recovery. The launcher passes the command to the child. Arguments may appear in shell history and process listings. The coordinator receives a workload lock, not command arguments. |
| App focus or launch | Frontmost bundle identifier and whether selected applications are running | Enabled by selecting an app in Include Apps or adding an app with a focus or launch trigger. Included app state stores the bundle identifier and workload ID while the app is open. Remove its row to stop. No screen or keystroke capture. |
| Engine checks | Status, metrics, versions and sometimes model lists in the HTTP response | HTTP GET to 127.0.0.1 on the configured port. Remove the entry to stop. The optional library switch checks additional [registry](Registry/engines.json) entries until you close the library or popover. |
| oMLX observation | Port and API key from `~/.omlx/settings.json`, activity response including model metadata and rates | After opting in, the configured key goes as a bearer token to `127.0.0.1` on the configured port at `/admin/api/activity`. Choose **Stop observing oMLX** to stop polling. Use SDK signals to avoid granting key access. |
| Older configurations | ComfyUI queue status and a local priority lock | Legacy ComfyUI rows without an adapter can check `127.0.0.1:8188/prompt`. Remove and re-add as an SDK client to stop this check. |
| Optional Python relay | Raw request bodies, prompts, media, responses and selected authentication headers in memory | Started manually. Listens only on 127.0.0.1 and forwards to one specified loopback port. Stop it with Control-C and restore the client URL. No request or body logging. |
| Optional adapters | Work inside the engine or call a local command, such as `lms ps --json` | Run only when you configure or invoke them. Review [setup and removal](Docs/Adapters.md) and each engine's own privacy behavior. |
| Clipboard | A workload ID or a relay command | Only written when you choose Copy. Clipboard managers and Universal Clipboard may retain the result. |

**Trust the local service first.** Loopback restricts the destination to this computer. It does not prove which process owns the port. A different process could impersonate an engine, receive a key or send incorrect activity information. The [probe](Sources/Engine.swift) rejects redirects and limits response bytes. The [relay](Adapters/relay.py) rejects browser-origin headers and redirects but has no client authentication. Other local users or programs may still reach it. Avoid the relay on shared or untrusted systems. Third-party engines may log or send data elsewhere.

## Connection diagnostics

Test checks the selected adapter or makes a read-only request to the configured loopback endpoint. Only opted-in oMLX observation uses the configured API key. HTTP redirects are refused. Test results stay in memory and show a fixed explanation, local endpoint, test time and HTTP status when available. They exclude raw errors, response text, headers, keys and model names. Closing Hot Load clears these results.

## What remains on disk

macOS preferences store the menu bar display and animation choices under `menuReadout` and `animateMenuFan`. No sensor history is stored there.

The coordinator creates `~/Library/Application Support/GPU Coordinator` with owner-only access. `policy.json` holds your settings, workload labels, IDs, ports and optional bundle identifiers, thermal preferences, a saved RPM and curves. Saving a speed never stores administrator authorization. `state.json` is replaced with the latest status, targets, GPU readings and rates. Lock files, the most recent rate or pulse for an ID, and an optional user-supplied `adapters.json` can remain after quit. Expiration stops scheduling effects, not storage. There is no history database. The coordinator does not save API keys, server-returned model lists, prompts or generated output. Names you type may themselves identify private work.

Hot Load does not require Accessibility, Screen Recording or Full Disk Access. The signed app includes a [fan helper](Docs/Thermals.md). Monitoring and upgrading never start it. Only choosing Apply fixed RPM or Start curve can request macOS administrator authorization. A saved target never starts a session automatically. A fixed hold can continue until stopped. Curves end within 30 minutes. A private Unix socket and staged helper are normally removed on exit. No password is collected by the app. Launch at login is opt-in. No always-on helper is installed.

## Stop and remove

1. If using the experimental build, stop boost and verify automatic fan mode first. Stop any relays, restore original client URLs and remove optional hooks or wrappers you installed separately. A separate plugin may have its own fallback policy.
2. Quit from the Settings page under the gear. Remove any login item you added and move the application to the Trash.
3. To remove the display preference after quitting, run `defaults delete local.gpucoordinator.app menuReadout` in Terminal if you changed it. Use `defaults delete local.gpucoordinator.app animateMenuFan` for the animation preference.
4. In Finder, use **Go → Go to Folder** and enter `~/Library/Application Support/GPU Coordinator`. After all clients have stopped, trash that folder to erase settings and signals. Empty the Trash if appropriate. Independently managed backups, operating system records, pasteboards and third-party engine data have their own retention.

macOS can contact Apple to validate a downloaded app’s signature and notarization. The project uses GitHub for source, releases and support. Visiting GitHub or posting information there is subject to [GitHub's privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement). Public issues are public. Share only invented examples and redacted numbers. [Report security or privacy problems privately](https://github.com/dgruhin-hrizn/Hot-Load/security/advisories/new).

Hot Load 0.6 can read a selected local ComfyUI server log for progress and pacing measurements. It starts at the end of the file and retains numeric samples in memory for up to fifteen minutes. Settings stores the file path on this Mac. Disconnecting the log stops further reads.

## Dashboard and optional agent tools

Memory history and the resident sizes of watched app processes stay in memory. The engine library checks common application and CLI paths locally. Automation saves rules in rules.json beside the policy. Tagged Python rates include a truncated hash of the supplied context. Avoid secrets in that context. A hash can be matched to known inputs.

Daily update checks are off by default. Checking now or opting in sends an HTTPS request to api.github.com for the latest release tag. GitHub sees your IP address and normal HTTP metadata. No workload data is attached. Direct installations can also opt in to verified updates on idle quit.

Activity keeps up to 15 minutes of local system readings, targets, scheduling changes, pause evidence and performance metrics in memory. It uses existing telemetry and starts no extra probes. Clear erases this timeline. The separate Performance history setting is unchanged. Export saves relative times and numbered workers without app labels, identifiers or model names. Timing patterns can identify a workload. Review the file before sharing it.

Save system counts exports counts and mode. The optional pacing check keeps a single timeline in memory until you clear it, run a new check or quit. Its text export replaces workload names and IDs with worker numbers. It includes relative timing, CPU and GPU targets, reported waits, target recovery and guidance when no limit was seen. Activity patterns may be recognizable. Priority exports also include workload IDs and scheduling preferences. Inspect files before sharing. The optional stdio agent exposes IDs, budgets and measurements to its host, which may forward them to a model provider. Only enable requests with a trusted host. Requests can change other jobs’ budgets for up to a minute per call and can be renewed.

## Optional 1.1 features

- Managed relays run until stopped or the app quits. Their loopback ports change on restart. They finish accepted streams on a normal stop. Installed creative CPU launchers are executable scripts named launch-ID under the local support directory. Removing the launcher leaves the original apps untouched.
- Seven-day history stores per-minute activity counts by workload ID and system load in activity-v1.json. Switch history off to delete it. Pruning runs while Hot Load is running and on the next launch.
- Fleet saves SSH aliases in app preferences. Refresh invokes SSH only for the selected trusted hosts. The command returns aggregate load, pressure-limit status and job counts. Chat preflight also sends a SHA-256 fingerprint of the requested model ID to each chosen host. Hosts can match it to known models. Only the selected host receives the request body. The separate chat CLI sends input to one chosen host over SSH and asks that host to submit it to a loopback server. Only use endpoints and Macs you trust. A verified host key identifies a machine, not which process owns a port. No retries, URL discovery or background scanning.
- Automatic updates are off by default. When enabled, GitHub and its download host receive a request for the app archive. Hot Load checks the release digest, Apple signature, publisher, version, executable inventory and Gatekeeper assessment. Quit while idle without active relays or fan overrides to install. Homebrew users should leave automatic installation disabled.

- While the Performance dashboard is open, process footprint, CPU time and CPU energy counters are read for watched desktop applications. Per-process CPU percentages and watt estimates stay in memory. They do not include GPU power or attribute energy to a specific prompt.

## Setup and learning

The setup assistant checks known local installation paths. Browsing does not initiate server checks. Adding an engine that uses automatic loopback checks displays the address before saving. Existing configured checks continue normally.

Opt-in Adaptive learning uses the context tag supplied by a cooperating adapter to group comparable readings. The tag stays in the local rate file and memory. The coordinator publishes the learning state, sample count or numeric goal in its local snapshot without copying the context tag. Learned references expire after 15 minutes without new solo data. Turning off learning or leaving Adaptive mode clears them.
