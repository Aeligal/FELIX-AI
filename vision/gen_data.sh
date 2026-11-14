#!/bin/bash
# Camera-model training data: one hidden Godot at a time (several at once get throttled by macOS).
# NOTE (2026-11-05): a hidden macOS window renders nothing (cap22-26 were 100% blank frames); main3d.gd now refuses to save blank
# frames and stops after 60 in a row. Generate on the laptop (its Godot window renders) or with a visible window.
# usage: gen_data.sh OUTDIR FRAMES_PER_RUN SEED...
out=$1; n=$2; shift 2
for s in "$@"; do
  open -W -g -j -n -a /Applications/Godot.app --args --path "$HOME/robot-ai/frc_sim" --disable-vsync --log-file "$out/log$s.txt" res://scenes/main3d.tscn -- --capture $n --out "$out/cap$s" --seed $s
done
