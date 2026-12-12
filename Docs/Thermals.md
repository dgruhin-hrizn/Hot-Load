# Thermals on Apple Silicon

Open **Fans** for fan readings and control, or **Workloads → Thermal limits** for temperature-based workload pacing. The gear opens a separate Settings page. The menu bar stays still until the panel closes, while live sensors and pacing continue. On a fresh install or an upgrade from 0.2, **Monitor** shows readings without reducing work. The standard download always leaves fan control with macOS.

<img src="fans.png" width="432" alt="Fans tab in the Fan Boost edition with simulated readings">

## What can work on each Mac

| Capability | Requirement | If unavailable |
| --- | --- | --- |
| Pressure-based pacing | Apple Silicon, macOS 14 or later and a cooperating worker | Unknown pressure alone causes no additional reduction. Apple's own thermal management continues. |
| GPU temperatures | Readable, plausible GPU channels from AppleSMC | Temperature curves fall back to pressure. No CPU temperature is substituted. |
| Fan RPM | All reported fans provide plausible readings | The app shows unavailable or no fans. Fanless Macs still support workload pacing. |
| Experimental boost | Fan Boost edition, valid temperatures, compatible per-fan mode and target keys, all fans automatic and macOS authorization | Disabled or refused. Readable RPM does not guarantee writable controls. |

