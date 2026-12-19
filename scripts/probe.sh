#!/bin/bash
# Runs the eye-probe diagnostics CLI. Usage: scripts/probe.sh [--json]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
exec swift run -c release eye-probe "$@"
