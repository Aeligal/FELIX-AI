#!/usr/bin/env bash
# F.E.L.I.X. setup (macOS / Linux): finds Godot, builds the AI, and adds two short names to your shell:
#   godot  = your Godot 4.7 program
#   felix  = felix/build/felix_agent, run from the felix folder (so paths like models/felix.txt work)
# Safe to run again: it rebuilds and never adds the shortcuts twice.
set -e
cd "$(dirname "$0")"
ROOT=$PWD

G=$(command -v godot || true)
[ -z "$G" ] && [ -x /Applications/Godot.app/Contents/MacOS/Godot ] && G=/Applications/Godot.app/Contents/MacOS/Godot
[ -z "$G" ] && G=$(ls "$HOME"/Downloads/Godot_v4.7* "$HOME"/Godot_v4.7* 2>/dev/null | grep -v '\.zip$' | head -1 || true)
if [ -z "$G" ]; then
  echo "Godot 4.7 not found: install it from https://godotengine.org/download (the AI still builds)."
else
  echo "Godot: $G"
fi

command -v cmake >/dev/null || { echo "CMake not found: see GETTING_STARTED.md, section 1."; exit 1; }
cmake -S felix -B felix/build >/dev/null
cmake --build felix/build -j

case "$SHELL" in */zsh) RC="$HOME/.zshrc" ;; *) RC="$HOME/.bashrc" ;; esac
MARK="# F.E.L.I.X. shortcuts"
if grep -qF "$MARK" "$RC" 2>/dev/null; then
  echo "Shortcuts already in $RC."
else
  {
    echo "$MARK"
    [ -n "$G" ] && echo "alias godot='$G'"
    echo "felix() { (cd '$ROOT/felix' && ./build/felix_agent \"\$@\"); }"
  } >> "$RC"
  echo "Added godot and felix to $RC."
fi
echo "Open a new terminal, then try:  felix --help"
