# Dynamic Line Ratings in ERCOT: prices and what consumers paid, 2019–2025

Code, data and results for the 15.S09 (Optimization of Energy Systems, Fall 2026) final project.

The study re-runs an hourly, N-1 secure DC optimal power flow of the ERCOT system for every day
of 2019–2025 on the 2,751-bus TAMU Texas2k synthetic grid, three times: with static line ratings
(SLR), ambient-adjusted ratings (AAR) and dynamic line ratings (DLR). It compares what each load
zone pays for energy, what generators earn, congestion revenue and curtailment.

## Requirements

* Julia 1.10 or newer
* Gurobi with a licence (free for academics). Add `solver=highs` to the run command to use the
  open-source HiGHS solver instead.

```
julia --project=. -e "using Pkg; Pkg.instantiate()"
```

## How to run

Run from the repository root, in this order. Steps 1 and 3 download public data.

| Step | Command | What it does |
|---|---|---|
| 0 | `julia --project=. scripts/00_toy_check.jl` | Solves the proposal's 3-bus toy example with the full-study code |
| 1 | `julia --project=. scripts/01_download_weather.jl` | Hourly 2019–2025 weather for every grid cell with a line or a wind/solar plant (NASA POWER) |
| 2 | `julia --project=. scripts/02_build_weather.jl` | One weather file per year in the model clock (CST) |
| 3 | `julia --project=. scripts/03_download_market_data.jl` | ERCOT load and fuel mix, EIA-860M, Henry Hub gas price |
| 4 | `julia --project=. scripts/04_build_inputs.jl` | Hourly load, wind, solar, hydro and gas price for each year on the network |
| 5 | `julia --project=. scripts/05_run.jl 2023 DLR` | One year under one rating case (SLR, AAR or DLR) |

Step 5 writes `results/<tag>/<year>_<case>/daily.csv`, `hourly.csv` and `binding.csv`. A run that
is interrupted continues from the last finished day. Options are listed at the top of
`scripts/05_run.jl`.

## Layout

```
src/network.jl    network loader (buses, generators, loads, lines, load zones)
src/ratings.jl    IEEE 738 heat balance and the SLR / AAR / DLR ratings
src/lodf.jl       PTDF and LODF matrices
src/model.jl      the optimization model and the settlement
src/inputs.jl     hourly inputs of a study year
scripts/          the steps above
ercot2025_matpower_data/   network case and 2025 data provided by the course
data/raw/         downloaded files
data/processed/   model inputs built from them
results/          result data behind every table and figure
Project.ipynb     toy example from the proposal
```

## Data sources

| Data | Source |
|---|---|
| Network, generators, costs | TAMU Texas2k series25 case with EIA 2025 fuel costs (course data set, `ercot2025_matpower_data/README.md`) |
| Weather | NASA POWER hourly API (MERRA-2 temperature and wind, CERES solar), https://power.larc.nasa.gov/ |
| Load | ERCOT Hourly Load Data Archives, https://www.ercot.com/gridinfo/load/load_hist |
| Wind, solar, hydro output | ERCOT Fuel Mix Report, https://www.ercot.com/gridinfo/generation |
| Plant online dates | EIA-860M, December 2025, https://www.eia.gov/electricity/data/eia860m/ |
| Gas price | Henry Hub daily spot price (EIA, via FRED series DHHNGSP), https://fred.stlouisfed.org/series/DHHNGSP |
