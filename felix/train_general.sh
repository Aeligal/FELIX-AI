#!/usr/bin/env bash
# Trains THE F.E.L.I.X. model: one network for any maze.
# Starts several headless simulators (no windows), trains on endless new random
# mazes (easy to hard), and stops when the exam - mazes and hand-made levels it
# never trained on - is passed (95 %), or after --minutes. The best model by exam
# is saved to models/felix_general.txt. Ctrl+C stops it (the best model is kept).
#
# Run from anywhere on the Mac (it needs Godot and the felix_sim folder):
#   ~/robot-ai/felix/train_general.sh                     # fresh training
#   ~/robot-ai/felix/train_general.sh --minutes 30        # time limit
#   ~/robot-ai/felix/train_general.sh --servers 4 --hidden 32,32 --seed 2
#   ~/robot-ai/felix/train_general.sh --watch ...         # show one of the simulators in a window
# Any other felix_agent option is passed on (e.g. --model models/try.txt).
set -u
cd "$(dirname "$0")"
GODOT=${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}
SIM=../felix_sim
servers=8 port=9101 watch=0 args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --servers) servers="$2"; shift 2 ;;
    --port) port="$2"; shift 2 ;;
    --watch) watch=1; shift ;;
    *) args+=("$1"); shift ;;
  esac
done

[ -x ./build/felix_agent ] || { echo "build first: cd $(pwd) && cmake -S . -B build && cmake --build build -j"; exit 1; }
[ -x "$GODOT" ] || { echo "Godot not found at $GODOT (set GODOT=/path/to/Godot)"; exit 1; }
[ -d "$SIM" ] || { echo "simulator folder $SIM not found"; exit 1; }

pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; }
trap cleanup EXIT
trap 'echo; echo "Stopping..."' INT

echo "Starting $servers simulators on ports $port-$((port + servers - 1)) ..."
mkdir -p logs
for ((i = 0; i < servers; i++)); do
  # --watch: the first simulator gets a window (it runs at full speed and gets 1/N of the episodes).
  if [ "$watch" -eq 1 ] && [ "$i" -eq 0 ]; then
    "$GODOT" --path "$SIM" -- --ai --spectate --bind 127.0.0.1 --port $((port + i)) > "logs/sim_$((port + i)).log" 2>&1 &
  else
    "$GODOT" --headless --path "$SIM" -- --ai --bind 127.0.0.1 --port $((port + i)) > "logs/sim_$((port + i)).log" 2>&1 &
  fi
  pids+=($!)
done
if [ "$watch" -eq 1 ]; then
  echo "Watching: the simulator on port $port has a window. Keep it open (closing it stops the training)."
fi
# Wait until every simulator is listening (at most 30 s).
for ((t = 0; t < 60; t++)); do
  ready=0
  for ((i = 0; i < servers; i++)); do
    grep -q "listening" "logs/sim_$((port + i)).log" 2>/dev/null && ready=$((ready + 1))
  done
  [ "$ready" -eq "$servers" ] && break
  sleep 0.5
done
[ "$ready" -eq "$servers" ] || { echo "only $ready of $servers simulators started; see logs/sim_*.log"; exit 1; }

./build/felix_agent --mode train --port "$port" --servers "$servers" ${args[@]+"${args[@]}"}
