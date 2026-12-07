#!/usr/bin/env bash
# Driver plan stage 5: start N Godot driver worlds (frc_sim/tests/driver_server.gd, ports 9500..), run
# felix_driver_ppo on them, stop the worlds at the end (also on Ctrl+C). Run from the felix folder:
#   ./driver_ppo.sh [--servers 7] [any felix_driver_ppo option]
#   default: --init models/driver/driver_dag2.txt --out models/driver/driver_ppo.txt --log logs/driver_ppo.csv
set -e
cd "$(dirname "$0")"
GODOT=${GODOT:-$(command -v godot || echo /Applications/Godot.app/Contents/MacOS/Godot)}
N=7
PORT=9500
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  [ "${args[$i]}" = "--servers" ] && N=${args[$((i + 1))]}
  [ "${args[$i]}" = "--port" ] && PORT=${args[$((i + 1))]}
done
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
for ((k = 0; k < N; k++)); do
  "$GODOT" --headless --path ../frc_sim --script res://tests/driver_server.gd -- --port $((PORT + k)) > /dev/null 2>&1 &
  pids+=($!)
done
sleep 3
mkdir -p logs
./build/felix_driver_ppo --init models/driver/driver_dag2.txt --out models/driver/driver_ppo.txt --log logs/driver_ppo.csv \
  --servers "$N" --port "$PORT" "$@"
