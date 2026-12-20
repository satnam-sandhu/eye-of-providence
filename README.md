<p align="center">
  <img src="docs/icon.png" width="140" alt="Eye of Providence app icon">
</p>

# Eye of Providence

**A fast, lightweight activity monitor for Apple Silicon Macs that answers one question in two seconds: _why is this Mac hot or slow right now?_**

Native Swift 6 + SwiftUI menu-bar agent for macOS 14+. No Electron, no web views, no third-party runtime dependencies, no sudo, no telemetry. Built first for a fanless MacBook Air running a Docker Desktop stack (ClickHouse, Temporal, Postgres, migrations) — where Activity Monitor shows one anonymous "Virtual Machine" process and hides everything that actually matters.

<p>
  <img src="docs/screenshots/popover-dark.png" width="300" alt="Menu bar popover — dark mode">
  <img src="docs/screenshots/popover-light.png" width="300" alt="Menu bar popover — light mode">
</p>

![Dashboard overview](docs/screenshots/dashboard-overview.png)

![Dashboard CPU](docs/screenshots/dashboard-cpu.png)

More screenshots: [Memory](docs/screenshots/dashboard-memory.png) · [Disk](docs/screenshots/dashboard-disk.png) · [Network](docs/screenshots/dashboard-network.png) · [Power & Thermal](docs/screenshots/dashboard-powerThermal.png)

---

## Why

On Apple Silicon, Docker Desktop runs every container inside one Linux VM. When ClickHouse or a migration pegs the CPU, Activity Monitor shows `com.apple.Virtualization.VirtualMachine` at the top and nothing else. Existing open-source monitors are either **host-only** (Stats, AirStats, macmon, mactop) or **container-only** (Gantry, ContainerDesktop, Davit) — none fold the Docker VM, its containers, memory pressure, thermal state and battery charging into one glanceable, culprit-first view.

Eye of Providence does:

- **Menu bar**: `● CPU 38% · 61°` — neutral grey dot when everything is calm, orange/red only when sustained conditions need attention. Fixed-width digits, no layout jitter.
- **Popover**: one-sentence verdict, four tiles (CPU, Memory, Thermal, Disk) with 5-minute sparklines, **Top Consumers with the Docker Desktop VM as one row and containers nested inline**, battery/charging strip, and an **Open Dashboard** link.
- **Dashboard window**: six sections — Overview, CPU, Memory, Disk, Network, Power & Thermal — with `5m · 1h · 6h · 24h` range charts and a shared hover crosshair.
- **Alerts**: sustained-state notifications only, with dwell, cooldowns and a global rate limit. If system notifications are unavailable, alerts fall back to an in-app banner + amber menu-bar dot.

## Features (v1.0.0-rc.1)

### Menu bar & popover

- Verdict line with deterministic templates: `All good · quiet for 5 min`, `Warm: clickhouse 280% for 6 min`, `Sluggish risk: memory pressure warning · swap 3.2 GB`, `Hot: 91° · Docker Desktop VM 412% · charging`, `Disk tight: 6 GB free · Docker image 38 GB`.
- 2×2 tiles with state dot + word (never colour-only):
  - **CPU** — total % (Activity Monitor normalized) + 1 m / 5 m averages; colour driven by sustained **heat-tier** saturation.
  - **Memory** — OS pressure word (`Normal / Warning / Critical`), used of total, swap when present.
  - **Thermal** — typical CPU die temperature in °C (mean of the hotter half of the CPU die sensors; the hottest single sensor, overall average, sensor count and source are in the tooltip) + `thermalState` word + heat-tier load; gracefully shows `—` when no sensor answers. This is **on-die silicon temperature**, not chassis surface temperature — 85–100 °C on the die under load is normal on Apple Silicon while the aluminium case is much cooler.
  - **Disk** — Finder-style free space, total, and Docker's virtual disk image size (allocated bytes, not the sparse apparent size).
