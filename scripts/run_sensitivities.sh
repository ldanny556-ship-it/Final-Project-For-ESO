#!/usr/bin/env bash
# Run the report's five sensitivity experiments, all their jobs in one queue. Restartable like
# run_all.sh: running it again continues every unfinished job from its last finished day.
#
#   bash scripts/run_sensitivities.sh [jobs in parallel, default 8]
#   YEARS="2019 2022 2025" (default) chooses the years.
#
# Needs the main study first (results/main), and results/main/dlr_lines_top50.csv from
# `06_summarize.jl`. The experiments that change only the DLR case reuse main's AAR runs.
#   rate085  every static rating x 0.85 (a tighter synthetic network), AAR and DLR
#   tmax100  conductors rated at 100 C instead of 75 C, AAR and DLR
#   cap15    DLR capped at 1.5 x the static rating (terminal equipment)
#   wind50   DLR computed with half the wind speed (sheltered spans, cautious forecast)
#   top50    DLR only on the 50 overhead lines with the most congestion rent under AAR
# Afterwards:
#   for t in cap15 wind50 top50; do julia --project=. scripts/06_summarize.jl $t main; done
#   for t in rate085 tmax100; do julia --project=. scripts/06_summarize.jl $t; done
#   julia --project=. scripts/09_sensitivity.jl
cd "$(dirname "$0")/.."
NPAR=${1:-8}
YEARS=${YEARS:-"2019 2022 2025"}
[ -f results/main/dlr_lines_top50.csv ] || { echo "results/main/dlr_lines_top50.csv missing: run 06_summarize.jl first"; exit 1; }

# one line per job: tag year case option (the two-case experiments first: they take longest)
jobs() {
  for y in $YEARS; do
    for c in AAR DLR; do echo "rate085 $y $c rating_scale=0.85"; echo "tmax100 $y $c tmax=100"; done
  done
  for y in $YEARS; do
    echo "cap15 $y DLR dlr_cap=1.5"
    echo "wind50 $y DLR wind_derate=0.5"
    echo "top50 $y DLR dlr_lines=results/main/dlr_lines_top50.csv"
  done
  return 0
}
for t in rate085 tmax100 cap15 wind50 top50; do mkdir -p "results/$t/logs"; done
echo "$(jobs | wc -l) jobs, $NPAR at a time"
jobs | xargs -P "$NPAR" -L 1 bash -c '
  log=results/$0/logs/$1_$2.log
  for attempt in 1 2 3 4 5; do
    echo "=== start $attempt, $(date)" >> "$log"
    julia --project=. scripts/05_run.jl $1 $2 tag=$0 $3 >> "$log" 2>&1 && { echo "finished $0 $1 $2"; exit 0; }
    sleep 30
  done
  echo "FAILED $0 $1 $2 after 5 starts, see $log"'
echo "all sensitivity runs finished"
ls results/{rate085,tmax100,cap15,wind50,top50}/*/issues.csv 2>/dev/null | sed "s/^/solver retries or skipped days, see /"
