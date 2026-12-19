# Eye of Providence

A fast, lightweight activity monitor for Apple Silicon Macs that answers one
question in two seconds: **why is this Mac hot or slow right now?**

Native Swift 6 + SwiftUI menu-bar agent. macOS 14+. Any Apple Silicon Mac
(M1–M5 and later). No third-party runtime dependencies, no telemetry, no sudo.

## Status

**M0 — scaffold & probe.** Topology discovery and the agent shell are wired;
samplers land in M1, popover UI in M2, Docker container attribution in M3.

## Build & run

```bash
scripts/build_app.sh            # release build → dist/Eye of Providence.app (ad-hoc signed)
open "dist/Eye of Providence.app"

scripts/probe.sh                # diagnostics for this Mac
scripts/probe.sh --json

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
