#!/usr/bin/env bash
# Run every year and rating case, several at a time. Each job is restartable.
#   bash scripts/run_all.sh [jobs in parallel, default 6] [extra options for 05_run.jl, e.g. tag=cap dlr_cap=1.5]
cd "$(dirname "$0")/.."
NPAR=${1:-6}; shift
TAG=main; for a in "$@"; do case $a in tag=*) TAG=${a#tag=};; esac; done
CASES=${CASES:-"AAR DLR SLR"}; YEARS=${YEARS:-"2025 2024 2023 2022 2021 2020 2019"}
mkdir -p results/$TAG/logs
for y in $YEARS; do for c in $CASES; do echo "$y $c"; done; done |
  xargs -P "$NPAR" -L 1 bash -c 'julia --project=. scripts/05_run.jl $0 $1 '"$*"' > results/'"$TAG"'/logs/$0_$1.log 2>&1'
echo "all runs finished"
