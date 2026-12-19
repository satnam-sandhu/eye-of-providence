# Eye of Providence

A fast, lightweight activity monitor for Apple Silicon Macs that answers one
question in two seconds: **why is this Mac hot or slow right now?**

Native Swift 6 + SwiftUI menu-bar agent. macOS 14+. Any Apple Silicon Mac
(M1–M5 and later). No third-party runtime dependencies, no telemetry, no sudo.

## Status

**M5 — main window (v1 feature-complete).** Everything from M0–M4 plus a
sidebar dashboard window (`Open Dashboard` at the bottom of the popover) with
six sections:

- **Overview** — verdict banner, four tiles, recent events (24 h), top consumers.
- **CPU** — total / heat-tier / load-average cards, 5 min–24 h charts with
  hover crosshair, per-core bars grouped by cluster (reads tier names and core
  counts from the kernel — e.g. "Super ×4" on M5), top consumers.
- **Memory** — pressure / used / compressed / swap cards; charts for used,
  swap, compressed and pressure state; top memory processes.
- **Disk** — capacity bar, available / strict free / Docker image allocated
  size cards, free-space and Docker-image charts.
- **Network** — host throughput from 64-bit interface counters (`NET_RT_IFLIST2`),
  download/upload charts, cumulative per-container network I/O.
- **Power & Thermal** — thermal state, hottest CPU die (SMC → HID), battery,
  charging watts, Low Power Mode, die-temperature / thermal-state /
  charging-power charts, and a "heat contributors" list.

Range picker: `5m · 1h · 6h · 24h` (raw 1 s samples → 10 s rollups → 1 min
rollups, all in memory). Window closes without stopping the menu bar agent.

The menu bar readout (`● CPU 38% · 61°`, neutral dot when healthy, orange/red
when elevated/high) and the 360 pt popover (verdict line, fallback alert
banner, four tiles with 5-minute sparklines, Top Consumers with the Docker VM
as one row and containers nested inline, footer with battery strip and
Open Dashboard) are live.

- **Alerts** fire only for sustained states: CPU culprit (≥ 85% of heat-tier
  cores for 5 min), thermal high (`serious`/`critical` or die ≥ 95 °C for
  2 min), memory pressure (warning for 2 min, critical immediately), disk low
  (< 10 GB or 10% free for 10 min, once per 24 h) and charging+warm (off by
  default). 15 s escalation dwell, 60 s clear, per-rule cooldown, one
  notification per 15 min, events kept 24 h in memory. If system notifications
  are unavailable or not permitted, alerts fall back to an in-app banner and
  an amber menu bar dot. Right-click → Pause alerts for 1 hour mutes them.
- **Settings**: General (menu bar display, Efficiency/Responsive cadence, pause
  in Low Power Mode, launch at login), Alerts (per-rule toggles, recent events,
  send test alert), Docker (engine/socket status, show containers toggle),
  About (live self-overhead, Copy diagnostics).
- **Docker**: Engine HTTP API directly over the local Unix socket
  (`~/.docker/run/docker.sock`, OrbStack/Colima/`/var/run` fallbacks). Engine
  processes fold into one row; container children come from `/containers/json`
  + per-container `stats?stream=true` streams that exist only while the popover
  is open.

Not yet built (deliberately deferred): disk read/write throughput sampling,
per-rail CPU/GPU power (macOS 27 blocks the public counters), GPU view,
notification history on disk, persistence across launches.

Core sampling: topology, CPU per core/tier, memory pressure/swap, thermal
state + SMC/HID die temperatures, disk (with Docker image allocated size),
battery/charging watts, top processes, in-memory history and self-overhead —
all in-process, no subprocesses.

Measured on M5 Air: core sampling 0.42% of one core at 1 Hz / 0.08% at 5 s
cadence, 11 MB footprint (probe); app 22 MB footprint idle with the popover
closed.

```bash
scripts/probe.sh --docker     # includes live Docker containers + stats (needs Docker running)
```

Development hooks (environment variables when launching the app binary):

- `EOP_AUTO_OPEN_POPOVER=1` — open the popover shortly after launch.
- `EOP_RENDER_POPOVER=/path/prefix` — sample for a few seconds, render the
  popover off-screen to `<prefix>-light.png` / `<prefix>-dark.png`, exit.
  Add `EOP_RENDER_ALERT=1` to include the fallback alert banner.
- `EOP_RENDER_DASHBOARD=/path/prefix` — render every dashboard section
  off-screen to `<prefix>-<section>.png`, exit.
- `EOP_ALERT_FAST=1` — shorten alert dwells/cooldowns for smoke tests.
- `EOP_DEBUG_LOG=1` — log alert delivery decisions to stderr (`EOP_ALERT …`).

## Build & run

```bash
scripts/build_app.sh            # release build → dist/Eye of Providence.app (ad-hoc signed)
open "dist/Eye of Providence.app"

scripts/probe.sh                # one live sample + sensor diagnostics for this Mac
scripts/probe.sh --json
scripts/probe.sh --watch 15 --interval 5000 --quiet   # self-overhead at menu-bar cadence

swift test                      # core unit tests
```

Requirements: Xcode 27 / Swift 6.4, macOS 14+ on Apple Silicon.

## What v1 will do

- **Menu bar**: `● CPU 38% · 61°` — neutral dot when healthy, amber/red when not.
- **Popover**: one-sentence verdict, four tiles (CPU, Memory, Thermal, Disk)
  with 5-minute sparklines, Top Consumers with the Docker VM as one row and
  containers nested inline, battery strip.
- **Docker**: Docker Engine API over the user's Unix socket; container stats
  streamed only while the popover is open; compose service names.
- **Alerts**: CPU culprit, thermal high, memory pressure, disk low.

See `THIRD_PARTY_NOTICES.md` for open-source references.

## Layout

```
Sources/
  CPrivateSensors/         C shim: runtime lookup of private sensor APIs
  EyeOfProvidenceCore/     topology, samplers, sensors, Docker client,
                           history ring buffers, verdict engine (no UI imports)
  EyeOfProvidenceApp/      menu bar agent, popover, settings
  eye-probe/               diagnostics CLI
Tests/EyeOfProvidenceCoreTests/
scripts/build_app.sh       bundle + ad-hoc sign → dist/
scripts/probe.sh
```
