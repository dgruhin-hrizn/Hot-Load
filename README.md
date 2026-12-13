# Hot Load

**Run more. Keep your cool.**

Hot Load is a menu bar app for sharing CPU and GPU time on Apple Silicon. Give an interactive AI request more room while a render or batch job runs in the background. Hot Load returns unused capacity when the request ends.

- **Set priorities and limits.** Give CPU and GPU workloads separate priorities and optional maximums.
- **Include desktop apps.** Watch apps opened from the Dock or Finder and see which adapters are managing them.
- **Monitor thermals.** See temperatures and fan speeds immediately. Fixed RPM holds and temperature curves are opt-in.

**Free · MIT · Apple Silicon · macOS 14+**

[Download Hot Load](https://github.com/dgruhin-hrizn/Hot-Load/releases/download/v1.3.3/Hot-Load-1.3.3-macOS-arm64.zip) · [Install or upgrade](#install-or-upgrade) · [Website](https://dgruhin-hrizn.github.io/Hot-Load/) · [30-second replay](https://dgruhin-hrizn.github.io/Hot-Load/demo.mp4) · [Releases](https://github.com/dgruhin-hrizn/Hot-Load/releases) · [Verify a download](Docs/Verification.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md) · [Connect an engine](Docs/Adapters.md) · [Contribute](CONTRIBUTING.md)

[![Tests](https://github.com/dgruhin-hrizn/Hot-Load/actions/workflows/ci.yml/badge.svg)](https://github.com/dgruhin-hrizn/Hot-Load/actions/workflows/ci.yml)

> **Before you install**
>
> Monitoring works as soon as you open the app. To share GPU time, at least one workload needs a pacing adapter. One app now includes optional fan control. It is Developer ID signed by **HORIZN INC** and notarized by Apple. Monitoring needs no administrator approval. There is no analytics service or cloud backend. You can [review and build it locally](Docs/Verification.md#build-and-inspect-locally). Development used substantial AI assistance. There has been no independent security audit.

Hot Load was previously called GPU Coordinator. Existing settings and adapter connections carry over.

## Set up sharing

Open **Dashboard → Overview → Set up sharing**. Choose an app. Connected workers appear first, followed by demand signals, ready adapters, detected servers, open apps and other installations. The assistant refreshes known installations when apps open or quit and keeps your selection. Choose **Show in Finder** to check which copy it found. Live CPU and GPU lines show each active target and whether the adapter reported a recent pause. An app can pace CPU work while signaling only GPU demand. Choose **Open activity** to compare waits with throughput or **Open diagnostics** to investigate an unconfirmed limit.

An installed app may still need an adapter. A request relay lets other workers yield while an inference server is busy. It cannot slow the server itself.

Review the proposed CPU and GPU priorities before selecting **Add**. **Undo add** restores the previous split while the assistant remains open, the priorities are unchanged and the new app has no active relay. Hot Load shows the loopback address when adding the app would enable automatic server checks. Browsing the list does not start a port scan or change your priorities. For an existing workload, use the relevant launcher, relay or adapter instructions. Choose **Open diagnostics** while two jobs overlap to check for real pauses.

[Example setup with simulated installations](Docs/setup-sharing.png)

## Check a connection

Open **Dashboard → Diagnostics → Connection diagnostics** and choose **Test** next to the app. You can also test from Applications or Set up sharing. The CPU and GPU lines are live. The timestamped result describes one check. Use **Test again** after making a change.

![Connection diagnostics with a simulated worker and missing metrics endpoint](Docs/connections.png)

| Result | What to do |
| --- | --- |
| Could not connect or timed out | Confirm the server is running, wait for model loading and compare its local port with the displayed endpoint. Use **Change port** if needed. |
| HTTP 401 or 403 | Check access permissions. For opted-in oMLX, verify the key in oMLX. Other probes send no credentials. Keep authentication enabled. |
| Redirect blocked, HTTP 404 or unexpected response | Use the API port directly. Check the engine type and path. For llama.cpp metrics, enable `--metrics`. |
| Server reachable | A version or model endpoint answered. Use a relay or adapter to signal work. This result alone cannot confirm generation. |
| Demand only | The app can reserve GPU time. Connect the worker you want to slow down. |
| Pause unconfirmed | Run a pacing check while jobs overlap. Confirm that the worker supports pause telemetry. |

Checks never start inference. Results stay in memory and omit server response text, credentials and raw errors. Editing a connection clears the previous test and cancels pending checks.

## Compare generation with your own Mac

In **Automation**, turn on **Learn a relative token goal in Adaptive mode**, choose a percentage and enable **Adaptive**. Leave the worker's manual token goal unset. Run the worker alone without a GPU cap. Watch the sample count in Automation. The adapter must tag comparable rates for the same model, engine and phase. Untagged rates still appear in Performance but cannot train the reference.

After eight stable samples, **Performance** shows current speed as a percentage of that worker's solo rate. A goal of 80% with a 150 tok/s reference means a target of 120 tok/s. If three fresh readings fall more than 8% below the goal during uninterrupted overlap, Overview points you to Performance. This flags a slowdown during overlap. It cannot determine whether the other job caused it.

[Example performance comparison with simulated rates](Docs/learning.png)

## Activity timeline · 1.4.0 preview

Open **Dashboard → Activity**. Start a render, send an inference request, then keep the render running after the reply ends. Choose **1, 5 or 15 minutes**. Hover across the graphs to inspect the same moment in every row. Click to pin a moment, then choose **Go live** to follow new readings.

![Activity timeline with simulated sharing, pause evidence and performance](Docs/activity.png)

- **System** rows show machine-wide CPU and GPU load, GPU average temperature and each available fan speed. Dashes mean no reading was available.
- **Worker** rows show CPU or GPU targets. A reservation means the app can ask participating workers to yield. These percentages do not measure physical core usage. Mint marks indicate a recent reported pause. The same wait can appear for two seconds.
- **Performance** rows appear when the worker supplies rates or step times. Dots mark individual step reports. Estimated iteration times have their own row. A solo comparison appears only when Hot Load has learned a comparable baseline for that worker. Fan speeds and rates use independent scales. If the GPU schedule changes between a reading and the next graph sample, Activity leaves that reading out of the new split. Performance retains it at its original observation time.
- **Scheduling changes** show target changes and their reasons. Select one to pin its exact time and see the first graph reading while the change applied. The inspector shows the delay in milliseconds. When a change ends before the next sample or a gap intervenes, the inspector keeps the event visible and leaves the readings blank. Up to 4,096 changes are retained.

**Export** saves the entire retained timeline, up to 15 minutes, regardless of the selected view. Worker numbers replace names and IDs. Times are relative. Review activity patterns before sharing. **Clear** discards this timeline and starts fresh. The separate Performance history setting is unchanged.

## Did my worker actually pause?

Open **Dashboard → Diagnostics → Run diagnostics** while your jobs overlap. You can also use **Settings → Pacing diagnostics**. Choose 15, 30 or 60 seconds. Results appear in the dashboard as the check runs. Leave the page and come back, or select **Stop** to review a shorter capture.

![Native pacing results with simulated workloads](Docs/dashboard-diagnostics.png)

- **Pause reported** means a limited worker reported a recent wait. The same wait can appear for two seconds. Sample counts describe the evidence available over time, not distinct pauses or measured GPU utilization.
- **Unconfirmed** means the worker had a limit but reported no recent pause. Check the adapter while work is sustained.
- **Demand only** means this app can ask participating peers to yield. The signal cannot confirm pacing for the app itself.
- **Unrestricted** means no pause was requested. **Idle** means there was no active target. **No data** marks a missed scheduler sample.

Select **Period details** or the orange **unconfirmed** count to see each stretch of limited work. Each row shows start and end times relative to the check, the lowest target, and whether the adapter reported a pause. A return to full speed, idle time, a lost connection or a data gap separates periods. Adjustments below 100% stay together. CPU and GPU are assessed separately. Short jobs may end before an adapter reports.

Hover over a timeline to see the target, reason and recent wait at that moment. **Export** saves an optional text timeline with worker numbers in place of names and IDs. Review timing patterns before sharing. **Clear** discards the in-memory capture. Running a new check replaces it. This check never starts jobs or changes your priorities.

### Did the target recover?

If the check finds no limits, the report explains what it saw. Scheduling may have been off, only demand signals may have appeared, or jobs may have used different resources. If workers shared a resource at 100%, review protection and automatic priority rules. The anonymous export includes the same guidance.

Start a pacing check while two jobs share the same resource. Keep one worker busy after the other job finishes. The finished report compares the last shared target with the first solo target, separately for CPU and GPU. For example, **40% shared → 100% solo** means Hot Load lifted the limit. It does not guarantee a change in throughput.

A saved maximum, thermal pacing or memory pressure can keep the solo target below 100%. Expand the period details for earlier transitions. Gaps, disconnected workers and switching scheduling off interrupt the comparison. The export includes relative times and target percentages without app names.

## What’s new in 1.3.3

- **Target recovery.** See what changed when competition ended, including whether a saved cap, heat or memory pressure kept a worker below 100%.
- **Help when no limit appears.** The [pacing check](#did-my-worker-actually-pause) now suggests a next step based on the activity it captured. Both improvements appear in the numbered export.

### Also included from 1.3.2

- **Worker recovery.** Python and Swift adapters release limits if the coordinator snapshot is unreadable, invalid or stale. Swift app integrations also clear old workload mappings on idle.
- **Splash pacing evidence.** The updated C++ gate checks heartbeat freshness and reports completed GPU waits under the shared `omlx` ID. Diagnostics cannot distinguish Splash from another worker using that ID. [Rebuild the integration](Docs/Adapters.md#comfyui-omlx-and-splash) to enable this in existing Splash builds. Updating Hot Load alone leaves external adapters unchanged.

**Connection diagnostics** shows which endpoint answered, what failed and how to retry. Changing or removing a server now cancels outdated checks and clears cached demand so a late response cannot reclaim GPU time.

**Upgrading from before 1.3.0?** One download replaces Standard and Fan Boost. The same app ships through GitHub and Homebrew. Your saved priorities, limits and fan preferences carry over. macOS keeps control of the fans until you explicitly start a session and approve the macOS prompt. [Review fan safety and recovery](Docs/Thermals.md#experimental-fan-boost).

Coming from 1.0.0? The [1.3.3 release](https://github.com/dgruhin-hrizn/Hot-Load/releases/tag/v1.3.3) also includes these opt-in features.

- **Autopilot** is selectable in the menu bar or dashboard. It gives arriving interactive work a two-second burst with a twelve-second cooldown. Simulate competition first. Override the detected role in Applications. Explicit ceilings and safety limits still apply. Use Priorities for a saved split, Adaptive for token goals, or Off to pause scheduling.
- **Applications** starts temporary loopback relays and installs removable CPU launchers for FFmpeg, Blender and HandBrakeCLI. A relay signals demand. It does not modify engines. The launchers wrap new CLI jobs only.
- **Performance** shows watched desktop processes with their memory footprint, CPU utilization and estimated CPU watts. It optionally saves seven days of minute summaries. Turn it off to delete history. Compare workload activity and actual pause coverage across sessions.
- **Fleet** compares trusted SSH hosts on demand. Chat preflight checks a model ID fingerprint with each chosen host before ranking eligible servers. Use the [optional CLI](Docs/Adapters.md#hot-load-11) to direct one non-streaming request to a compatible server. No automatic network scan. The selected Mac receives the prompt.
- **Diagnostics** offers verified updates on idle quit for direct installs. Leave automatic installation off for Homebrew.

[Overview guidance](Docs/guidance.png) · [Autopilot preview](Docs/autopilot.png) · [Build and check a worker](Docs/Developers.md) · [Privacy details](PRIVACY.md#optional-11-features)

## Dashboard

Open **Dashboard** from the menu bar. Start in **Applications**, add an engine and use **Test** while it is working. A reservation indicates demand. A measured pause confirms a worker actually yielded. For interactive inference alongside rendering, try **Keep at full speed** on inference and begin with equal GPU priorities. This leaves the renderer free when inference is idle unless a cap or safety rule applies.

![Dashboard overview with illustrative workload data](Docs/dashboard.png)

| Page | First thing to try |
| --- | --- |
| Overview | See why a worker is limited. Use View charts to inspect performance. |
| Activity | Pin a moment to compare targets, waits, hardware readings and throughput. |
| Applications | Switch between CPU and GPU. Set weights, caps and protection. Use Manage to change a port or remove an entry. |
| Performance | Compare counts and averages alone and alongside other work. Keep model, engine and phase consistent. Watch memory pressure, resident bytes and swap. Optional memory limits start after five seconds of sustained pressure. |
| Automation | Apply a profile now or add a temporary rule. The first match wins. Off suspends rules. Adaptive can learn from stable tagged samples. |
| Cooling | Check fan ownership and thermal limits. To opt in, enter a supported RPM and apply. Return to macOS ends the hold. |
| Diagnostics | Test each connection and review suggested fixes, run the isolated scheduler benchmark, manage login and optional release checks, transfer priorities or save a counts-only report. |

[Automation preview](Docs/automation.png) · [Fan Boost dashboard](Docs/dashboard-fans.png) · [Benchmarks and integration coverage](Docs/Compatibility.md) · [CLI and MCP](Docs/Adapters.md#hot-load-10-dashboard) · [Adapter protocol](Docs/Protocol.md)

[Applications](Docs/dashboard-applications.png) · [Performance](Docs/dashboard-performance.png) · [Diagnostics](Docs/dashboard-diagnostics.png)

## Install or upgrade

### Direct download

[Download Hot Load 1.3.3 for Apple Silicon](https://github.com/dgruhin-hrizn/Hot-Load/releases/download/v1.3.3/Hot-Load-1.3.3-macOS-arm64.zip) · [Verify the signature and checksum](Docs/Verification.md)

Extract **Hot Load.app** into **Applications**, then open it from there. Look for the fan or chip in the menu bar.

**Upgrading from Standard or Fan Boost?** Use the direct download once if you installed manually. The older updater checks edition-specific filenames and executable counts.

1. Wait for jobs using Hot Load relays to finish. If a fan session is active, click **Return to macOS** and confirm every fan shows **Automatic**.
2. Quit Hot Load from the gear menu. Replace the existing **Hot Load.app** in **Applications** and reopen it. Leave your settings directory in place.
3. Check your priorities in **Workloads**. A remembered RPM is only a preference. Fan control remains off. Future direct updates use one archive.

### Homebrew

Review the [cask](Casks/hot-load.rb) before trusting it. Skip this if you already installed Hot Load manually.

~~~sh
brew tap dgruhin-hrizn/hot-load https://github.com/dgruhin-hrizn/Hot-Load.git
brew trust --cask dgruhin-hrizn/hot-load/hot-load
brew install --cask dgruhin-hrizn/hot-load/hot-load
~~~

Older Homebrew versions may omit the trust command. If you installed with Homebrew, quit Hot Load and run the following to upgrade. Reopen it from Applications afterward.

~~~sh
brew update
brew upgrade --cask dgruhin-hrizn/hot-load/hot-load
~~~

## Using the three tabs

Click Hot Load in the menu bar to open the panel. It remembers the last tab you used. The screenshots below use demo workloads and simulated sensor readings.

### Overview

Start with the first card. **Waiting for work** shows which apps are ready. Choose **Check connections** to find setup instructions in Workloads. While jobs run, the card shows which apps are sharing time and why. Click an app to jump to its CPU or GPU controls, or choose **Edit priorities** to see all workloads.

<p><img src="Docs/idle.png" width="365" alt="Idle Overview with Check connections and status for three apps"> <img src="Docs/overview.png" width="365" alt="Active Overview showing a 40% ComfyUI target, a 60% oMLX reservation and the latest measurements"></p>

In this example, ComfyUI is asked to run at **40%** of worker time because oMLX has **60% reserved**. The **82% GPU load** below the card measures the whole Mac. Click the temperature and RPM row to open **Fans**.

#### Reading session performance

**Median generation speed during overlap** compares each concurrent token reading with its own learned solo rate for the same model, engine and phase. For example, 10 tok/s against a solo rate of 10 and 100 tok/s against 200 give 100% and 50%. Their median is 75%. The matched count shows how many readings had a usable baseline. Unmatched readings remain in the raw averages. Values above 100% are possible. The percentage describes observed speed during overlap and cannot establish what caused a change.

**Latest measurements** shows the most recent value and time for each metric. Choose **View charts** when samples appear to explore up to 15 minutes of history held in memory. Choose **Show latest** to return. Each dot is the latest new reading per worker and metric in a sampling interval of about one second. Repeated reads of a cached report count once. The Alone and Concurrent columns use the GPU workload mix when Hot Load first saw that report. The value and time beneath each chart identify the latest sample from that workload. A gap means Hot Load received no measurement during that interval.

| Reading | How to use it |
| --- | --- |
| **Generation · tokens/sec** | Higher values mean the model is producing output faster. For example, 85.9 tok/s means about 86 output tokens per second at the sample time. |
| **Render · seconds/step** | Lower values mean faster steps. The value includes time spent yielding. It comes from the renderer or from elapsed times on consecutive steps in the selected ComfyUI log. Log-derived durations have one-second precision. A native reading takes precedence. The newest log update in each poll is used only when native timing is unavailable and is never replayed in a later poll. |
| **Progress estimate · seconds/iteration** | The progress bar’s own speed estimate, converted to seconds per iteration. Hot Load labels it **s/it** when the log provides a rate but there is no measured interval for that update. |

Read the two charts over the same time window. A mint dashed line marks the start of GPU sharing and a gray dashed line marks its end. Compare the same render stage across those markers to judge the tradeoff for your workload.

For live data, connect a model or adapter that reports token rate. For an existing ComfyUI process, open **Settings → Choose ComfyUI progress log…** and select its server output log. Hot Load starts at the end and reads new entries as they arrive. A render adapter can also report completed steps directly. [Adapter protocol](Docs/Protocol.md#optional-performance-measurements-in-060)

### Workloads

1. Set **Sharing mode** to **Automatic**. Select **GPU** or **CPU** to edit that resource independently.
2. Drag **Saved priority** on an app card. The other priorities adjust to keep the total at 100%. Choose **Presets → Split equally** to reset the split, or favor a specific app.
3. Read the current target at the top right of the card. A job can run at full speed when alone unless a maximum or thermal limit applies. Use **Set max…** to cap a connected worker or **Set future max…** to save a limit for when it connects.
4. Expand **How to connect** or **How to apply limits** if the app needs an adapter. For a new app, open **Add workload** and follow the [quick start](#quick-start).

<img src="Docs/workloads.png" width="432" alt="Workloads with resource selection, per-app priorities and live targets">

#### Reading pacing and connection status

A **priority** is the weight you configured. A **target** is the share of worker time the coordinator currently requests. A **reservation** lets observed demand influence other workers. In the screenshot above, ComfyUI has a 40% target because it is sharing with oMLX. The GPU can still show 100% system load while both are busy.

| Workload status | What Hot Load has seen |
| --- | --- |
| **Connected · idle** | The adapter is ready. Start a job to see its active target. |
| **Watching only** | The workload can reserve a share. Enforcement depends on a cooperating worker. |
| **Connected · pause unconfirmed** | A worker is connected and has a limited target. A recent measured wait is still unavailable. |
| **Adapter acknowledged 50%** | The connected ComfyUI adapter logged 50% during the current uninterrupted target. A change of target, disconnect or scheduling gap clears the acknowledgement. Only a reported wait confirms a pause. |
| **Pause measured · 12 ms** | The adapter recently reported one completed 12-millisecond pacing wait. The ComfyUI end-of-prompt summary, when available, separately reports total seconds paused across the prompt. |
| **Connected · full speed** | The current target is 100%. |

### Fans

The heading shows who controls cooling. Check **Live RPM**, **Target** and **Control** for each fan. To opt in, choose **Fixed RPM**, enter a speed in the displayed range and click **Apply fixed RPM…**. Approve the macOS prompt. To end a session, click **Return to macOS** at the top of Fans and confirm every fan shows **Automatic**. For temperature-based control, see [Use a temperature curve instead](#use-a-temperature-curve-instead).

<img src="Docs/fans.png" width="432" alt="Fans tab showing per-fan readings, a fixed RPM field and the Apply fixed RPM button">

## The menu bar

The scheduling symbol summarizes active limits separately for CPU and GPU. An hourglass means no pauses are confirmed yet. A half-filled circle means only some limits have a recent reported wait. The pause icon means all do. Hover for the count and each target’s evidence. A demand reservation alone never needs to report a pause. Short jobs can finish before reporting.

<p><img src="Docs/menu-bar.png" width="229" alt="Compact two-line menu bar with fan speeds of 1480 and 1490 RPM, CPU at 31%, GPU at 82%, and temperature at 74°C"></p>

Read each label above its value. In this example the two fans are turning at 1480 and 1490 RPM, CPU load is 31%, GPU load is 82%, and average GPU temperature is 74°C. The percentages cover the whole Mac. The fan icon sits beside the measured speeds in RPM. It follows the faster fan at a reduced visual speed. The screenshot uses simulated readings.

- **Hover** over the icon for temperatures, pressure, fan targets and control modes. Click to open the panel. Hover over any mode, profile or priority slider to learn what it does before changing it.
- Open the gear and use **Menu bar → Show** to preview a layout. The dropdown offers **CPU, GPU, temperature and fans** for CPU load, GPU load, GPU average temperature, and fan RPM together. You can also choose **CPU, GPU and fan speeds** or **CPU and GPU load**. The other layouts include GPU load, the fastest fan, fan speeds alone, or average GPU temperature. The icon and readings have fixed positions when numbers gain or lose digits. Dashes occupy the same slots when readings are unavailable.
- **Animate fan** toggles motion independently of monitoring. macOS Reduce Motion also stops it. A fanless Mac shows a chip and GPU load. Monitoring needs no administrator access.

The gear opens a **Settings page** in the panel. While the panel is open, the menu bar icon and numbers stay still so you can finish changing settings. The live readings inside Thermals, workload pacing and the fan watchdog keep running. Close the panel to see your new menu bar layout.

<p><img src="Docs/settings.png" width="360" alt="Settings showing a live menu bar preview, animation switch, ComfyUI log picker and help"></p>

## Why we built it

We wanted to ask a local language model a question while a long render was running on the same Mac Studio. Both workloads fit comfortably in unified memory. Each ran well on its own. Once the render started, the model could slow to a few tokens a second. Stopping the render every time we needed a reply defeated the point of running both locally.

Our first prototype let the renderer pause between batches of GPU work while the model was generating. Putting that pause in the worker meant we could leave saved workflows alone. We then split the responsibility so other apps could join in. Each worker knows **where it can safely pause**. Hot Load watches demand and tells each worker **how much to yield**.

## How it works

1. **Detect demand.** A worker can announce when it starts and stops. The coordinator can also observe a local server's active requests. An idle model can stay in memory without reserving a share.
2. **Divide the available time.** Your configured priorities always total 100%. In Automatic, the coordinator divides those shares among active workloads and publishes a target for each. Adaptive adjusts the split using fresh token rates. When a GPU job joins or leaves, Hot Load returns to the configured split until a new rate arrives. A recent rate can remain visible for two seconds without affecting the new split. When thermal pacing reduces work or the optional memory guard detects elevated or critical pressure, Adaptive clears boosts for both manual and learned goals. It waits for a fresh rate after pressure clears. The five-second delay for memory caps still applies.
3. **Yield between batches.** A cooperating worker finishes a short batch, checks its target and waits before submitting more. At 50%, a batch that took 8 ms would normally be followed by about 8 ms of rest. The worker checks again as demand changes.

### What 50/50 means during a render

Suppose a renderer and a chat model have equal priority in Automatic. The renderer has a pacing adapter. The model has **Keep at full speed** enabled.

| What’s happening | Renderer target | Chat behavior |
| --- | ---: | --- |
| The model is loaded and idle | 100% | No share reserved |
| A request is active | 50% | Reserves half the priority and can run without pauses |
| The request ends | 100% | Releases its reservation |

The two percentages on the sliders are **priorities**. A worker's live target describes how often it should submit work. Protecting chat lets it use the gaps the renderer creates, even if the model cannot pace itself. Making both workers pause can leave the GPU idle and slow both jobs.

**At least one worker must cooperate.** Metal still schedules GPU cores. The coordinator cannot interrupt a long command that is already running or force an unmodified app to pause. A target of 50% does not guarantee half the cores or half the throughput. [See the measured tradeoff](#what-the-controls-change) or [read the local protocol](Docs/Protocol.md).

## CPU and GPU priorities

<p><img src="Docs/cpu.png" width="365" alt="Simulated CPU view with a 60% priority and a separate 55% maximum"></p>

Select **CPU** or **GPU** above the rows. Each set of sliders totals 100%. Start with **Automatic**. Try a 70/30 CPU split and a 20/80 GPU split. With both workers busy on both resources, those are their targets. If the second worker finishes its CPU work while still using the GPU, the first can use 100% of its own CPU time. The GPU split stays 20/80.

- **Set max…** limits one worker on the selected resource even when it is alone. Type a whole percent and choose **Save**. Click the saved maximum and choose **Clear limit** to remove it. Other active workers can use the freed share. If every worker hits its ceiling, spare time stays unused.
- **Off** releases both sets of limits. GPU protection still respects an explicit maximum. Adaptive token goals affect GPU sharing only. Separately enabled thermal profiles can reduce GPU work even during solo use. Choose **Monitor** to disable thermal pacing.
- **Upgrading** starts CPU priorities at your current GPU split. Old Fixed policies open in Automatic. Recreate any desired permanent limits with **Set max…**.
- **Connecting workers** requires separate signals. Existing GPU clients keep working. Adding an app by focus or launch reserves GPU priority under that trigger. It cannot pace the selected process. Selecting a CPU priority alone never suspends a running Mac app.

For a CPU batch job, choose **Add workload → Script, adapter or app trigger…**, give the job a name, select **CPU → ••• → Copy CPU launch command**, paste into Terminal, append the executable and arguments after the two dashes, then run it. Example for a workload named “Encode” with Python 3 installed

~~~sh
python3 -B "/Applications/Hot Load.app/Contents/Resources/Adapters/gpucoord.py" --cpu encode -- /usr/bin/gzip -c input.dat > output.gz
~~~

The launcher samples its direct child's CPU time, releases its reservation after about 350 ms of inactivity and uses short stop/resume cycles while limited. It leaves subprocesses alone. Use this only for single-process, CPU-bound tools. Pausing a process also pauses its UI, locks and GPU submissions. For mixed workloads, use the [Python or Swift batch API](Docs/Protocol.md#cpu-workers) at safe checkpoints. See [recovery and limitations](SECURITY.md).

CPU percentages describe a worker’s running time. A 50% target can use half of one core for a single-thread job or many cores for a parallel one. In a short test with two single-thread spin loops on Apple Silicon, 30/70 measured 29.8% and 69.4% of one core. The first worker returned to 99.9% alone and measured 40.4% with a 40% solo maximum. The chart shows system-wide utilization across all cores. These figures do not predict GPU throughput.

### Include desktop apps

Choose **Workloads → Add workload → Watch installed Mac apps… → Choose Apps…**, then open an app from the Dock or Finder. The list matches it by bundle identifier and shows whether its CPU or GPU adapter is busy. An open app waiting for an adapter takes no share. Set priorities and maximums in **Workloads → CPU** and **Workloads → GPU**. Developers can use the [Swift SDK's bundle-based integration](Docs/Protocol.md#included-mac-apps) so each app finds its policy automatically.

## Quick start

<p><img src="Docs/engines.png" width="383" alt="Hot Load’s engine library with example server connection states and Add controls"></p>

1. **Choose workloads.** Open **Add workload → Local AI server…** for a local server, or **Add workload → Script, adapter or app trigger…** for an application, script or SDK client. A new configuration includes example ComfyUI and oMLX rows. Remove unused rows with their **•••** menus. The coordinator never installs an engine or plugin for you.
2. **Check the connection.** For a server, confirm that you trust the service on the listed loopback port before choosing **Add**. Use **Added → Change port** if needed. The optional library scan stops when you leave the library. Online only means a server responded.
3. **Connect a background worker.** Follow the [adapter instructions](Docs/Adapters.md) for your engine. For a custom worker, use **••• → Copy app ID** and supply that ID to the [SDK](Docs/Protocol.md). The green dot during work means a pacing client is connected. Orange indicates demand that can ask other workers to yield.
4. **Start with Automatic.** With two connected workloads, click **Presets → Split equally** for 50/50. Drag a slider or use its stepper to change priority. Other shares adjust to keep the total at 100%. For an interactive model, choose **••• → Keep at full speed** to reserve its share while allowing it to run without pauses.
5. **Try it under load.** Start the background job alone with no maximum and thermal pacing on Monitor. Look for **Full speed**. Start a chat request and watch that target drop. When the request ends it should recover. If nothing changes, check the signal for the chat workload and the pacing adapter on the background job.

| Mode | When to use it |
| --- | --- |
| Automatic | Share capacity across active workloads and return idle shares to busy workers. |
| Adaptive | Use **••• → Set token goal** on a worker with live rate data. The app adjusts shares as measurements arrive. Enter zero to clear a goal. |
| Off | Release workload limits and keep monitoring. End a fan session separately with **Fans → Return to macOS**. |

For an oMLX server, **••• → Observe oMLX activity** can detect generation without changing the requesting client. This opt-in reads the port and key from the local oMLX settings and sends the key to the loopback activity endpoint. Only enable it for a trusted service. See [privacy and removal](PRIVACY.md).

## Thermals

Open **Workloads → Thermal limits** for temperature-based workload pacing. Open **Fans** for measured speeds and fan control.

**To manage heat through workload pacing**, leave **Monitor** selected for readings only, or choose **Auto** to respond to serious or critical pressure from macOS. This works on fanless Macs. **Quiet**, **Sustained** and **Custom** also use GPU temperature when available. Choose **GPU average** for a steadier signal or **Hottest GPU** to react to the warmest channel. Both curves use that choice.

### Set a fixed fan speed

1. Open **Fans → Fixed RPM**. Close other fan utilities and check that each fan shows **Automatic**.
2. Type a whole number within the range shown for your Mac, such as **3500** if supported. Click **Apply fixed RPM…** or press Return to save the target and request administrator approval.
3. Compare **Live RPM** with **Target**. A fan already running at or above your request stays with macOS. A fixed hold has no session timer.
4. Click **Return to macOS** before changing the target or quitting. Check that every fan shows **Automatic**. A saved target never starts itself.

### Use a temperature curve instead

Choose **Temperature curve** to vary speed with temperature for up to 30 minutes. **Early** starts at 55°C, **Balanced** at 65°C and **Late** at 75°C. **Custom** lets you set both thresholds and the peak. The preview estimates the requested RPM. Choosing a profile alone saves a preference. **Start curve…** requests authorization. Below the start temperature or when the fan is already fast enough, the helper can wait without changing the speed. **Return to macOS** requests automatic control.

**Fan control is experimental.** Fixed holds have been tested with simulated fans. Two short hardware tests of the curve helper on one M5 Ultra confirmed automatic handback after Stop and lost heartbeat. A helper crash, forced termination or firmware error can prevent recovery. [Read the limits and recovery steps](Docs/Thermals.md#stop-and-recover).

### Build from source

With Xcode command line tools installed, run these commands from the repository root to build the unified app locally.

```sh
./build.sh
open "build/Hot Load.app"
```

See [build and verification instructions](Docs/Verification.md#build-and-inspect-locally) for signing details. Only one coordinator can own a settings directory. For headless operation, quit the menu app and run `"build/Hot Load.app/Contents/MacOS/GPUCoordinator" --serve`. The [user guide](Guide.txt) covers workload settings and the local relay.

## Integrations

| Workload | Demand signal | Can it yield? |
| --- | --- | --- |
| llama.cpp | `llama-server --metrics` or client lease | Yes, with the optional C++ hook |
| Strata | `/metrics/prometheus` or a recent Metal completion | Yes, at supported graph boundaries in a source build |
| MLX-LM | [Streaming iterator](Adapters/mlx_stream.py) | Yes, for wrapped calls |
| ComfyUI | [Separate prompt plugin](https://github.com/dgruhin-hrizn/ComfyUI-oMLX-Pacing) | Yes, on covered PyTorch MPS paths |
| oMLX / Splash | Optional oMLX activity API or native leases | Yes, on supported builds with [opt-in adapters](Docs/Adapters.md) |
| vLLM including compatible Metal servers | [Running requests and live tokens](https://docs.vllm.ai/en/latest/design/metrics/) | Observation only |
| Ollama | Local version detection plus [streaming relay](Adapters/relay.py) | Observation only |
| LM Studio | Local API discovery plus relay or [lms watcher](Adapters/lms_watch.py) | Observation only |
| Jan, whisper.cpp, Draw Things | Compatible relay endpoints, CLI wrapper or app focus | Observation only |
| Other programs | App focus, launch, request lease or SDK | Yes, when the worker calls an SDK |

[Setup and supported versions](Docs/Adapters.md) · [SDK and file protocol](Docs/Protocol.md) · [Contributing an adapter](CONTRIBUTING.md#connect-another-engine)

## What the controls change

In an isolated Apple Silicon test, a small llama.cpp model ran alongside continuous 4096 × 4096 MLX matrix multiplication. The inference client used **Keep at full speed**. Each row represents a 3,200-token request. The two unpaced runs bracketed the experiment.

| Mode | Inference tokens/s | Background products/s |
| --- | ---: | ---: |
| Off, before | 353 | 747 |
| Auto, 50% inference | 920 | 351 |
| Auto, 80% inference | 1,215 | 155 |
| Adaptive, 50% starting share, goal 1,100 | 988 | 304 |
| Off, after | 352 | 749 |

The interactive gain cost background throughput. The adaptive run ended before it reached the requested average. In a separate test with lighter background work, pacing both clients reduced throughput for both. Measure both sides before adopting a setting. These are illustrative measurements on a tiny model, with no prediction for production workloads.

Reproduce the comparison after [building the patched llama-server](Docs/Adapters.md) with an MLX Python environment and a small local GGUF. The reference run used a quantized 15M-parameter test model. The script starts temporary processes on loopback, uses a fresh policy and removes its files on exit. It runs genuine GPU work. Add `--pace-both` to test symmetric pacing.

```sh
python3 Tools/benchmark.py /path/to/llama-server /path/to/test.gguf
```

## How it compares

[Kirv](https://github.com/Crux-One/kirv) and [cpulimit](https://github.com/opsengine/cpulimit) use process stop/resume for CPU control. We used the same operating-system mechanism in an independently written, opt-in launcher. It limits one child started for that job and adds a separate recovery process. Our default integration reuses the worker protocol for both resources.

[GridCore](https://github.com/w512/GridCore) schedules requests around llama.cpp. Hot Load works across cooperating engines and can change targets during a running job. It requires a safe yield point in the worker. [MacFanControl](https://github.com/raminsharifi/MacFanControl) focuses on fan control. Hot Load can reduce submitted work even on a fanless Mac. Neither changing a fan curve nor observing a busy server gives the coordinator control over arbitrary Metal jobs.

## Help improve Hot Load

You can help even if you don’t write Swift. [Report a workload pair](https://github.com/dgruhin-hrizn/Hot-Load/issues/new/choose) with the interactive speed and background progress you saw with pacing off and on. Please use generic workload descriptions and omit prompts, files, credentials and private machine details.

If you maintain an engine, start by signaling when a request is active. If you also control its GPU submission loop, the [Python, Swift, C++ and Rust examples](Docs/Protocol.md#client-examples) show where to yield. The [Go SDK](Adapters/Go/) supports streaming HTTP clients, server handlers and CPU or GPU workers. The [contributor guide](CONTRIBUTING.md) includes a model-free test, a map of the code and specific experiments that would help improve the scheduler.

## Tests and privacy

Run `./test.sh` with Python 3.10+, Swift and clang++. Use a current Go toolchain for adapter checks (tested with Go 1.27.5). The Rust test runs when Cargo and rustc 1.89+ are available. Tests use isolated directories, fake local servers and synthetic work. No installed model or running inference engine is needed.

A fresh install uses local SDK signals. Adding a server enables loopback checks. Scanning other library entries is optional. An upgrade keeps existing observers. The oMLX observer can read a local API key. The optional relay sees request bodies and authentication headers in memory. Only use trusted ports and software on this Mac.

[Privacy, data retention and removal](PRIVACY.md) · [Report a vulnerability privately](https://github.com/dgruhin-hrizn/Hot-Load/security/advisories/new) · [Build and release checks](Docs/Verification.md) · [Changes](CHANGELOG.md)

[MIT license](LICENSE). Third-party engines, the separate plugin and model files retain their own licenses.
