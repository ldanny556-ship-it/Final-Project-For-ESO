# Numbers behind the final report that the tables of scripts 06-09 do not already hold, and the
# report's two tables as LaTeX.
#
#   julia --project=. scripts/10_report_tables.jl
#
# Reads results/main and, if present, results/sensitivity.csv (scripts/09_sensitivity.jl). Writes
#   results/main/table_cases.csv      2019-2025 totals by rating case, split into the parts of the
#                                     load payment (report Table 1)
#   results/main/run_stats.csv        instance size, solve times and binding limits by rating case
#   results/main/zone_energy.csv      energy served in each load zone by year [TWh]
#   results/main/heat_hours.csv       share of daylight overhead line-hours with air above 40 C (where
#                                     AAR falls below the static rating), June-September, by year and zone
#   results/main/heat_days_2023.csv   2023, SLR minus AAR, on days split by how hot the North zone was
#   results/main/days_split.csv       DLR minus AAR on days when the AAR case sheds load or exceeds a
#                                     limit, and on all other days
#   results/main/validation_congestion.csv  AAR congestion revenue against the market monitor's
#                                     real-time congestion rent, 2019-2024
#   report/tables/table_cases.tex, table_years.tex, table_sensitivity.tex

include(joinpath(@__DIR__, "..", "src", "network.jl"))
include(joinpath(@__DIR__, "..", "src", "ratings.jl"))
include(joinpath(@__DIR__, "..", "src", "lodf.jl"))
include(joinpath(@__DIR__, "..", "src", "model.jl"))
include(joinpath(@__DIR__, "..", "src", "inputs.jl"))
using CSV, DataFrames, Dates, Statistics, Printf

const R = joinpath(@__DIR__, "..", "results", "main")
const TEX = joinpath(@__DIR__, "..", "report", "tables")
mkpath(TEX)
const CASES = ["SLR", "AAR", "DLR"]
const YEARS = 2019:2025
const ZONES = ["LZ_HOUSTON", "LZ_NORTH", "LZ_SOUTH", "LZ_WEST"]
zname(z) = titlecase(replace(z, "LZ_" => ""))
const M = 1e6

# a number for LaTeX: thousands separators, a real minus sign, "+" in front if sign = true
function commas(s)
    n = length(s)
    join([(i > 1 && (n - i + 1) % 3 == 0 ? "," : "") * string(ch) for (i, ch) in enumerate(s)])
end
function tex(x; digits = 0, sign = false)
    r = round(x, digits = digits)
    s = Printf.format(Printf.Format("%.$(digits)f"), abs(r))
    p = split(s, '.')
    body = commas(p[1]) * (length(p) > 1 ? "." * p[2] : "")
    return r < 0 ? "\$-\$" * body : (sign && r > 0 ? "+" * body : body)
end

# ---- Table 1: whole period by rating case ---------------------------------------------------------
ann = CSV.read(joinpath(R, "summary_annual.csv"), DataFrame)
@assert all(ann.complete) "summary_annual.csv has incomplete years: run the main study to the end"
tot(c, col) = sum(ann[ann.case .== c, col])
wmean(c, col) = (s = ann[ann.case .== c, :]; sum(s[!, col] .* s.days) / sum(s.days))
money = [("Production cost", :prod_cost), ("Thermal generators' margin", :thermal_margin),
         ("Wind and solar revenue", :wind_solar_revenue), ("Other zero-cost units' revenue", :other_revenue),
         ("Congestion revenue", :congestion), ("Total load payment", :load_payment),
         [("Load payment: $(zname(z))", Symbol("loadpay_$z")) for z in ZONES]...]
tc = DataFrame(item = String[], unit = String[], SLR = Float64[], AAR = Float64[], DLR = Float64[])
for (label, col) in money
    push!(tc, (label, "\$ million", (tot(c, col) / M for c in CASES)...))
end
push!(tc, ("Curtailment", "GWh", (tot(c, :curtail_wind_gwh) + tot(c, :curtail_solar_gwh) for c in CASES)...))
push!(tc, ("Load shed", "GWh", (tot(c, :load_shed_mwh) / 1e3 for c in CASES)...))
# capacity-weighted: each day's mean_rating_ratio is the sum of overhead-line ratings over the sum of static ratings
push!(tc, ("Overhead-line capacity", "x static", (wmean(c, :mean_rating_ratio) for c in CASES)...))
tc.DLR_minus_AAR = tc.DLR .- tc.AAR
tc.DLR_minus_AAR_pct = 100 .* tc.DLR_minus_AAR ./ tc.AAR
CSV.write(joinpath(R, "table_cases.csv"), tc)

