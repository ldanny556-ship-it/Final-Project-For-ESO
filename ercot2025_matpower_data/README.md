# ERCOT 2025 nodal network and hourly data (Texas2k series25)

Network model and 2025 hourly inputs for the ERCOT footprint, organized like the WECC 2024 example
(`western_osm_4_dispatch_2024`). The example notebook `texas2k_series25_dispatch_2025.ipynb` runs a DCOPF for every hour of 2025.

| File | Contents | Shape |
|---|---|---|
| `Texas2k_series25_2025.m` | MATPOWER case (version 2): the TAMU Texas2k series25 summer-peak case with **all generators in service** and `gencost` replaced by EIA 2025 marginal fuel costs. Adds `mpc.gen_data` (type) and `mpc.bus_data` (lat, lon) | 2751 buses, 1099 generators, 5344 branches |
| `Texas2k_nodal_demand_hourly.csv` | hourly demand per load, **GW** | 8760 hours × 1165 loads |
| `Texas2k_nodal_pv_cap_hourly.csv` | hourly solar capacity factor per bus (share of the bus's PV Pmax) | 8760 × 2751 buses |
| `Texas2k_nodal_wd_cap_hourly.csv` | hourly wind capacity factor per bus (share of the bus's wind Pmax) | 8760 × 2751 buses |
| `Texas2k_nodal_hy_cap_hourly.csv` | hourly hydro capacity factor per bus (share of the bus's hydro Pmax) | 8760 × 2751 buses |
| `bus_index.csv` | lookup for the CSV columns: bus id, substation, lat/lon, area / ERCOT weather zone, kV, load column, installed MW by type | 2751 rows |
| `load_index.csv` | lookup for the demand columns: load column → bus column, bus id, weather zone, case Pd | 1165 rows |
| `gen_index.csv` | generator row → bus id / column, PowerWorld ID, type, Pmax, Pmin, summer-peak status, EIA plant / generator ID, prime mover, heat rate, fuel price, marginal cost, TAMU's original cost coefficients | 1099 rows |
| `cost_assumptions_2025.csv` | EIA 2025 heat rates and fuel prices used for `gencost`, with sources | 14 rows |
| `texas2k_series25_dispatch_2025.ipynb` | Julia notebook: hourly B-theta DCOPF for 2025 (PowerModels + JuMP, Gurobi or HiGHS) | |

## Conventions

**Columns.** The capacity-factor files have one column per bus, numbered 1–2751 in ascending order of the
original bus id. That is the order of `mpc.bus`, and the renumbering done by PowerModels' `make_basic_network`, which keeps every bus. The
demand file has one column per load, numbered 1–1165: the buses with nonzero `Pd`, in `mpc.bus` order
(PowerModels' load order). Use `bus_index.csv` / `load_index.csv` to map columns to bus ids.


**Units in the case file.** Standard MATPOWER units (MW, `baseMVA = 100`). PowerModels returns per-unit
values, so the notebook's loader multiplies `pmin`, `pmax`, `pd`, `rate_a` and branch susceptance by `baseMVA`.
`Pd` is the summer-peak snapshot; the hourly loads come from the demand CSV.

**Generator costs.** Marginal fuel cost of each unit from EIA 2025 data, written as a linear `gencost`
(model 2, cost = c1·P, $/h with P in MW):
* **Prime mover:** each unit's EIA plant / generator ID (from TAMU's expansion-planning AUX) is matched to
  EIA-860M (December 2025).
* **Heat rate:** EIA Electric Power Annual 2025, Table 8.2 (tested heat rate by prime mover and fuel).
* **Fuel prices:**
  * gas $3.03/MMBtu: Texas electric power sector, 2025 average
  * coal $1.93/MMBtu: Texas, Jan–Aug 2025
  * petroleum $14.12/MMBtu: U.S., 2025
  * nuclear fuel $6.64/MWh
* **Excluded:** variable O&M, start-up costs and emissions prices.

| Type | Heat rate (Btu/kWh) | Marginal cost ($/MWh) |
|---|---|---|
| nuclear | — | 6.64 |
| coal (steam) | 10,040 | 19.38 |
| gas combined cycle | 7,535 | 22.82 |
| gas IC engine | 8,853 | 26.81 |
| gas steam | 10,293 | 31.17 |
| gas combustion turbine | 10,975 | 33.24 |
| oil (distillate) | 10,319–13,145 | 146–186 |
| wind, solar, hydro, batteries, biomass, other | — | 0 |

**Generator types** (`mpc.gen_data`, column `type`: the case's PowerWorld fuel code, with gas split by EIA prime mover):

| Code | Fuel / technology | Units | GW |
|---|---|---|---|
| `co` | coal | 21 | 13.5 |
| `ng` | gas combined cycle | 256 | 38.0 |
| `ct` | gas combustion turbine / IC engine | 207 | 9.8 |
| `st` | gas steam | 44 | 10.3 |
| `nk` | nuclear | 4 | 5.0 |
| `oil` | distillate | 10 | 0.5 |
| `bio` | biomass | 4 | 0.16 |
| `ot` | other / waste heat | 10 | 0.23 |
| `hy` | hydro | 22 | 0.55 |
| `wd` | wind | 222 | 41.8 |
| `pv` | solar | 178 | 32.3 |
| `es` | battery storage | 121 | 14.3 |

**Hourly availability of a generator** at bus *b* in hour *h* = `Pmax × factor[h, b]` for `pv`, `wd` and `hy`.
Thermal and nuclear units are available at `Pmax`. Batteries are available at `Pmax × BATTERY_FACTOR` (notebook setting, default 0).

**All generators in service.** The summer-peak snapshot had 38 GW of thermal/other units and 20.5 GW of
wind/solar switched off. In this file they are all in service (`gen_index.csv` keeps the original status). Two
consequences are handled in the notebook:
* **Pmin.** Pmin adds up to 37.5 GW, about the 2025 minimum load, so enforcing it would force every unit to run.
  By default `ENFORCE_PMIN = false`.

## Sources and method
* **Demand:** ERCOT 2025 native load by weather zone (Hourly Load Data Archives, `Native_Load_2025.xlsx`).
  The case's 8 areas are ERCOT's 8 weather zones. Each load = case Pd × zone load(h) / zone case Pd. This
  reproduces ERCOT's actual load in every zone and hour.
* **Wind / solar:** TAMU Electric Grid Test Case Repository weather data (ERA5, 0.25°,
  https://electricgrids.engr.tamu.edu/weather-data/, quarterly `NorthAmerica2025_Q*.pww`) at each unit's
  substation. Wind uses a power-curve model; solar uses a single-axis-tracking PV model. Both are calibrated
  month by month to ERCOT's 2025 fleet output. Hourly correlation with ERCOT actual is 0.96 for wind and 0.98 for solar. A bus with several
  units gets their Pmax-weighted average.
* **Hydro:** ERCOT 2025 fuel-mix hydro output ÷ EIA-860M ERCOT conventional hydro capacity. It is one
  ERCOT-wide profile applied to every hydro bus. Because ERA5 can't model hydro, this is a
  system-wide value.



## Summary of the 2025 data

- Demand: 488.2 TWh; peak 83.7 GW (row 5513, 18 August 16:00 CST = ERCOT HE18 CDT), minimum 38.4 GW (row 2956, 4 May).
- Solar: 32.3 GW at 178 buses, capacity-weighted mean capacity factor 0.256 (max hourly factor 0.95).
- Wind: 41.8 GW at 222 buses, capacity-weighted mean capacity factor 0.332 (max 0.89).
- Hydro: 0.55 GW at 16 buses, mean capacity factor 0.110 (max 0.61; 2025 was a dry year).