- **Top Consumers** ranked by 1-minute average CPU, grouped by app (helpers fold in, real app icons) with engine processes folded into a single **Docker Desktop VM** row. Containers (compose service names) are nested inside, expanded automatically when Docker is the top consumer, capped at 3 visible + `+N`. Quiet state (< 2% everywhere) collapses to one calm line.
- Right-click menu: Pause sampling, Pause alerts for 1 hour, Settings…, Quit.

### Docker attribution

- Talks the **Docker Engine HTTP API directly over the user's Unix socket** — no `docker` CLI, no shelling out, no root. Socket discovery order: `$DOCKER_HOST` (unix only), `~/.docker/run/docker.sock`, `~/.orbstack/run/docker.sock`, `~/.colima/default/docker.sock`, `/var/run/docker.sock`.
- `GET /containers/json` for the running list (compose service/project labels), then one `GET /containers/{id}/stats?stream=true` stream per container, **opened only while the popover is open** (cached values paint instantly on the next open).
- Parses chunked transfer encoding + streaming JSON, CPU% with Docker's own formula, memory minus inactive file cache, network and block I/O, PIDs.
- Host-side detection folds Docker Desktop / OrbStack / Colima / Rancher Desktop processes (and the generic `Virtualization.framework` VM when an engine is present) into one row, so it works even when the socket is unreachable.

### Alerts

| Rule | Fires when | Dwell | Cooldown | Default |
|---|---|---|---|---|
| CPU culprit | A group uses ≥ 85% of heat-tier core capacity | 5 min | 30 min, re-arms after clearing for 10 min | On |
| Thermal high | `thermalState` serious/critical or typical CPU die ≥ 100 °C (104 °C fanned) | 2 min | 30 min | On |
| Memory pressure | OS pressure `warning`, or `critical` immediately | 2 min / 0 | 30 min | On |
| Disk low | < 10 GB or < 10 % free | 10 min | once per 24 h while still low | On |
| Charging + warm | Charging and thermal ≥ fair or typical CPU die ≥ 82 °C (90 °C fanned) | 10 min | 60 min | Off |

- At most **one notification every 15 minutes** across all rules; highest severity first.
- Events are kept in memory for 24 h and shown in the popover fallback banner, Settings → Alerts, and the dashboard Overview.
- Clicking a notification opens the popover.

### Dashboard window

