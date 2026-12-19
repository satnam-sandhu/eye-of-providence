# Eye of Providence

A fast, lightweight activity monitor for Apple Silicon Macs that answers one
question in two seconds: **why is this Mac hot or slow right now?**

Native Swift 6 + SwiftUI menu-bar agent. macOS 14+. Any Apple Silicon Mac
(M1–M5 and later). No third-party runtime dependencies, no telemetry, no sudo.

## Status

**M3 — Docker attribution.** The menu bar readout (`● CPU 38% · 61°`, neutral
dot when healthy, orange/red when elevated/high) and the 360 pt popover
(verdict line, four tiles with 5-minute sparklines, Top Consumers with the
Docker VM as one row and containers nested inline, battery strip) are live,
plus right-click menu (Pause sampling, Pause alerts 1 hour, Settings, Quit)
and Settings (menu bar display, live self-overhead, Copy diagnostics).

Docker integration talks the Engine HTTP API directly over the local Unix
socket (`~/.docker/run/docker.sock`, OrbStack/Colima/`/var/run` fallbacks).
Engine processes (VM + helpers) fold into one "Docker Desktop VM" row;
container children (compose service names) come from `/containers/json` +
per-container `stats?stream=true` streams that exist only while the popover is
open. Alerts land in M4, main window in M5.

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
