#!/usr/bin/env bash
# Run every year and rating case, several at a time. Each job is restartable: running this again
# after an interruption continues every unfinished year from its last finished day.
#
#   bash scripts/run_all.sh [jobs in parallel, default 8] [options for 05_run.jl, e.g. tag=cap15 dlr_cap=1.5]
#
# Environment variables choose what runs (defaults: all years; AAR and DLR first, then SLR):
#   YEARS="2019 2025" CASES="DLR" bash scripts/run_all.sh 6 tag=cap15 dlr_cap=1.5
#
# Logs go to results/<tag>/logs/<year>_<case>.log.
cd "$(dirname "$0")/.."
NPAR=${1:-8}; shift
TAG=main; for a in "$@"; do case $a in tag=*) TAG=${a#tag=};; esac; done
YEARS=${YEARS:-"2025 2024 2023 2022 2021 2020 2019"}
CASES=${CASES:-"AAR DLR SLR"}
mkdir -p "results/$TAG/logs"

# job list: the AAR and DLR runs of every year, paired by year, before any SLR run
# (the main comparison is DLR - AAR, so each finished pair is a usable year)
jobs() {
  for y in $YEARS; do for c in $CASES; do [ "$c" != SLR ] && echo "$y $c"; done; done
  for y in $YEARS; do for c in $CASES; do [ "$c" = SLR ] && echo "$y $c"; done; done
  return 0
}
echo "$(jobs | wc -l) jobs, $NPAR at a time, results/$TAG"
jobs | xargs -P "$NPAR" -L 1 bash -c 'julia --project=. scripts/05_run.jl $0 $1 '"$*"' > results/'"$TAG"'/logs/$0_$1.log 2>&1; echo "finished $0 $1 (exit $?)"'
echo "all runs finished"
