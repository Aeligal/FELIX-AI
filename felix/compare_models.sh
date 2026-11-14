#!/usr/bin/env bash
# Runs THE independent test (round 0) and fresh repeat sets (rounds 1..R) on a model and prints
# one line per round plus the average. Results are also saved in logs/eval/<name>_r<K>.out.
#   ~/robot-ai/felix/compare_models.sh models/felix_ppo.txt [rounds=2] [more felix_agent options]
#   ~/robot-ai/felix/compare_models.sh models/felix_ppo_sensed.txt 2 --guide sensed --time-limit route
# Needs the 8 simulator ports free (no training running on 9101-9108).
set -u
cd "$(dirname "$0")"
model="$1" rounds="${2:-2}"
shift; [ $# -gt 0 ] && shift
name="$(basename "$model" .txt)"
case " $* " in *" sensed "*) name="${name}_sensed" ;; esac
mkdir -p logs/eval
for ((r = 0; r <= rounds; r++)); do
  ./with_sims.sh --mode test --test-round "$r" --model "$model" "$@" > "logs/eval/${name}_r$r.out" 2>&1
  grep -h "^RESULT" "logs/eval/${name}_r$r.out" || { echo "round $r failed: see logs/eval/${name}_r$r.out"; exit 1; }
done
grep -h "^RESULT" logs/eval/"${name}"_r*.out | awk -v m="$model" '
  { gsub("%",""); o += $5; mv += $9; lv += $12; pe += $15; n++ }
  END { printf "AVERAGE over %d rounds (%s): overall %.1f%%, random moving %.1f%%, moving levels %.1f%%, plain Expert %.1f%%\n", n, m, o/n, mv/n, lv/n, pe/n }'