open(joinpath(TEX, "table_cases.tex"), "w") do io
    println(io, "% written by scripts/10_report_tables.jl from results/main/table_cases.csv")
    println(io, "\\begin{tabular}{lrrrrr}\n\\toprule")
    println(io, "2019--2025, \\\$ million unless noted & SLR & AAR & DLR & DLR \$-\$ AAR & \\% \\\\\n\\midrule")
    for (i, r) in enumerate(eachrow(tc))
        label = r.item == "Total load payment" ? "\\textbf{Total load payment}" :
                startswith(r.item, "Load payment: ") ? "\\quad " * replace(r.item, "Load payment: " => "") :
                r.unit == "\$ million" ? "\\quad " * r.item : "$(r.item) ($(r.unit == "x static" ? "\$\\times\$ static" : r.unit))"
        r.item == "Load payment: Houston" && println(io, "\\multicolumn{6}{l}{Load payment by zone} \\\\")
        d = r.unit == "x static" ? 2 : 0
        cells = [tex(r.SLR; digits = d), tex(r.AAR; digits = d), tex(r.DLR; digits = d), tex(r.DLR_minus_AAR; digits = d, sign = true),
                 r.unit == "x static" ? "" : tex(r.DLR_minus_AAR_pct; digits = 2, sign = true)]
        r.item == "Total load payment" && (cells = ["\\textbf{$x}" for x in cells[1:4]]; push!(cells, "\\textbf{$(tex(r.DLR_minus_AAR_pct; digits = 2, sign = true))}"))
        i == 1 && println(io, "\\multicolumn{6}{l}{Parts of the load payment} \\\\")
        println(io, label, " & ", join(cells, " & "), " \\\\")
        r.item in ("Total load payment", "Load payment: West") && println(io, "\\midrule")
    end
    println(io, "\\bottomrule\n\\end{tabular}")
end

# ---- run statistics -------------------------------------------------------------------------------
bus, gen, load, branch = load_network()
net = Net(bus, gen, load, branch)
stats = DataFrame(case = String[], item = String[], value = Float64[])
add!(c, i, v) = push!(stats, (c, i, Float64(v)))
add!("network", "buses", net.nbus); add!("network", "branches", net.nline)
add!("network", "overhead_lines", count(branch.overhead)); add!("network", "screened_contingencies", length(net.cont))
add!("network", "generators", size(gen, 1)); add!("network", "batteries_left_out", count(==("es"), gen.type))
add!("network", "battery_capacity_gw", sum(gen.pmax[gen.type .== "es"]) / 1e3)
add!("network", "ramp_limited_units", count(in(keys(RAMP_FRAC)), gen.type))
add!("network", "loads", size(load, 1))
# units the case has but EIA-860M does not list: in service from January 2025 (src/inputs.jl)
let od = read_online_dates(), miss = [!haskey(od, (Int(gen.eia_plant[g]), strip(string(gen.eia_gen[g])))) for g = 1:size(gen, 1)]
    nb = miss .& (gen.type .!= "es")
    add!("network", "units_without_eia_date_excl_batteries", count(nb))
    add!("network", "capacity_without_eia_date_excl_batteries_gw", sum(gen.pmax[nb]) / 1e3)
    add!("network", "solar_without_eia_date_gw", sum(gen.pmax[miss .& (gen.type .== "pv")]) / 1e3)
