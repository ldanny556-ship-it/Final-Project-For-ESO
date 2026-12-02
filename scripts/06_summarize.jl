# Annual summary tables from the daily results of an experiment.
#
#   julia --project=. scripts/06_summarize.jl [tag, default main] [baseline tag for AAR/SLR, default the same]
#
# Writes to results/<tag>/:
#   summary_annual.csv     one row per year and rating case
#   dlr_vs_aar.csv         DLR minus AAR per year, with the decomposition of the change in load payment:
#                          d(load payment) = d(production cost) + d(thermal margin) + d(wind+solar revenue)
#                                            + d(other zero-cost revenue) + d(congestion revenue)
#   zone_prices.csv        load-weighted average price by zone, year and case
#   top_binding_AAR.csv    lines ranked by congestion rent under AAR (input of the targeted-DLR experiment)

using CSV, DataFrames, Dates, Statistics, Printf

const ROOT = joinpath(@__DIR__, "..", "results")
tag = length(ARGS) >= 1 ? ARGS[1] : "main"
base = length(ARGS) >= 2 ? ARGS[2] : tag
const ZONES = ["LZ_HOUSTON", "LZ_NORTH", "LZ_SOUTH", "LZ_WEST"]
const THERMAL = ["nk", "co", "ng", "ct", "st", "oil"]
const OTHER0 = ["hy", "bio", "ot", "es"]

dir(t, y, c) = joinpath(ROOT, t, "$(y)_$(c)")
tag_of(c) = c == "DLR" ? tag : base
rows = DataFrame()
for y in 2019:2025, c in ("SLR", "AAR", "DLR")
    f = joinpath(dir(tag_of(c), y, c), "daily.csv")
    isfile(f) || continue
    d = CSV.read(f, DataFrame)
    s(col) = sum(d[!, col])
    thermal_rev = sum(s("genrev_$t") for t in THERMAL)
    r = (year = y, case = c, days = size(d, 1), complete = size(d, 1) == Dates.daysinyear(y),
         load_twh = sum(s("mwh_$z") for z in ZONES) / 1e6,
         prod_cost = s(:prod_cost), load_payment = s(:total_loadpay), gen_revenue = s(:total_genrev),
         congestion = s(:congestion), thermal_margin = thermal_rev - s(:prod_cost),
         wind_solar_revenue = s(:genrev_wd) + s(:genrev_pv), other_revenue = sum(s("genrev_$t") for t in OTHER0),
         curtail_wind_gwh = s(:curtail_wind) / 1e3, curtail_solar_gwh = s(:curtail_solar) / 1e3,
         load_shed_mwh = s(:load_shed), violation_mwh = s(:violation),
         mean_rating_ratio = mean(d.mean_rating_ratio), solve_hours = s(:seconds) / 3600,
         max_identity_gap = maximum(abs.(d.congestion .- d.rent_from_duals)))
    r = merge(r, NamedTuple(Symbol("loadpay_$z") => s("loadpay_$z") for z in ZONES),
              NamedTuple(Symbol("price_$z") => s("loadpay_$z") / s("mwh_$z") for z in ZONES))
    push!(rows, r)
end
isempty(rows) && error("no results under results/$tag")
CSV.write(joinpath(ROOT, tag, "summary_annual.csv"), rows)

prices = select(rows, :year, :case, :complete, [Symbol("price_$z") for z in ZONES]...,
                [:load_payment, :load_twh] => ((p, e) -> p ./ (e .* 1e6)) => :price_system)
CSV.write(joinpath(ROOT, tag, "zone_prices.csv"), prices)

diff = DataFrame()
for y in unique(rows.year)
    a = rows[(rows.year .== y) .& (rows.case .== "AAR"), :]; d = rows[(rows.year .== y) .& (rows.case .== "DLR"), :]
    (size(a, 1) == 1 && size(d, 1) == 1 && a.days[1] == d.days[1]) || continue
    dd(col) = d[1, col] - a[1, col]
    r = (year = y, days = a.days[1], aar_load_payment = a.load_payment[1],
         d_load_payment = dd(:load_payment), d_load_payment_pct = 100 * dd(:load_payment) / a.load_payment[1],
         d_prod_cost = dd(:prod_cost), d_prod_cost_pct = 100 * dd(:prod_cost) / a.prod_cost[1],
         d_thermal_margin = dd(:thermal_margin), d_wind_solar_revenue = dd(:wind_solar_revenue),
         d_other_revenue = dd(:other_revenue), d_congestion = dd(:congestion),
         d_curtail_gwh = dd(:curtail_wind_gwh) + dd(:curtail_solar_gwh))
    r = merge(r, NamedTuple(Symbol("d_loadpay_$z") => dd(Symbol("loadpay_$z")) for z in ZONES),
              NamedTuple(Symbol("d_loadpay_pct_$z") => 100 * dd(Symbol("loadpay_$z")) / a[1, Symbol("loadpay_$z")] for z in ZONES))
    push!(diff, r)
end
isempty(diff) || CSV.write(joinpath(ROOT, tag, "dlr_vs_aar.csv"), diff)

# lines ranked by congestion rent under AAR
bind = DataFrame()
for y in 2019:2025
    f = joinpath(dir(base, y, "AAR"), "binding.csv")
    isfile(f) && filesize(f) > 0 && append!(bind, CSV.read(f, DataFrame); cols = :union)
end
if !isempty(bind)
    b = bind[bind.kind .!= "gtc", :]
    b.rent = b.mu .* b.limit
    top = combine(groupby(b, [:l, :line, :kv]), :rent => sum => :rent, nrow => :binding_hours, :mu => mean => :mean_mu)
    sort!(top, :rent, rev = true)
    top.share = top.rent ./ sum(top.rent); top.cum_share = cumsum(top.share)
    CSV.write(joinpath(ROOT, base, "top_binding_AAR.csv"), top)
end

println("results/$tag: ", size(rows, 1), " year-case runs")
show(select(rows, :year, :case, :days, :prod_cost => (x -> round.(x ./ 1e9, digits = 2)) => :cost_B,
            :load_payment => (x -> round.(x ./ 1e9, digits = 2)) => :loadpay_B,
            :congestion => (x -> round.(x ./ 1e9, digits = 2)) => :cong_B,
            [:curtail_wind_gwh, :curtail_solar_gwh] => ((a, b) -> round.((a .+ b) ./ 1e3, digits = 2)) => :curtail_TWh,
            :load_shed_mwh => (x -> round.(x)) => :shed_MWh, :violation_mwh => (x -> round.(x)) => :viol_MWh,
            :solve_hours => (x -> round.(x, digits = 2)) => :hours), allrows = true)
println()
isempty(diff) || show(select(diff, :year, :days, :d_load_payment_pct => (x -> round.(x, digits = 2)) => :dLoadPay_pct,
            :d_prod_cost_pct => (x -> round.(x, digits = 2)) => :dCost_pct,
            [Symbol("d_loadpay_pct_$z") => (x -> round.(x, digits = 2)) => Symbol("d_$(z)_pct") for z in ZONES]...), allrows = true)
println()