The design uses capabilities across the M series. Read-only telemetry was checked on an M5 Ultra Mac Studio with 168 usable GPU channels and two fans. Other chip families and macOS releases may expose different keys or none. See the [short hardware test](#hardware-test) and its limits below. The profiles express workload preferences. Apple does not certify the thresholds.

## Menu bar

By default the menu shows GPU utilization and measured speeds, for example **82% · 1480 / 1490 RPM**. Choose **Gear → Menu bar** to add average GPU temperature, show the fastest fan, show only fan speeds or show only GPU load. With more than two fans, the menu bar uses the fastest fan. Hover or open Fans for each fan’s actual RPM, target and reported mode, when available. A Manual label cannot identify which app or component changed a fan.

A missing speed is never shown as zero. A fanless Mac falls back to GPU load. The readout uses the existing local sample, needs no helper and never starts boost. The display choice is stored separately from workload priorities.

The fan icon follows measured speed and makes one visible turn every four seconds at 1,000 RPM. At 2,000 RPM it turns twice as fast. Animation tops out at one turn per second to keep the blades readable. The icon stops at zero and switches to a chip if no RPM is available or you choose GPU only. Disable **Gear → Menu bar → Animate fan** or turn on macOS Reduce Motion for a static icon.

Hover over the temperature columns, fan rows, profile choices and controls for instructions. The **Live RPM** column shows actual speed. **Target** shows requested RPM. The orange dot marks the current temperature on the selected curve. Both curves share the temperature source. The back arrow returns to priorities without ending boost.

## Understanding the readings

[macOS thermal pressure](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/RespondToThermalStateChanges.html) is system-wide. GPU load is the device utilization the driver publishes. Neither attributes temperature or utilization to a specific job.

[SensorReader](../Sources/Sensors.swift) enumerates `Tg*` channels. **GPU average** is the arithmetic mean of the accepted readings, calculated here. **Hottest GPU** is their maximum. The app skips unreadable values, readings outside 15–120°C and exact 40°C values that may be inactive placeholders. That heuristic can also omit genuine 40°C readings. The channel count can change. The reader normally samples every two seconds, expires old samples after six seconds and backs off when hardware data is unavailable. These are undocumented interfaces.

## Workload pacing

The profile reduces live **targets** for cooperating workers. It leaves the displayed priority split intact. For example, a 50% target at an 80% thermal scale becomes 40%. Protected workers remain exempt unless **Include protected apps** is selected. Adaptive feedback pauses while a thermal limit applies. The main **Off** mode disables workload pacing.

| Profile | Temperature response | Pressure response |
| --- | --- | --- |
| Monitor | None | None |
| Auto | None | Serious caps the scale at 60%, critical at 25% |
| Quiet | 60–80°C, down to 40% | Auto limits plus 85% at fair |
| Sustained | 75–90°C, down to 65% | Auto limits |
| Custom | Choose start, end, minimum scale and recovery delay | Auto limits |

The lower of the two scales wins. Reductions start immediately. Recovery waits ten seconds by default, then adds up to five percentage points every two seconds. Start with Auto, especially if your Mac lacks usable temperature readings.

## Experimental fan boost

**Manual fan control is experimental.** Hardware testing covers one Mac Studio. Start with the standard edition if you only need workload pacing. Check [the privileged code and its limitations](../SECURITY.md) before granting access.

Choose the **Fan Boost** ZIP on the [release page](https://github.com/dgruhin-hrizn/Hot-Load/releases/tag/v0.7.0) and [verify the download](Verification.md). Quit the standard app and replace it with the Fan Boost edition. Both have the same name and share settings. The standard app has no privileged helper. To compile the optional edition yourself, run

```sh
./build.sh --with-fan-boost
open "build/boost/Hot Load.app"
```

Close other fan utilities, open **Fans → Fixed RPM** and check all fans are in automatic mode. Leave manual control off if in doubt.

### Fixed RPM

Enter a whole RPM within the displayed range. Click **Apply fixed RPM…** or press Return to remember the target and request administrator approval. To change an active target, choose **Return to macOS** and verify that each fan shows **Automatic**. The app remembers the number. Starting another session requires approval.

The helper checks each fan’s own limits again. It writes the requested RPM only when that would raise both the measured speed and target. A faster fan stays automatic and may join the hold later. Speed can vary around the target. A fixed hold has no curve expiration. Keep the app running and use **Return to macOS** to end it.

### Temperature curve

Choose **Early** (55–78°C), **Balanced** (65–85°C), **Late** (75–90°C) or **Custom**. The start speed uses 40% of the interval between each fan’s minimum and maximum. Custom can limit the peak. Early load response advances the start by 5°C after five seconds at or above 80% GPU load.

The preview estimates the target at the current reading. Click **Start curve…** to authorize up to 30 minutes. Active curves filter temperature and respond to sustained load, so live requests can differ from the preview. Below the threshold, during cooldown or when sufficient cooling is already available, the session may wait without changes. A falling curve can release fans early. **Return to macOS** ends the session.

### Session boundaries

The [app](../Sources/BoostSession.swift) stages a temporary copy in a root-only directory, checks its SHA-256 against a digest embedded at build time and runs it with a clean environment. The [helper](../Helper/main.swift) connects to one private Unix socket. Both peers check user IDs. A fixed session receives a single integer target at launch and accepts only heartbeat or stop messages. A curve session accepts bounded percentages, automatic or stop. The [guard](../Sources/FanControl.swift) checks fan count, limits, existing mode, target and readback. There is no firmware override, arbitrary key writer, persistent privileged service or password storage. Scheduling **Off** leaves an active fan session running.

## Hardware test

Two short sessions used an instrumented build of the revised helper on one dual-fan M5 Ultra Mac Studio under load. An independent reader checked both mode flags, targets and measured RPM. The original automatic targets were 2,500 RPM per fan.

| Test | Requested per fan | Observed speeds during boost | Handback |
| --- | ---: | --- | --- |
| Explicit Stop | 2,653 RPM | Both reached about 2,635 RPM | Both reported Automatic and targets returned to 2,500 RPM |
| Heartbeat deliberately withheld | 2,680 RPM | Both reached about 2,670 RPM | The helper confirmed release after 4.14 seconds. Both reported Automatic and targets returned to 2,500 RPM |

The controller reported manual mode before it exposed the updated target. Version 0.3.1 could give up on the first stale reading. The revised helper checks readings for up to 450 ms without repeating a boost write. If it cannot confirm the change, it attempts to restore automatic mode. Measured speeds take time to settle after the target changes.

These tests exercised the original percentage-based helper directly. The new fixed RPM path has simulated coverage only, including exact target requests, refusal to slow faster fans, and handback on Stop, missed heartbeat, invalid commands and thermal pressure. They do not validate the entire menu flow, sustained sessions, forced helper termination or other Macs. [Simulated tests](../Tests/ThermalTests.swift) cover additional failure cases.

## Stop and recover

Choose **Return to macOS** and check for the return-to-macOS confirmation. The [watchdog](../Helper/Session.swift) also attempts to restore automatic mode on app disconnect, a four-second heartbeat timeout, curve expiration, lost valid telemetry, serious or critical pressure or a failed write. The app requests a stop before sleep and on normal quit. A lost reply is not confirmation of handback.

If the helper is killed, the driver hangs or firmware refuses the reset, automatic handback can fail. Stop heavy work, quit other fan controllers and restart the Mac if you cannot verify automatic operation. Do not restart boost. If abnormal fan behavior continues, stop using the feature and contact Apple support. Never disable SIP or use arbitrary SMC writes to force support.

## References

[FanBar](https://github.com/helson-lin/FanBar) informed the menu bar use case and review of fan behavior. Hot Load uses its own Swift implementation and includes no FanBar code or assets. [MacFanControl](https://github.com/raminsharifi/MacFanControl) was a useful reference for sensor filtering and the variation between Apple Silicon machines. See also the community [SMC key notes](https://github.com/sebhildebrandt/macos-smc/blob/main/docs/smc-keys.md) and [SMC protocol description](https://github.com/yolo-labz/fand/blob/main/docs/SMC-PROTOCOL.md). The implementation here is independent Swift code. These projects do not endorse or certify it.