- **Overview** — verdict banner, four tiles, recent events, top consumers.
- **CPU** — total / heat-tier / load-average cards, total-CPU and heat-tier charts, **per-core bars grouped by performance cluster** (tier names and core counts come from the kernel), top consumers.
- **Memory** — pressure / used / compressed / swap cards; charts for memory used, swap, compressed and pressure state; **Memory leaders** grouped by app and ranked by physical footprint (Docker's VM shows its reserved guest RAM, e.g. ~8.4 GB, not its much smaller RSS). Memory-pressure verdicts and alerts name the biggest holder — and when it is Docker, explain the reservation: `Sluggish risk: memory pressure warning · swap 4.5 GB — Docker VM: 7.7 GB limit, containers use 2.0 GB`. A **Docker VM · memory** card compares the VM's host footprint, its configured memory limit (`GET /info` → `MemTotal`) and what the containers actually use in-VM, with a hint to lower Docker Desktop's memory limit when containers use under half of it.
- **Disk** — capacity bar, available / strict-free / Docker-image cards, free-space and Docker-image charts, **host disk read/write throughput** charts (MB/s from `IOBlockStorageDriver` statistics), and **Top disk writers** with each process's current read/write rate from `proc_pid_rusage` deltas.
- **Network** — host download/upload from 64-bit interface counters, rate charts, cumulative per-container network I/O from the Docker stats stream.
- **Processes** — searchable, sortable explorer (CPU / Memory / Disk / Name) over every process sampled: name, PID, CPU% (100% = one core), **rolling AVG 1M / AVG 5M CPU columns** (tracked while the app runs), physical footprint and current disk read/write rates; top 150 matches shown. **Group by app** toggle folds helpers into their app (real icons, summed CPU / footprint / disk, process count). Sampled at 5 s in menu-bar mode, 1 s while the popover is open.
- **Power & Thermal** — thermal state (`thermalState`, the primary heat signal), typical CPU die temperature (hotter-half mean; hottest single sensor, sensor count and source in the detail line), battery, charging watts, adapter watts, Low Power Mode, **fan RPM** (shown only on fanned Macs), **GPU utilization, memory and die temperature** (IOAccelerator `Device Utilization %`, in-use/allocated memory; typical GPU die temperature from SMC `Tg*`/`Tf*` sensors read every ~4 s), whole-Mac system power from SMC `PSTR` where the firmware exposes it, die-temperature / thermal-state / charging-power charts, and a **Heat contributors right now** list (top CPU culprits, GPU when ≥ 20% utilized, and charging). The fanless vs fanned thermal profile is chosen automatically from the SMC fan count (`FNum`); a missing SMC key falls back to the conservative fanless profile.

### Settings

- **General** — menu bar display (CPU + temp / **CPU sparkline + temp** / CPU / temp / dot only), cadence (Efficiency 1 s open · 5 s hidden, or Responsive 0.5 s · 3 s), pause in Low Power Mode, **thermal profile override** (Automatic from SMC fan count, or force Fanless 82/100 °C / Fanned 90/104 °C for calibration), **advanced thermal override** (numeric 70–115 °C override for the thermal-high typical-CPU-die threshold, applied to status and alert; blank = profile default), **pinned group** (custom group name + comma-separated process names — e.g. `Helix stack`: `helix, rust-analyzer, cargo, rustc, rustc_driver` — folded into one Top Consumers row and used by verdicts/CPU alerts), launch at login.
- **Alerts** — per-rule toggles, notification availability, recent events, **Send test alert**.
- **Docker** — engine/status/socket/running containers, show containers inside the VM row toggle.
- **About** — live self-overhead readout against the budget, **Copy diagnostics**, and **Copy 1 h report** (plain-text session summary from in-memory history).

## Install

Requirements: Apple Silicon Mac (M-series), macOS 14 Sonoma or later. No Xcode needed for the one-line install; building from source needs Xcode 27 / Swift 6.4 (Xcode 16+ likely works; developed with Swift 6.4).

### One-line install

```bash
curl -fsSL https://raw.githubusercontent.com/satnam-sandhu/eye-of-providence/main/scripts/install.sh | bash
```

This downloads the latest [release](https://github.com/satnam-sandhu/eye-of-providence/releases/latest), installs `Eye of Providence.app` into `/Applications` (quitting any running copy first, removing the quarantine flag) and launches it.

Want to build from source instead of downloading the prebuilt release? Pass `--source`:

```bash
curl -fsSL https://raw.githubusercontent.com/satnam-sandhu/eye-of-providence/main/scripts/install.sh | bash -s -- --source
```

(Other flags: `--no-open` installs without launching; `--help` prints usage.)

### From a checkout (build from source)

```bash
git clone https://github.com/satnam-sandhu/eye-of-providence.git
cd eye-of-providence
scripts/install.sh          # builds release, installs to /Applications, launches
```

Or build and run without installing:

```bash
scripts/build_app.sh        # → dist/Eye of Providence.app (ad-hoc signed)
open "dist/Eye of Providence.app"
```

The build script ad-hoc signs the bundle (required for a menu bar item). On first launch a one-time welcome dialog explains the menu bar dot, popover, notification prompt/fallback, and the right-click menu. macOS then asks for notification permission — allow it for system alerts; if you decline, alerts still appear as an in-app banner and turn the menu bar dot amber.

> The release zip is ad-hoc signed, not notarized. The install script clears the quarantine flag for you; if you download the zip manually, right-click → **Open** the first time (or run `xattr -dr com.apple.quarantine "/Applications/Eye of Providence.app"`).

> A macOS menu bar can only hold so many items — if you don't see the `● CPU …` item, check the menu bar overflow / Bartender-style tools.

## Usage

- **Left-click** the `●` item to open the popover. **Right-click** for Pause sampling, Pause alerts for 1 hour, Settings and Quit.
- **Click any tile in the popover** (CPU, Memory, Thermal, Disk) to open the Dashboard on that section; the footer link opens Overview.
- **Opt-in actions (right-click, always confirmed)**: right-click a container row under the Docker VM → **Pause Container…** / **Resume Container…** (Docker `POST /containers/{id}/pause|unpause`; paused containers stay listed as `· paused` with their stats streams closed until resumed) or **Stop Container…** (Docker `POST /containers/{id}/stop?t=20`, graceful SIGTERM); right-click an app row in Top Consumers → **Quit “App”…** (asks the app to quit normally like ⌘Q). Nothing ever happens without the confirmation dialog; Docker VM/system rows have no quit action.
- The popover samples at 1 s while open and 5 s when only the menu bar is visible (Responsive: 0.5 s / 3 s). Sampling pauses while the display sleeps, and optionally in Low Power Mode.
- **Open Dashboard** at the bottom of the popover opens the window; closing it leaves the menu bar agent running.
- Verify notifications anytime with **Settings → Alerts → Send test alert**.

### Reading the numbers

- **CPU tile** (`CPU 38%`) is normalized **0–100% across all logical cores**, like Activity Monitor's overall CPU figure.
- **Top Consumers, process rows, container rows, verdicts and alerts** use **100% = one fully busy core**, the same convention as Docker stats and Activity Monitor's per-process column. A 10-core M5 Air therefore tops out at **1,000%** — `clickhouse 616%` means ClickHouse is using about 6.2 of the 10 cores. Host groups and container children both show a **trailing 1-minute average**; hover the list for the unit reminder.
- Docker's streaming stats occasionally jitter above the core count (e.g. 1,111% on a 10-core machine). The parser clamps the CPU ratio to the online vCPU count, so values can never exceed cores × 100%.
- **Memory rows use physical footprint** (`ri_phys_footprint` — private + compressed + IOKit), the same figure Activity Monitor shows, not RSS. That matters for Docker's VM: ~2.3 GB RSS vs **~8.4 GB footprint** (its reserved guest RAM); container rows inside the Docker group show in-VM cgroup usage instead.
- **Temperatures are °C** and measure **on-die silicon** (junction), not the aluminium chassis: 85–100 °C on the die under load is normal while macOS reports `thermalState` `fair`/`nominal` and the case feels only warm. The headline is the *typical* CPU die temperature (mean of the hotter half of the die sensors); the hottest single sensor, average, sensor count and source (SMC/HID) are in the tooltip and dashboard detail line. macOS `thermalState` is the primary throttling/heat signal.

## Privacy & footprint

- **No telemetry, no network access.** The only socket the app talks to is the local Docker Engine Unix socket. No update checker.
- **History storage**: 1 s samples (last 10 min), 10 s rollups (6 h), 60 s rollups (24 h) and 5-minute rollups (7 days) live in fixed-size in-memory ring buffers (a few MB). **Completed 5-minute rollups and alert events are persisted to a small SQLite database** at `~/Library/Application Support/Eye of Providence/history.sqlite` (WAL mode; 30-day retention on disk, last 7 days loaded into memory at launch) so the `7d` range and alert history survive restarts. Delete that file to reset persisted history. Finer-grained 1 s / 10 s / 60 s history still resets on quit.
- **No sudo, no privileged helper, no kernel extension.**

Measured on a MacBook Air M5 (16 GB, macOS 27.2.1), display awake, fresh process:

| Scenario | CPU (one core = 100%) | Physical memory footprint |
|---|---|---|
| Sampling engine, 1 Hz (`eye-probe --watch 10`) | 0.39% | 4.9 MB |
| Sampling engine, 5 s cadence (`--watch 15 --interval 5000`) | 0.10% | 4.8 MB |
| **App, menu-bar only, 5 s cadence** | **0.35–0.37%** | **22–23 MB** |
| App, menu-bar only, after the popover has been opened once | ~0.35% | ~33 MB |
| App, popover open (interactive, released again on close) | ~0.7–1.1% | ~60–66 MB |
| App while the display is asleep | 0% (sampling paused) | — |

**Steady-state budget: under 0.5% of one core and under 30 MB footprint in menu-bar mode** — measured 0.35–0.37% and 23 MB. Interactive surfaces (popover open) cost more while you are looking at them; closed windows and the closed popover tear down their SwiftUI trees.

What keeps it light:

- Process identities are resolved through LaunchServices **once per process** and cached (re-resolving every tick was the single biggest cost — ~25 ms/tick before v0.1.2).
- SMC die temperatures are re-read at most every 2 s; the IORegistry battery read is cached for 10 s.
- The menu bar text is refreshed at most every 10 s (2 s while the popover is open); dot colour changes are instant. Re-laying out the `NSStatusItem` every tick was the second-biggest cost.
- Docker container stats stream only while the popover is open and are coalesced into the 1 Hz UI tick instead of publishing per stream message.
- Window history is downsampled to ≤ 240 points per chart regardless of range, and closed dashboard/settings windows release their views.
- Sampling pauses while the display sleeps, and optionally in Low Power Mode.

## How it works

Everything is sampled in-process — no `top`, `ps`, `powermetrics`, `vm_stat` or `docker` subprocesses.

| Data | Source |
|---|---|
| Chip topology & performance tiers | `sysctl hw.model`, `hw.nperflevels`, `hw.perflevelN.{name,physicalcpu,logicalcpu}` (never hardcoded: M5 reports `Super` + `Efficiency`, M1–M4 report `Performance` + `Efficiency`) |
| CPU per core / per tier / heat tier | Mach `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` tick deltas |
| Load average | `getloadavg` |
| Memory used / compressed / cached / swap / pressure | `host_statistics64(HOST_VM_INFO64)`, `sysctl vm.swapusage`, `sysctl kern.memorystatus_vm_pressure_level` |
| Thermal state | `ProcessInfo.thermalState` + `com.apple.system.thermalpressurelevel` |
| CPU die temperature | Provider chain: curated AppleSMC `flt ` die keys per chip family + key enumeration → `IOHIDEventSystemClient` temperature services → `thermalState` only (`—`) |
| Battery, charging watts, adapter | `IOPowerSources` + `AppleSmartBattery` registry (hidden automatically on desktops) |
| Disk capacity & Docker image | `statfs` every tick; Finder-style available capacity and Docker's `Docker.raw` allocated size refreshed on popover open / every 60 s |
| Host processes | `proc_listallpids`, `proc_pid_rusage` (mach timebase converted), `proc_name`, `proc_pidpath`; icons via `NSWorkspace` |
| Network | `sysctl NET_RT_IFLIST2` 64-bit interface counters |
| Docker containers | Docker Engine HTTP API over the local Unix socket (chunked streaming stats) |
| Self-overhead | `getrusage` + `proc_pid_rusage` physical footprint |

Private/undocumented interfaces (`AppleSMC`, `IOHIDEventSystemClient`, later IOReport) live in one tiny C target (`CPrivateSensors`) and are resolved at runtime with `dlopen`/`dlsym`, so a missing symbol on a future macOS can never stop the app from launching — the sensor simply reports `—`.

### Portability across Apple Silicon

Designed for any M-series Mac (M1–M5+, Air/Pro/mini/Studio/Mac Pro, fanless or fanned, 8–512 GB, with or without battery):

- Topology is read from the kernel (`hw.perflevel*`); tier 0 is treated as the heat tier.
- Every sensor value is optional and missing dependent UI hides itself (no battery strip on desktops, `—` when no temperature sensor answers).
- Thermal thresholds come in fanless and fanned profiles.
- `eye-probe` prints a full capability report on any Mac so portability can be checked in one command.

Verified so far on a MacBook Air M5 (macOS 27.2.1). M1 and other chips rely on the runtime provider chain; run `scripts/probe.sh` and share the report if something looks off.

## Architecture

```
Sources/
  CPrivateSensors/           C shim: AppleSMC read-only client, IOHID temperature services,
                             thermal pressure (dlopen/dlsym + IOKit)
  EyeOfProvidenceCore/       No AppKit/SwiftUI imports — headless & unit-testable
    Topology/                sysctl discovery, performance tiers
    Sensors/                 CPU, memory, thermal, disk, battery, network samplers
    SensorKit/               SMC → HID temperature provider chain, SMC codec
    Processes/               libproc process sampling, self-overhead tracker
    Docker/                  socket locator, HTTP/1.1 over Unix socket, chunked decoder,
                             streaming JSON extractor, stats parser, process matcher
    History/                 ring buffers, 10 s / 60 s rollups, chart range queries
    Verdict/                 status thresholds + dwell/hysteresis, culprit tracker,
                             verdict templates, formatters
    Alerts/                  five alert rules, cooldowns, global rate limit, event log
    Diagnostics/             eye-probe report types, Docker probe
  EyeOfProvidenceApp/        Menu bar agent (NSStatusItem + NSPopover), SwiftUI views,
                             DockerService, NotificationService, settings & dashboard windows
  eye-probe/                 Diagnostics CLI
Tests/EyeOfProvidenceCoreTests/   106 Swift Testing tests in 24 suites
Resources/
  AppIcon-source.png         square 1024 artwork (drawn by scripts/draw_icon.swift)
  AppIcon.icns               macOS app icon embedded in the bundle
  AppIcon-1024.png           rounded master icon
scripts/
  build_app.sh               swift build → .app bundle → ad-hoc codesign
  install.sh                 one-line installer (release zip, or build from source in a checkout)
  probe.sh                   swift run -c release eye-probe
  draw_icon.swift            draws the square icon artwork in code (no external tools)
  make_icon.swift/.sh        rounded macOS squircle mask + .icns + docs/icon.png
```

## Development

```bash
swift test                                   # 106 tests
scripts/build_app.sh [debug|release]
scripts/install.sh [--no-open]

scripts/probe.sh                             # live sample + topology + sensor diagnostics
scripts/probe.sh --json                      # machine-readable (archive/diff across Macs)
scripts/probe.sh --docker                    # + Docker containers & stats (~2.5 s)
scripts/probe.sh --watch 15 --interval 5000 --quiet   # self-overhead at menu-bar cadence
```

Development hooks (environment variables when launching the app binary):

- `EOP_AUTO_OPEN_POPOVER=1` — open the popover shortly after launch.
- `EOP_RENDER_POPOVER=/path/prefix` — sample for a few seconds and render the popover off-screen to `<prefix>-light.png` / `<prefix>-dark.png`, then exit. Add `EOP_RENDER_ALERT=1` to include the fallback alert banner.
- `EOP_RENDER_DASHBOARD=/path/prefix` — render every dashboard section off-screen, then exit. (These produce the screenshots above.)
- `EOP_ALERT_FAST=1` — shorten alert dwells/cooldowns for smoke tests (e.g. with `yes > /dev/null` workers).
- `EOP_DEBUG_LOG=1` — log alert delivery decisions to stderr (`EOP_ALERT …`).
- `EOP_PROFILE=1` — print per-sampler timings to stderr.

## Roadmap

### v0.2 — fidelity & polish

- [x] **Disk I/O throughput (host)** — read/write rates chart in the Disk section from block-storage driver statistics.
- [x] **Per-process disk bytes** — per-process read/write rates from `proc_pid_rusage` deltas; Top disk writers card in the Disk section.
- [x] **Fanless detection & fan RPM** — SMC `FNum` picks the fanless/fanned thermal thresholds automatically; fan RPM card appears only on fanned Macs.
- [x] **Docker VM memory insight** — configured VM memory limit (`GET /info`) vs in-VM container usage, surfaced in the Memory section and memory verdicts.
- [x] **Thermal profile override** — Settings → General can force the fanless (82/100 °C) or fanned (90/104 °C) threshold set for calibration; Automatic uses the SMC fan count.
- [x] **Numeric thermal threshold override** — Settings → General → Advanced thermal override accepts a 70–115 °C value for the thermal-high typical-CPU-die threshold (fanless profile; fanned stays +4 °C), applied to thermal status and the thermal high alert. (Automatic per-chip calibration from field traces is still open.)
- [x] **GPU utilization & memory** — `Device Utilization %`, in-use and allocated memory from IOAccelerator; `eye-probe` prints them and Power & Thermal shows a GPU card.
- [x] **GPU die temperature & heat contributors** — typical GPU die temperature (hotter-half mean of SMC `Tg*`/`Tf*` GPU sensors, read on every other temperature tick); shown on the GPU card and as a Heat contributors row when the GPU is ≥ 20% utilized.
- [ ] **Per-rail power (CPU/GPU/ANE watts)** *(carried to v0.3)* — SMC `PSTR` whole-Mac power is wired where firmware exposes it (not exposed on the M5 Air under macOS 27); per-rail counters need AppleCLPC research since macOS 27 blocks the public IOReport energy channels.
- [ ] **Popover interactive footprint < 60 MB** *(carried to v0.3)* — trim the interactive peak by simplifying off-screen views / eager framework loading; add a regression budget check.
- [x] **Onboarding** — one-time first-run welcome dialog explaining the menu bar readout, popover, notification permission + fallback banner, and right-click menu.
- [x] **Dashboard deep-links** — clicking a popover tile (CPU, Memory, Thermal, Disk) opens the dashboard on that section.
- [x] **Menu bar sparkline** option — "CPU sparkline + temperature" display draws a mini CPU trend (last 30 samples, 0–100% scale) in the status item, neutral when healthy and orange/red when elevated.

### v0.3 — history & insight

- [x] **SQLite history persistence** — completed 5-minute rollups and alert events are stored in `~/Library/Application Support/Eye of Providence/history.sqlite` (30-day retention on disk, last 7 days loaded into memory); the chart range picker gained **7d**.
- [x] **Process explorer** — searchable, sortable (CPU / Memory / Disk / Name) process table in the dashboard with PID, CPU%, rolling 1 m / 5 m averages, physical footprint and current disk R/W rates; optional **Group by app** mode aggregates helpers per app with icons.
- [x] **Safe actions from culprits** — right-click → Pause/Resume Container…, Stop Container… (confirmation dialog, Docker pause/unpause/stop) on container rows; right-click → Quit App… (normal terminate, confirmation) on host app rows. Never automatic.
- [x] **Session report** — Settings → About → **Copy 1 h report** copies a plain-text summary of the last hour from history: min / mean / max for CPU total, heat tier, memory used, compressed memory, swap, CPU die temperature, disk free, disk write and network download, plus alerts that fired in the window and the current verdict.
- [x] **Pinned culprit group** — Settings → General defines a group name and comma-separated exact process names; matching processes fold into one Top Consumers row (and feed the verdict / CPU culprit alert), e.g. "Helix stack: 380% for 6 min". One group in this release.

### v0.4 — more engines & integrations

- [ ] **Other container runtimes** — OrbStack, Colima, Rancher Desktop, and Apple's `container` runtime: adapters for container lists/stats behind the existing Docker models (socket discovery already covers OrbStack/Colima).
- [ ] **Widgets (WidgetKit)** — CPU/memory/thermal/verdict widgets fed by a sandboxed snapshot written by the app.
- [ ] **Shortcuts / App Intents / MCP** — expose "what's hot right now?" to scripts and coding agents over a local read-only interface.
- [ ] **Multi-Mac verification** — a documented probe matrix for M1–M5 (Pro/Max/Ultra, mini/Studio/Mac Pro) with fixture-based tests for each chip family.
- [ ] **Localization** — start with the UI strings extracted for translation.

### v1.0 — distribution

- [ ] Developer ID signing + notarization, opt-in Sparkle updates, GitHub Releases with a universal Apple Silicon `.dmg`/`.zip`.
- [ ] Homebrew cask.
- [ ] CI on macOS runners: `swift test`, app build, and off-screen UI render snapshots as artifacts.
- [ ] UI snapshots + VoiceOver/accessibility audit; more fixture tests.

### Non-goals

- No cloud dashboard, account, analytics or telemetry; no remote/SSH fleet management.
- No privileged helper, kernel extension, sudo requirement, or fan control.
- No Electron/WebView; no "AI" fluff; the monitor must never be the thing heating the Mac.
- Process/container actions only ever opt-in, never automatic.

## Known limitations

- **Private APIs can drift.** macOS 27 already froze the public IOReport energy channels (which is why v0.1 does not show per-rail CPU/GPU watts). Every private read goes through runtime lookup and optional values.
- **Fine-grained history is in memory** — 1 s / 10 s / 60 s charts reset on quit; only 5-minute rollups (7 days in-app, 30 days on disk) and alert events persist in SQLite for the `7d` range.
- **Interactive footprint peaks higher than idle**: menu-bar idle is 22–23 MB, ≈ 33 MB after the popover has been opened once, and around 60–85 MB while the popover, dashboard or Settings window is being rendered (closed windows release their views). Settings → About shows the *typical* self CPU (median of recent ticks) next to the *last tick*, because the tick that opens a window always includes that window's render cost. Diagnostics copied from the app exclude the app itself from the top-process lists and state both numbers.
- **Ad-hoc signed.** Built locally it runs fine; a copy downloaded from the internet needs right-click → Open (until v1.0 notarization). "Launch at login" may refuse an app running from `dist/`; install to `/Applications` first.
- **Die temperature is silicon, not chassis.** The app headlines the typical CPU die temperature (mean of the hotter half of the die sensors) rather than the single hottest diode, and lets macOS `thermalState` lead the "high" signal. Fanless die thresholds are 82 °C elevated / 100 °C high (fanned: 90 / 104 °C), first-pass values calibrated against one M5 Air; expect tuning on other chips.
- **No disk I/O throughput yet**, and network per-process is intentionally out of scope (would need private APIs).
- **Only verified on MacBook Air M5 / macOS 27.2.1** so far; M1 probe run pending.

## v1.0 readiness

Done: feature-complete v0.3 line (history persistence, 7d range, session report, confirmed actions, pinned group, process explorer with averages, numeric thermal override), 113 tests, GitHub Actions CI, stable release asset name for the one-line installer, changelog.

Needs external credentials / follow-up before a final `v1.0.0` tag:
- **Developer ID signing + notarization** — requires an Apple Developer ID certificate and notary credentials; the build currently ad-hoc signs and the installer strips quarantine. Once credentials exist: `codesign --options runtime --sign "Developer ID Application: …"`, `xcrun notarytool submit`, `xcrun stapler staple`.
- **Sparkle auto-updates** — add the SPM dependency + EdDSA-signed appcast fed by GitHub Releases (opt-in).
- **Homebrew cask** — submit a cask to a homebrew tap pointing at the notarized zip.
- **Per-rail CPU/GPU/ANE power** — blocked by macOS 27's IOReport entitlement for public energy counters; optional AppleCLPC research.
- **Automatic per-chip threshold calibration** — needs `eye-probe --json` reports from more M-series chips (M1–M4, Pro/Max/Ultra); the manual fanless/fanned profile + numeric override cover calibration meanwhile.

## Contributing

Issues and PRs are welcome — especially `eye-probe --json` reports from other Apple Silicon Macs (M1–M4, Pro/Max/Ultra, desktops), sensor-provider fixes for new macOS releases, and roadmap items. Run `swift test` before opening a PR; keep `EyeOfProvidenceCore` free of AppKit/SwiftUI imports.

## License

MIT — see [LICENSE](LICENSE).

Sensor-access knowledge and per-chip SMC key families were informed by the MIT-licensed open-source projects listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) (Stats, macmon, mactop, swift-soc-metrics, siliconscope, Gantry). No code from them is linked or vendored.
