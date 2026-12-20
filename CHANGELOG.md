# Changelog

## v1.0.0-rc.1 (pre-release)
- Release-candidate packaging of v0.3.8; README v1.0 readiness checklist; no functional regressions.
- Bundle version `1.0.0-rc.1` (ad-hoc signed, not notarized yet).

## v0.3.x
- **0.3.8** — numeric thermal-high override (70–115 °C) applied to status + alert; GitHub Actions CI.
- **0.3.7** — process explorer rolling AVG 1M / AVG 5M CPU columns.
- **0.3.6** — process explorer "Group by app" (helpers folded into apps with icons, summed CPU/memory/disk).
- **0.3.5** — Processes explorer: search, sort by CPU / Memory / Disk / Name, footprint, disk R/W.
- **0.3.4** — pinned culprit group (custom name + comma-separated process names; verdict/alert aware).
- **0.3.3** — opt-in Pause / Resume container actions (Docker pause/unpause), paused rows stay visible.
- **0.3.2** — opt-in confirmed actions: Stop Container (Docker stop), Quit App (normal terminate).
- **0.3.1** — Session report (`Copy 1 h report`): min / mean / max metrics + alerts.
- **0.3.0** — SQLite persistence for 5-minute rollups (30 d disk / 7 d loaded) + alert events; `7d` chart range.

## v0.2.x
- **0.2.5** — GPU die temperature (typical), GPU heat contributor, optional SMC `PSTR` system power; v0.2 complete.
- **0.2.4** — menu bar CPU sparkline option; thermal profile override (Auto / Fanless / Fanned).
- **0.2.3** — fix blank Settings window (SwiftUI Settings scene now hosts the real SettingsView).
- **0.2.2** — GPU utilization & memory (IOAccelerator); one-time first-run onboarding.
- **0.2.1** — per-process disk read/write rates + Top disk writers; popover tiles deep-link to dashboard sections.
- **0.2.0** — Docker VM memory insight (limit vs container usage), SMC fanless detection + fan RPM, host disk throughput charts.

## v0.1.x
- **0.1.6** — memory attribution uses physical footprint (`ri_phys_footprint`; fixes Docker VM 8.4 GB under-reporting), Memory leaders, memory verdict names biggest holder.
- **0.1.5** — diagnostics polish (exclude self from top lists, typical vs last-tick self CPU); memory warning outranks cool-die fair thermal.
- **0.1.4** — clamp container CPU% to core capacity; container rows 1-minute average; document CPU units.
- **0.1.3** — headline typical CPU die temperature (hotter-half mean); recalibrated thermal thresholds (82/100 fanless, 90/104 fanned).
- **0.1.2** — ~3× lower steady-state CPU (identity caching, menu bar redraw throttling, lazy/released popover & windows, coalesced Docker updates, chart downsampling, cached slow sensors).
- **0.1.1** — vector-drawn app icon embedded in bundle.
- **0.1.0** — first release: menu bar popover (verdict, four tiles, sparklines, Top Consumers with Docker tree, battery strip), Docker Engine API attribution, alerts + events, six-section dashboard window, `eye-probe`, 106 tests.
