#!/bin/bash
# Starts the F.E.L.I.X. Neural Explorer and opens it in the browser.
#   tools/explorer/start.sh              normal start
#   tools/explorer/start.sh --present    open straight in presentation mode (big labels)
# Any other options are passed to server.py (see: python3 tools/explorer/server.py --help).
# Read-only towards training: it only reads felix/logs and felix/models.
set -e
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

PRESENT=""
ARGS=()
for a in "$@"; do
  if [ "$a" = "--present" ]; then PRESENT="?present"; else ARGS+=("$a"); fi
done

# Refresh the code graph if source files changed since it was built (local, no API, ~20 s).
if command -v graphify >/dev/null 2>&1; then
  if [ ! -f graphify-out/graph.json ] || [ -n "$(find felix/src felix/include felix/tests felix/tools felix_sim/scripts \
       -newer graphify-out/graph.json -type f 2>/dev/null | head -1)" ]; then
    echo "[explorer] refreshing the code graph (graphify, code only)..."
    graphify extract . --code-only >/dev/null 2>&1 || echo "[explorer] graphify failed; using GDScript links only"
  fi
fi

PORT=8765
for ((i = 0; i < ${#ARGS[@]}; i++)); do [ "${ARGS[$i]}" = "--port" ] && PORT="${ARGS[$((i + 1))]}"; done
( sleep 1.2; open "http://127.0.0.1:${PORT}/${PRESENT}" ) &
exec python3 tools/explorer/server.py "${ARGS[@]}"
