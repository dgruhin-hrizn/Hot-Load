# Security policy

## Report a vulnerability privately

Use [GitHub private vulnerability reporting](https://github.com/dgruhin-hrizn/Hot-Load/security/advisories/new). Include the affected version or commit, standard or fan-enabled build, relevant macOS version, impact and a minimal reproduction using synthetic data. Give maintainers a chance to investigate privately. Do not include credentials, full logs, private workflows, prompts or real model inputs. If a credential was exposed, revoke or rotate it at the source.

Security fixes target the latest release and main. Older versions do not have separate maintenance branches. Reports about the experimental helper, local observers, file protocol, relay, SDKs, release workflows and packaging are in scope. Report vulnerabilities in other applications directly to their maintainers.

## Before running a download

- Get the app from [this repository's Releases](https://github.com/dgruhin-hrizn/Hot-Load/releases). [Verify provenance and checksums](Docs/Verification.md) or build from reviewed source. For a release marked Developer ID signed, verify both the named publisher and the notarization ticket before launching it. Local builds and older 0.3.0 downloads use ad hoc signatures by default. Leave Gatekeeper and SIP enabled.
- **The standard app has no fan writer or elevation flow.** Stop if a standard download asks for administrator access. The separate Fan Boost edition requests authorization only after you start and confirm a session. A fixed hold has no session timer. Its RPM is fixed at launch and checked against every fan’s limits. Temperature curves expire after 30 minutes. Both modes require a continuing heartbeat and attempt to release control on Stop, sleep, disconnect, invalid telemetry or serious thermal pressure. Never start the app, a relay or an adapter with sudo.
- The app is unsandboxed. There is no independent security audit. AI assistance was used substantially in development, including implementation, documentation and tests. Review the relevant source before trusting a local credential or building the optional privileged component.

## Trust boundaries for reviewers

| Boundary | What to review | Remaining exposure |
| --- | --- | --- |
| Local scheduling | [Store](Sources/Policy.swift), [engine](Sources/Engine.swift), [protocol](Docs/Protocol.md) | The directory is private to one user. Other processes running as that user can change policy, signals, ports or binaries. A valid heartbeat is a liveness check, not authentication. |
| Optional [CPU launcher](Adapters/gpucoord.py) | Single-process batch commands under your own account | Briefly uses SIGSTOP and SIGCONT on its own child. A separate process checks child identity and attempts recovery on launcher loss. Simultaneous failure can leave a job stopped. Verify the PID before manually sending SIGCONT. Avoid interactive apps, GPU submitters, lock holders and time-critical tools. Never run as root. |
| Local HTTP | [Discovery](Sources/Discovery.swift), [keyed probe](Sources/Engine.swift), [relay](Adapters/relay.py) | No remote host setting or followed redirects. Any local process that occupies a trusted port may receive data. Browser checks do not authenticate native clients. Use SDK signals on untrusted hosts. |
| Optional integrations | [Adapters](Adapters), [compatibility](Docs/Adapters.md) | Wrappers run inside your engine or its environment. Source patchers change an explicitly selected checkout. Inspect changes before compiling. |
| Experimental fan build | [Consent and staging](Sources/BoostSession.swift), [helper entry](Helper/main.swift), [watchdog](Helper/Session.swift), [limits](Sources/FanControl.swift), [hardware I/O](Sources/Sensors.swift) | The helper is privileged. Its local checksum checks the staged file against the built app. It cannot establish trust in a replaced app. A crash, forced termination, stalled device or rejected write can prevent automatic handback. See [recovery](Docs/Thermals.md#stop-and-recover). |
| Releases | [Build](build.sh), [CI](.github/workflows/ci.yml), [packaging](.github/workflows/release.yml) | A checksum served beside an archive cannot establish its origin on its own. A GitHub attestation identifies the workflow and source revision of the listed artifacts. A Developer ID signature identifies the publisher. None of these checks certifies hardware safety. |

Read [Privacy and permissions](PRIVACY.md) for network destinations, local retention and removal. Keep optional integrations disabled until you trust the processes they talk to.

## 1.1 development preview

The optional updater downloads the selected edition only. It checks the GitHub asset digest and extracts regular files to a fresh directory, checks the Developer ID requirement for the app and team, asks Gatekeeper for an assessment, verifies the version and edition, and repeats verification before an atomic exchange on idle quit. It does not request elevation. Keep it disabled for Homebrew installations. Use the update test harness only with release archives from a trusted source.

Fleet requires explicitly selected, trusted SSH aliases. It enables neither remote login nor silent host key acceptance. No network discovery is performed. A trusted Mac or its local inference service can see any request sent there. Use equivalent servers and a non-sensitive test request first. A model name match alone cannot establish the integrity of a model or server.

### Update installation checks in 1.1.1

The app verifies the installed candidate again after atomic exchange. A failed check attempts to swap the predecessor back. If restoration fails the app preserves the predecessor and reports its location. Run the signed upgrade harness using copies of two genuine app versions of the same edition. No app in Applications is replaced by this test.

~~~sh
swiftc Sources/SignedUpdate.swift Tests/UpgradeTests.swift -o build/test-upgrade
build/test-upgrade "/path/to/old/Hot Load.app" 1.1.0 "/path/to/new/Hot Load.app" 1.1.1
~~~