end
for c in CASES
    d = reduce(vcat, [CSV.read(joinpath(R, "$(y)_$c", "daily.csv"), DataFrame) for y in YEARS])
    b = reduce(vcat, [CSV.read(joinpath(R, "$(y)_$c", "binding.csv"), DataFrame; select = [:kind, :overhead, :mu, :limit, :viol]) for y in YEARS])
    rent = b.mu .* (b.limit .+ b.viol)
    add!(c, "days", nrow(d)); add!(c, "solve_hours_total", sum(d.seconds) / 3600)
    # three SLR days logged about 21,000 s each while the laptop was suspended; also report the total without them
    add!(c, "days_over_1h", count(>=(3600), d.seconds))
    add!(c, "solve_hours_excl_days_over_1h", sum(d.seconds[d.seconds .< 3600]) / 3600)
    add!(c, "seconds_median", median(d.seconds)); add!(c, "seconds_p95", quantile(d.seconds, 0.95))
    add!(c, "seconds_max", maximum(d.seconds))
    add!(c, "network_rows_mean", mean(d.rows)); add!(c, "network_rows_max", maximum(d.rows))
    add!(c, "lp_solves_per_day_mean", mean(d.solves)); add!(c, "lp_solves_per_day_max", maximum(d.solves))
    add!(c, "binding_base_case_per_day", mean(d.n_thermal)); add!(c, "binding_n1_per_day", mean(d.n_n1))
    add!(c, "rent_share_n1", sum(rent[b.kind .== "n1"]) / sum(rent))
    add!(c, "rent_share_overhead_lines", sum(rent[b.overhead]) / sum(rent))
    add!(c, "rent_share_at_cap", sum(rent[b.viol .> 1e-6]) / sum(rent))
    add!(c, "days_with_load_shed", count(>(1e-3), d.load_shed))
end
let secs = Float64[]
    for t in ("rate085", "tmax100", "wind50", "cap15", "top50"), y in YEARS, c in CASES
        f = joinpath(R, "..", t, "$(y)_$c", "daily.csv")
        isfile(f) && append!(secs, CSV.read(f, DataFrame).seconds)
    end
    isempty(secs) || add!("sensitivities", "solve_hours_total", sum(secs) / 3600)
end
CSV.write(joinpath(R, "run_stats.csv"), stats)

# ---- where the gain falls: days on which the AAR case sheds load or exceeds a limit ---------------
# (a limit exceeded at its shadow price cap, or a base-case limit at VOLL), against all other days
let A = reduce(vcat, [CSV.read(joinpath(R, "$(y)_AAR", "daily.csv"), DataFrame) for y in YEARS]),
    D = reduce(vcat, [CSV.read(joinpath(R, "$(y)_DLR", "daily.csv"), DataFrame) for y in YEARS])
    @assert A.date == D.date
    pen = (A.load_shed .> 1e-3) .| (A.violation .> 1e-6)
    dlp = D.total_loadpay .- A.total_loadpay; dcr = D.congestion .- A.congestion
    ds = DataFrame(days = String[], n = Int[], aar_load_payment_M = Float64[], d_load_payment_M = Float64[],
                   d_load_payment_pct = Float64[], d_congestion_M = Float64[], d_net_of_congestion_M = Float64[])
    for (name, k) in (("AAR sheds load or exceeds a limit", pen), ("all other days", .!pen), ("all days", trues(length(pen))),
                      ("days on which DLR raises the load payment", dlp .> 0))
        push!(ds, (name, count(k), sum(A.total_loadpay[k]) / M, sum(dlp[k]) / M, 100 * sum(dlp[k]) / sum(A.total_loadpay[k]),
                   sum(dcr[k]) / M, sum(dlp[k] .- dcr[k]) / M))
    end
    CSV.write(joinpath(R, "days_split.csv"), ds)
end

# ---- validation: congestion revenue against the market monitor's real-time congestion rent ---------
# Potomac Economics, State of the Market reports 2019-2024 (pages in the report's reference list):
# 2019-2023 "real-time congestion rent was $X million"; 2024 "congestion costs in the real-time market
# totaled $1.9 billion".
let imm = Dict(2019 => 1263.0, 2020 => 1406.0, 2021 => 2052.0, 2022 => 2815.0, 2023 => 2388.0, 2024 => 1900.0)
    vc = DataFrame(year = Int[], monitor_rt_congestion_M = Float64[], model_aar_congestion_M = Float64[], ratio = Float64[])
    for y in sort(collect(keys(imm)))
        m = ann[(ann.year .== y) .& (ann.case .== "AAR"), :congestion][1] / M
        push!(vc, (y, imm[y], m, m / imm[y]))
    end
    push!(vc, (0, sum(vc.monitor_rt_congestion_M), sum(vc.model_aar_congestion_M), sum(vc.model_aar_congestion_M) / sum(vc.monitor_rt_congestion_M)))
    CSV.write(joinpath(R, "validation_congestion.csv"), vc)      # year 0 = 2019-2024 total
