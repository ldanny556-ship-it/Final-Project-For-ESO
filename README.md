# Dynamic Line Ratings in ERCOT: prices and what consumers paid, 2019–2025

Code, data and results for the 15.S09 (Optimization of Energy Systems, Fall 2026) final project.

The study re-runs an hourly, N-1 secure DC optimal power flow of the ERCOT system for every day
of 2019–2025 on the 2,751-bus TAMU Texas2k synthetic grid, under three line-rating cases: static
ratings (SLR), ambient-adjusted ratings (AAR) and dynamic line ratings (DLR). It compares what each
load zone pays for energy, what generators earn, congestion revenue and curtailment, and splits the
change in load payments between DLR and AAR into its parts.

## Requirements

* Julia 1.13 (tested; the manifest pins every package version). On another version, run
  `julia --project=. -e "using Pkg; Pkg.resolve()"` if `instantiate` complains.
* Gurobi with a licence (free for academics). Add `solver=highs` to any `05_run.jl` command to use
  the open-source HiGHS solver instead.
* About 2 GB of disk for downloaded and processed data, and about 1.5 GB of memory per run.

```
julia --project=. -e "using Pkg; Pkg.instantiate()"
```

## How to run

From the repository root, in this order. Steps 1 and 3 download public data (step 1 takes about
10 minutes, step 3 a few minutes). Steps 1–4 only need to run once.

| Step | Command | What it does |
|---|---|---|
| 0 | `julia --project=. scripts/00_toy_check.jl` | Solves the proposal's 3-bus toy example with the full-study code, checks Gurobi and HiGHS agree, writes `results/toy/` |
| 1 | `julia --project=. scripts/01_download_weather.jl` | Hourly 2019–2025 weather for every grid cell with a line or a wind/solar plant (NASA POWER) |
| 2 | `julia --project=. scripts/02_build_weather.jl` | One weather file per year in the model clock (CST) |
| 3 | `julia --project=. scripts/03_download_market_data.jl` | ERCOT load, fuel mix and prices; EIA-860M; Henry Hub gas price |
| 4 | `julia --project=. scripts/04_build_inputs.jl` | Hourly load, wind, solar, hydro and gas price of each year, placed on the network |
| 5 | `bash scripts/run_all.sh 8` | Every year under AAR, DLR and SLR, 8 runs at a time (see below) |
| 6 | `julia --project=. scripts/06_summarize.jl` | Annual tables, the DLR − AAR decomposition, lines ranked by congestion |
| 7 | `julia --project=. scripts/07_validate.jl` | AAR prices against ERCOT's actual real-time load zone prices |
| 8 | `julia --project=. scripts/08_figures.jl` | Report figures and the main table |
| 9 | `julia --project=. scripts/09_sensitivity.jl` | Sensitivity table (after the experiments below) |
| 10 | `julia --project=. scripts/10_report_tables.jl` | The other numbers quoted in the report, and the report's tables as LaTeX (`report/tables/`) |

**Step 5.** `run_all.sh` calls `scripts/05_run.jl <year> <case>` for every year and case, AAR and
DLR of each year first, SLR last. One year under one case is 365 daily LPs and takes roughly 30–90
minutes on a laptop; the whole set takes under 3 hours with 8 runs at a time. A run that is
stopped continues from its last finished day when started again, and `run_all.sh` restarts a run
that stops with an error. A day whose LP fails is retried twice (see `issues.csv`). Logs:
`results/<tag>/logs/`. For a long run, keep the computer from sleeping and pause cloud-sync
clients on the results folder. One year can also be run by itself, e.g.
`julia --project=. scripts/05_run.jl 2023 DLR`; a quick check of the whole chain is
`julia --project=. scripts/05_run.jl 2025 DLR tag=quick days=200:201` (about 2 minutes).

Options of `05_run.jl` (also accepted by `run_all.sh`):

| Option | Default | Meaning |
|---|---|---|
| `tag=` | `main` | experiment name: results go to `results/<tag>/` |
| `days=a:b` | whole year | days of the year to run |
| `tmax=` | 75 | maximum conductor temperature [°C] |
| `dlr_cap=` | none | cap on DLR as a multiple of the static rating |
| `wind_derate=` | 1 | multiplier on the wind speed in the DLR case |
| `temp_adder=` | 0 | added to the air temperature in the DLR case [°C] |
| `dlr_lines=` | all lines | CSV with a column `l`: the only lines that get DLR (others get AAR) |
| `rating_scale=` | 1 | multiplier on every static rating (how tight the synthetic network is) |
| `n1=` | true | enforce N-1 limits |
| `soft=` | true | N-1 limits may be exceeded at ERCOT's shadow price caps (false: hard limits) |
| `skip=` | none | CSV with columns `l`, `c`: N-1 pairs (line, outage) that are not enforced |
| `solver=` | gurobi | `gurobi` or `highs` |
| `max_iter=` | 60 | constraint-generation rounds per day before the day counts as failed |

## Experiments

The main study, then the sensitivities. Experiments that only change the DLR case reuse the AAR
runs of `main` as their baseline (second argument of `06_summarize.jl`).

