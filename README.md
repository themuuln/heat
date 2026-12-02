# heat

Read your Mac's CPU temperature from AppleSMC — unprivileged, no root daemon, no telemetry — and let a tiny policy hold it down with Low Power Mode before it gets uncomfortable.

<img src="docs/panel.png" width="384" alt="heat menu bar dropdown: 72 °C core temperature, sparkline, agent chips, and launch-at-login switch">

## Quick start

```sh
git clone https://github.com/themuuln/heat
cd heat
./install.sh            # sensor binary, CLI, background guard

./install.sh --menu     # ...or add the SwiftUI menu bar app to that install
open ~/Applications/HeatMenu.app
```

`make install` and `make install-menu` do the same through the Makefile.

No Xcode handy? Every tagged release also ships a prebuilt universal `HeatMenu.zip` (arm64 + x86_64) with a `.sha256` alongside it on the [releases page](https://github.com/themuuln/heat/releases). It is unsigned — see [Troubleshooting](#troubleshooting) for the one-time `xattr` step. The CLI and guard still come from `./install.sh`; the zip only replaces the `--menu` step:

```sh
ditto -x -k HeatMenu.zip ~/Applications
xattr -dr com.apple.quarantine ~/Applications/HeatMenu.app
open ~/Applications/HeatMenu.app
```

`install.sh` raises a single macOS admin dialog, for the one privileged step (installing three exact `pmset` grants). Everything else lives in your home directory. Re-running it is safe.

## Requirements

- macOS 26 or later
- Xcode Command Line Tools (`xcode-select --install`) — clang for the sensor binary, swiftc for the app

No root daemon, no network access, no kernel extensions.

## What you get

### CLI

```sh
heat status          # read-only snapshot
heat status --json   # the scripted contract (see Data)
heat watch           # live samples, 10 s default (--interval)
heat watch --json    # newline-delimited JSON stream (--interval, --once)
heat guard           # one policy tick; what the background agent runs every 30 s
```

AppleSMC is opened without privileges and every key is enumerated (~2200 keys, `flt`/`sp78` decoded, 5–125 °C accepted). Signals:

- `cpu` — mean of the core sensors (`Tp*` performance, `Te*` efficiency); the policy signal, so a single spiking core does not trip the throttle.
- `max` — hottest core sensor.
- `cluster` — mean of `TC*` cluster sensors; used instead of `cpu` on chips without `Tp`/`Te`.
- `hotspot` — hottest of all temperature sensors, display only. VRM/SSD/panel sensors run hotter than the die and are not a safe throttle trigger.

If no sensor is readable, `heat status` falls back to reporting macOS's own `NSProcessInfo.thermalState`, and always shows the current Low Power Mode state.

### Menu bar app

One Swift file, no packages. `MenuBarExtra` shows the live core temperature in the menu bar; the dropdown is a 384 pt panel with a 30-minute sparkline rebuilt from the CSV log (no axes, dashed marks at the 85° throttle and 92° sleep thresholds, hover crosshair with an `HH:mm · 78°` readout), severity dots on the status badge and metric chips, and agent names as green-dot capsules.

Below that: a **Launch at login** switch (`SMAppService`) and the action rows with right-aligned key equivalents — `⌘ G` guard tick, `⌘ T` throttle, `⌘ R` restore, `⌘ L` open log, `⌘ Q` quit. Shortcuts fire while the panel is open; there is no global hotkey layer. Local notifications fire when the guard engages or releases Low Power Mode, with a one-time permission prompt.

The app is `LSUIElement` (no Dock icon) and streams from the CLI: it holds one long-lived `heat watch --json --interval 10` process instead of polling `status`, so each sample renders the moment it is printed, with no extra process spawns and no duplicated policy. Sensors are sampled every interval while agent detection and Low Power Mode state are refreshed in the background, which keeps a line around 0.07 s rather than re-running the whole `status` path. Opening the panel restarts the stream so the first frame is never stale.

`menu/build.sh` compiles arm64 and x86_64 slices with `swiftc -target` and `lipo`s them into one universal binary, so the same app runs on Apple silicon and Intel Macs. It is ad-hoc signed by `build.sh` (`codesign --sign -`), not Developer ID signed or notarized; see Troubleshooting if you moved it across machines.

### Guard

`install.sh` writes `com.themuuln.heat.guard` to `~/Library/LaunchAgents` and loads it: one `heat guard` tick every 30 s. Ticks are idempotent and stateless outside `state.json`, so restarts and re-installs never double-throttle.

## Policy

| condition | action |
|---|---|
| `cpu >= 85 °C` | `pmset -a lowpowermode 1` |
| `cpu <= 62 °C` held for 10 min | restore Low Power Mode |
| `cpu >= 92 °C` two ticks in a row | restore, then `pmset sleepnow` |
| same, but an agent CLI is running | sleep deferred, Low Power Mode forced on |
| sensor vanishes while throttling | restore (blind-safe) |

Agent detection is process-based, not hook-based: every tick inspects `argv[0]` of all processes for `claude`, `omp`, `pi`, `codex`, `gemini`, `aider`, `opencode`, `cursor-agent`, or install paths under `~/.omp`, `~/.pi`, `~/.claude`, `~/.opencode` — so a long run started outside a shell still counts. No per-tool configuration.

Low Power Mode is only ever *restored*, never cleared blindly: if it was already on before `heat` acted, `heat` never turns it off; if you turn it off yourself mid-cooling, `heat` drops ownership instead of fighting you.

## Configuration

Thresholds come from the environment — set them under `EnvironmentVariables` in the LaunchAgent, or export them for a manual run:

| variable | default | meaning |
|---|---|---|
| `HEAT_HOT_C` | `85` | throttle at or above this `cpu` temperature |
| `HEAT_COOL_C` | `62` | release at or below this temperature |
| `HEAT_COOL_HOLD` | `600` | seconds the release temperature must hold |
| `HEAT_SLEEP_C` | `92` | safety-sleep threshold |
| `HEAT_SLEEP_TICKS` | `2` | consecutive ticks above `HEAT_SLEEP_C` before sleeping |
| `HEAT_DEFER_AGENTS` | `1` | set `0` to ignore running agent CLIs |

## Data

`heat status --json` is the stable contract (the app consumes the same object from the stream, plus `ts`):

```json
{"cpu": 72.25, "max": 88.48, "cluster": 64.53, "hotspot": 88.48,
 "core_n": 33, "valid_n": 183, "agents": ["omp"],
 "lowpowermode": 0, "lp_owned": false,
 "policy": {"hot_c": 85.0, "cool_c": 62.0, "sleep_c": 92.0,
            "cool_hold": 600, "sleep_ticks": 2}}
```

`lowpowermode` is `1`/`0` (or `-1` unknown); `lp_owned` says whether `heat` set it. Temperatures are `null` when no sensor is available (exit status 1).

`heat watch --json` emits that same object once per line, flushed immediately, with one extra `"ts"` field holding a local ISO timestamp (`YYYY-MM-DDTHH:MM:SS`). Line-delimited JSON means `heat watch --json | jq .` or `while read -r line` works without a framing layer. `--interval` sets the sample period (default 10 s) and `--once` prints exactly one line and exits — `0` normally, `1` when no sensor is readable — which is the easiest way to poll from a script without spawning `status`. A closed pipe (the reader died) ends the stream quietly, and `SIGTERM` exits `0`.

```sh
heat watch --json --interval 2          # stream
heat watch --json --once | jq .cpu      # one sample
```

Every guard tick appends a row to `~/Library/Logs/heat/temperature.csv`. The log rotates at 4 MiB to `temperature.csv.1` (one previous file kept), so it never grows unbounded; the app reads only the tail it needs for the 30-minute chart.

```
timestamp,cpu,max,cluster,hotspot,lp,owned
2026-12-02T11:04:39,85.20,96.86,77.71,96.86,1,1
```

Pipe it to Grafana, a spreadsheet, or `gnuplot`. Guard stdout/stderr go to `~/Library/Logs/heat/guard.log` and `guard.err.log`.

The app also answers the `heat://` URL scheme — `open "heat://guard"`, `heat://throttle`, `heat://restore`, `heat://log`, `heat://login-on`, `heat://login-off` — from Shortcuts, Raycast, a Stream Deck, or any script. For shell-based tools, `~/bin/heat guard` and `heat status --json` work headless with no app running.

## Install locations

| what | where |
|---|---|
| CLI | `~/Library/Application Support/heat/heat`, symlinked as `~/bin/heat` |
| sensor helper | `~/Library/Application Support/heat/heat-sensors` |
| LaunchAgent | `~/Library/LaunchAgents/com.themuuln.heat.guard.plist` |
| sudoers grant | `/etc/sudoers.d/heat` (exactly three commands) |
| log | `~/Library/Logs/heat/temperature.csv` |
| app (`--menu`) | `~/Applications/HeatMenu.app` |

Bundle ids: `com.themuuln.heat.menu` (app), `com.themuuln.heat.guard` (agent).

## Uninstall

```sh
./uninstall.sh
```

Removes the LaunchAgent, `~/bin/heat`, the support directory, and the sudoers entry (one admin prompt). Logs are kept.

## Troubleshooting

- **`heat status` says "no sensor"** — run the helper directly to see what AppleSMC returns: `~/Library/Application\ Support/heat/heat-sensors` (JSON; `--keys` dumps every readable key). On Apple silicon it needs no privileges; a sandboxed terminal or a locked-down MDM profile can still block the IOKit connection.
- **"sudo: a password is required" / throttle never engages** — `/etc/sudoers.d/heat` is missing or has the wrong user. Re-run `./install.sh`; it regenerates and `visudo`-validates the file.
- **App won't open after downloading or moving it** — the release zip is unsigned: there is no Developer ID certificate and no notarization, so Gatekeeper quarantines the download. Clear the attribute and open it:
  ```sh
  xattr -dr com.apple.quarantine ~/Applications/HeatMenu.app
  open ~/Applications/HeatMenu.app
  ```
  The same applies after copying a locally built `HeatMenu.app` to another Mac. Verify a download first with `shasum -a 256 -c HeatMenu.zip.sha256`. Rebuilding locally (`cd menu && ./build.sh`) avoids quarantine entirely.
- **Readings look degraded or throttled constantly** — check `heat status` for a low `valid_n`; some VMs and fanless enclosures expose only a handful of sensors. The guard only acts on `cpu`/`cluster`, never on `hotspot`.

## Safety notes

- The only system changes are Low Power Mode (`pmset -a lowpowermode`) and, as a last resort, `pmset sleepnow`. No fan control, no `disablesleep`, no kernel code.
- Sleep is the final resort, only after `HEAT_SLEEP_TICKS` consecutive ticks above `HEAT_SLEEP_C`, and is deferred while an agent CLI runs so a long build is not killed mid-flight.
- If the sensor disappears while throttling, the guard restores Low Power Mode rather than leaving the machine throttled blind.
- Thresholds and grants are local files you can read and edit; nothing phones home.

## Architecture

- `smc.c` → `heat-sensors`: opens AppleSMC unprivileged, enumerates keys, prints JSON.
- `heat`: a single Python 3 CLI with three subcommands; holds the policy, CSV logging, agent detection, and state.
- `menu/HeatMenu.swift`: one SwiftUI file built by `menu/build.sh` into a universal `menu/HeatMenu.app`; consumes the `heat watch --json` stream, never duplicates policy.
- `install.sh` / `uninstall.sh`: home-directory install plus one admin dialog for the sudoers grant.

That split keeps the tested part (policy) in one script and the UI disposable: the CLI and guard work with or without the app.

## Tests

```sh
make test        # python3 tests/run.py
```

25 black-box policy tests run against a fake sensor binary, fake `pmset`, fake `sudo`, and fake `ps`: promote/cool/restore, hold reset, pre-existing Low Power Mode, user override, safety-sleep streak, agent-defers-sleep, sensor loss, no-sensor idle, CSV write, and status output. CI builds the sensor binary and the app on macOS as well (`.github/workflows/test.yml`), and pushes of a `v*` tag build the universal app, zip it, hash it, and attach `HeatMenu.zip` + `HeatMenu.zip.sha256` to the GitHub release (`.github/workflows/release.yml`).

## License

MIT — see [LICENSE](LICENSE).
