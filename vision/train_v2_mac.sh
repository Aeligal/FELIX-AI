#!/bin/bash
# Camera model v2 on the Mac (COMMON_ITEMS_PLAN.md steps 3-4): render labelled frames with random common items, pack them,
# train on the Mac GPU (MPS). Each stage is skipped when its output already exists, so a rerun continues.
#   vision/train_v2_mac.sh [RUNS=5] [FRAMES_PER_RUN=10000] [MINUTES=600]
# Rendering opens a small always-on-top Godot window (top left): on macOS a covered or hidden window renders blank or at
# ~1 frame per few seconds. Logs: vision/logs/train_v2.out (the fleet screen shows it).
set -e
cd "$(dirname "$0")"
runs=${1:-5}; per=${2:-10000}; minutes=${3:-600}
godot=${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}
mkdir -p data/v2 logs models
seeds=()
for k in $(seq 1 "$runs"); do
  s=$((200 + k)); d=data/v2/cap$s; seeds+=("$d")
  if [ -f "$d/labels.jsonl" ] && [ "$(wc -l < "$d/labels.jsonl")" -ge "$per" ]; then continue; fi
  echo "$(date +%H:%M) render $d ($per frames)"
  "$godot" --path ../frc_sim --disable-vsync --always-on-top --resolution 320x240 --position 40,40 \
    res://scenes/main3d.tscn -- --capture "$per" --out "$PWD/$d" --seed "$s" --v2 > "logs/render_v2_$s.txt" 2>&1
  echo "$(date +%H:%M) rendered $(wc -l < "$d/labels.jsonl") frames"
done
if [ ! -f data/v2/pack/frames.npy ]; then
  echo "$(date +%H:%M) pack"
  .venv/bin/python pack_data.py data/v2/pack "${seeds[@]}"
fi
echo "$(date +%H:%M) train $minutes min"
.venv/bin/python -m camnet.train_v2 data/v2/pack models/camnet_v2.pt --minutes "$minutes" --resume
