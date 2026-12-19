#!/bin/bash
# Builds Eye of Providence, installs it into /Applications and opens it.
# Usage: scripts/install.sh [--no-open]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="/Applications/Eye of Providence.app"

"$ROOT/scripts/build_app.sh" release

# Quit a running copy (from /Applications or dist) before replacing it.
osascript -e 'tell application id "local.eyeofprovidence.monitor" to quit' >/dev/null 2>&1 || true
pkill -f "Eye of Providence.app/Contents/MacOS/EyeOfProvidenceApp" >/dev/null 2>&1 || true
sleep 1

rm -rf "$DEST"
ditto "$ROOT/dist/Eye of Providence.app" "$DEST"
xattr -dr com.apple.quarantine "$DEST" >/dev/null 2>&1 || true

echo "Installed: $DEST"

if [[ "${1:-}" != "--no-open" ]]; then
    open "$DEST"
    echo "Launched Eye of Providence (look for the ● dot in the menu bar)."
fi