end

# ---- energy served by load zone -------------------------------------------------------------------
ze = DataFrame(year = Int[], zone = String[], twh = Float64[])
for y in YEARS
    d = CSV.read(joinpath(R, "$(y)_AAR", "daily.csv"), DataFrame)
    for z in ZONES
        push!(ze, (y, z, sum(d[!, "mwh_$z"]) / 1e6))
    end
end
CSV.write(joinpath(R, "zone_energy.csv"), ze)

# ---- heat: where AAR falls below the static rating ------------------------------------------------
# AAR < SLR exactly when the sun is up and the air is above SLR's 40 C (AAR keeps SLR's wind and sun).
oh = findall(branch.overhead)
lzone = bus.zone[branch.fr_bus[oh]]
heat = DataFrame(year = Int[], zone = String[], daylight_line_hours = Int[], hot_line_hours = Int[], share_pct = Float64[])
hotdays = DataFrame()
for y in YEARS
    wx = load_weather(y)
    k = [wx.index[cell_key(branch.lat[l], branch.lon[l])] for l in oh]
    H = (24 * (dayofyear(Date(y, 6, 1)) - 1) + 1):(24 * dayofyear(Date(y, 9, 30)))
    day = wx.S[H, k] .> 5
    hot = (wx.Ta[H, k] .> 40) .& day
    for (zn, sel) in [("all", trues(length(oh))); [(zname(z), lzone .== z) for z in ZONES]]
        nd, nh = sum(day[:, sel]), sum(hot[:, sel])
        push!(heat, (y, zn, nd, nh, 100 * nh / max(nd, 1)))
    end
    y == 2023 || continue
    north = lzone .== "LZ_NORTH"
    a = CSV.read(joinpath(R, "2023_AAR", "daily.csv"), DataFrame); s = CSV.read(joinpath(R, "2023_SLR", "daily.csv"), DataFrame)
    j = innerjoin(select(a, :date, :loadpay_LZ_NORTH => :aN, :total_loadpay => :aT),
                  select(s, :date, :loadpay_LZ_NORTH => :sN, :total_loadpay => :sT), on = :date)
    share = map(j.date) do dt
        hh = (24 * (dayofyear(dt) - 1) + 1):(24 * dayofyear(dt))
        S = wx.S[hh, k[north]]; Ta = wx.Ta[hh, k[north]]
        100 * sum((Ta .> 40) .& (S .> 5)) / max(sum(S .> 5), 1)
    end
    for (lab, sel) in (("none", share .== 0), ("0-10%", 0 .< share .<= 10), ("over 10%", share .> 10))
        push!(hotdays, (north_hot_daylight_line_hours = lab, days = count(sel),
                        slr_minus_aar_north_M = sum(j.sN[sel] .- j.aN[sel]) / M,
                        slr_minus_aar_total_M = sum(j.sT[sel] .- j.aT[sel]) / M))
    end
end
CSV.write(joinpath(R, "heat_hours.csv"), heat)
CSV.write(joinpath(R, "heat_days_2023.csv"), hotdays)

# ---- by year (appendix table) ---------------------------------------------------------------------
dv = CSV.read(joinpath(R, "dlr_vs_aar.csv"), DataFrame; types = Dict(:year => String))
sv = CSV.read(joinpath(R, "slr_vs_aar.csv"), DataFrame; types = Dict(:year => String))
open(joinpath(TEX, "table_years.tex"), "w") do io
    println(io, "% written by scripts/10_report_tables.jl from results/main/dlr_vs_aar.csv, slr_vs_aar.csv, summary_annual.csv, zone_energy.csv")
    println(io, "\\begin{tabular}{lrrrrrrrrr}\n\\toprule")
    println(io, " & AAR load & \\multicolumn{4}{c}{DLR \$-\$ AAR, \\\$ million} & SLR \$-\$ AAR & \\multicolumn{2}{c}{Load (TWh)} & AAR rent \\\\")
    println(io, "\\cmidrule(lr){3-6}\\cmidrule(lr){8-9}")
    println(io, "Year & payment (\\\$M) & total & \\% & congestion & net of cong. & \\% & all & West & at cap (\\%) \\\\\n\\midrule")
    for y in [string.(YEARS); "all"]
        a = dv[dv.year .== y, :][1, :]; b = sv[sv.year .== y, :][1, :]
        west = y == "all" ? sum(ze.twh[ze.zone .== "LZ_WEST"]) : ze.twh[(ze.year .== parse(Int, y)) .& (ze.zone .== "LZ_WEST")][1]
        allz = y == "all" ? sum(ze.twh) : sum(ze.twh[ze.year .== parse(Int, y)])
        capped = y == "all" ? NaN : ann.capped_rent_share[(ann.year .== parse(Int, y)) .& (ann.case .== "AAR")][1]
        y == "all" && println(io, "\\midrule")
        println(io, y == "all" ? "2019--2025" : y, " & ", join([tex(a.aar_load_payment / M), tex(a.d_load_payment / M; sign = true),
                    tex(a.d_load_payment_pct; digits = 1, sign = true), tex(a.d_congestion / M; sign = true),
                    tex(a.d_load_payment_net_of_congestion / M; sign = true), tex(b.d_load_payment_pct; digits = 1, sign = true),
                    tex(allz; digits = 0), tex(west; digits = 0), isnan(capped) ? "" : tex(100capped; digits = 0)], " & "), " \\\\")
    end
    println(io, "\\bottomrule\n\\end{tabular}")