```
bash scripts/run_all.sh 8                                    # main: 7 years x (AAR, DLR, SLR)
julia --project=. scripts/06_summarize.jl                    # also writes results/main/dlr_lines_top50.csv

CASES=DLR bash scripts/run_all.sh 8 tag=cap15 dlr_cap=1.5          # DLR capped at 1.5 x static (terminal equipment)
CASES=DLR bash scripts/run_all.sh 8 tag=wind50 wind_derate=0.5     # half the wind speed (critical span / cautious forecast)
CASES=DLR bash scripts/run_all.sh 8 tag=top50 dlr_lines=results/main/dlr_lines_top50.csv   # DLR on 50 lines only
CASES="AAR DLR" bash scripts/run_all.sh 8 tag=tmax100 tmax=100    # conductor rated at 100 C
CASES="AAR DLR" bash scripts/run_all.sh 8 tag=rate085 rating_scale=0.85   # tighter network (weakest assumption)

julia --project=. scripts/06_summarize.jl cap15 main         # same for wind50 and top50
julia --project=. scripts/06_summarize.jl tmax100            # same for rate085
julia --project=. scripts/09_sensitivity.jl
```

`YEARS="2019 2022 2025"` in front of a `run_all.sh` command runs a subset of years; the
sensitivity table compares each experiment with the main run over the same complete years.

The report's sensitivities were run on 2019, 2022 and 2025 with one command that puts all five
experiments' jobs in a single queue (about 2.5 hours with 8 at a time), followed by the summaries
listed at the top of the script:

```
bash scripts/run_sensitivities.sh 8
```

## Outputs

| File | Contents |
|---|---|
| `results/<tag>/<year>_<case>/daily.csv` | one row per day: production cost, load payment by zone, generator revenue by type, congestion revenue, curtailment, load shed, limit violations, solve time |
| `results/<tag>/<year>_<case>/hourly.csv` | one row per hour: system price, load-weighted price of each zone, wind and solar available and used |
| `results/<tag>/<year>_<case>/binding.csv` | every binding network constraint: hour, line, outage, shadow price, limit |
| `results/<tag>/<year>_<case>/issues.csv` | only if a day needed a retry: date, attempt, outcome, solver message |
| `results/<tag>/summary_annual.csv`, `zone_prices.csv` | totals and prices per year and case, including load shed, days with load shed, and the share of congestion revenue from limits priced at their cap |
| `results/<tag>/dlr_vs_aar.csv`, `dlr_vs_aar_monthly.csv` | DLR − AAR and its decomposition, per year, for the whole period, and by month (backup data of the figures) |
| `results/<tag>/table_main.csv` | main table of the report |
| `results/<tag>/figures/*.png` | report figures |
| `results/<tag>/validation_annual.csv`, `validation_hour_of_day.csv` | backup data of the validation figure |
| `results/sensitivity.csv` | sensitivity table: DLR − AAR of each experiment next to the main run over the same years |
| `results/main/table_cases.csv` | report Table 1: 2019–2025 totals by rating case, split into the parts of the load payment |
| `results/main/run_stats.csv` | instance size, solve times, binding limits and where the congestion revenue comes from, by case |
| `results/main/zone_energy.csv` | energy served in each load zone by year |
| `results/main/heat_hours.csv`, `heat_days_2023.csv` | daylight line-hours above 40 °C (where AAR falls below the static rating) and the 2023 days they explain |
| `results/main/days_split.csv` | DLR − AAR on the days the AAR case sheds load or exceeds a limit, and on all other days |
| `results/main/validation_congestion.csv` | the AAR case's congestion revenue next to the real-time congestion rent in the market monitor's reports, 2019–2024 |
| `results/toy/` | toy example (proposal Table 1) |

The decomposition is an identity of the settlement:
Δ load payment = Δ production cost + Δ thermal generators' margin + Δ wind and solar revenue
+ Δ other zero-cost revenue + Δ congestion revenue. Its residual is reported in `dlr_vs_aar.csv`.

## Layout

```
src/network.jl    network loader (buses, generators, loads, lines, load zones)
src/ratings.jl    IEEE 738 heat balance and the SLR / AAR / DLR ratings
src/lodf.jl       PTDF and LODF matrices
src/model.jl      the optimization model (N-1 secure multi-period DC OPF) and the settlement
src/inputs.jl     hourly inputs of a study year
scripts/          the steps above
ercot2025_matpower_data/   network case provided by the course (its 2025 hourly CSVs are not used)
data/raw/         downloaded files (weather and large workbooks are re-downloaded by steps 1 and 3)
data/processed/   model inputs built from them; ercot_rtm_lz_hourly.csv is kept in the repository
results/          result data behind every table and figure
report/           the final report (LaTeX for Overleaf: main.tex, figures/, tables/)
Project.ipynb     toy example notebook from the proposal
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
| Actual prices (validation only) | ERCOT Historical RTM Load Zone and Hub Prices, NP6-785-ER, https://www.ercot.com/mp/data-products/data-product-details?id=NP6-785-ER |

## Notes

* Figures are static PNGs for the PDF report. Colours follow a validated categorical palette
  (blue, orange, aqua, yellow, magenta in that order); the diverging map runs blue (decrease) –
  gray – red (increase).
* AI use: Claude (Anthropic) helped write and debug the code; see the AI disclosure in the report.