end

# ---- sensitivity table ----------------------------------------------------------------------------
fs = joinpath(@__DIR__, "..", "results", "sensitivity.csv")
if isfile(fs)
    sens = CSV.read(fs, DataFrame; types = Dict(:years => String))
    label = Dict("rate085" => "(a) Static ratings \$\\times\$0.85 (tighter network)", "tmax100" => "(b) \$T^{\\max}=100\\,^\\circ\$C (AAR and DLR)",
                 "wind50" => "(c) DLR with half the wind speed", "cap15" => "(d) DLR capped at 1.5\$\\times\$ static",
                 "top50" => "(e) DLR on the 50 most congested lines")
    same = sens[startswith.(sens.experiment, "main, years of"), :]
    @assert length(unique(same.years)) <= 1 "sensitivity experiments cover different years"
    rows = [("Main study, 2019--2025", sens[sens.experiment .== "main", :][1, :])]
    nrow(same) > 0 && push!(rows, ("Main study, " * replace(same.years[1], " " => ", "), same[1, :]))
    for t in ("rate085", "tmax100", "wind50", "cap15", "top50")
        any(sens.experiment .== t) && push!(rows, (label[t], sens[sens.experiment .== t, :][1, :]))
    end
    open(joinpath(TEX, "table_sensitivity.tex"), "w") do io
        println(io, "% written by scripts/10_report_tables.jl from results/sensitivity.csv")
        println(io, "\\begin{tabular}{lrrrrrrr}\n\\toprule")
        println(io, " & AAR load & \\multicolumn{2}{c}{Change in load payment} & \\multicolumn{3}{c}{of which / net} & Curtail- \\\\")
        println(io, "\\cmidrule(lr){3-4}\\cmidrule(lr){5-7}")
        println(io, "\\\$ million unless noted & payment & \\\$M & \\% & congestion & prod.\\ cost & net of cong. & ment (GWh) \\\\\n\\midrule")
        for (k, (lab, r)) in enumerate(rows)
            println(io, lab, " & ", join([tex(r.aar_load_payment_M), tex(r.d_load_payment_M; sign = true),
                                          tex(r.d_load_payment_pct; digits = 1, sign = true), tex(r.d_congestion_M; sign = true),
                                          tex(r.d_prod_cost_M; sign = true), tex(r.d_net_of_congestion_M; sign = true),
                                          tex(r.d_curtail_gwh; sign = true)], " & "), " \\\\")
            k == 2 && println(io, "\\midrule")
        end
        println(io, "\\bottomrule\n\\end{tabular}")
    end
    println("wrote report/tables/table_sensitivity.tex")
else
    println("results/sensitivity.csv not found: run scripts/09_sensitivity.jl for the sensitivity table")
end

show(tc, allrows = true); println()
show(unstack(stats, :item, :case, :value), allrows = true); println()
show(heat[heat.zone .== "all", :], allrows = true); println()
show(hotdays); println()
show(unstack(ze, :zone, :year, :twh)); println()
println("wrote results/main/table_cases.csv, run_stats.csv, zone_energy.csv, heat_hours.csv, heat_days_2023.csv and report/tables/table_cases.tex")
