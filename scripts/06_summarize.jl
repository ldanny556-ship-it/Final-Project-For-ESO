# Summary tables from the daily results of an experiment.
#
#   julia --project=. scripts/06_summarize.jl [tag, default main] [baseline tag for AAR/SLR, default the same]
#
# A sensitivity that only changes the DLR case (dlr_cap, wind_derate, dlr_lines, ...) is run for DLR
# alone and compared with the AAR runs of the baseline tag, e.g. `06_summarize.jl cap15 main`.
# Every comparison uses only the dates that both runs have finished, so partial years are fine.
#
# Writes to results/<tag>/:
#   summary_annual.csv      one row per year and rating case (each run's own finished days)
#   zone_prices.csv         load-weighted average price by zone, year and case
#   dlr_vs_aar.csv          DLR minus AAR per year and for the whole period, with the decomposition of the
#                           change in load payment (an identity of the settlement):
#                             d(load payment) = d(production cost) + d(thermal margin)
#                                               + d(wind and solar revenue) + d(other zero-cost revenue)
#                                               + d(congestion revenue)
#   dlr_vs_aar_monthly.csv  the same by calendar month
#   slr_vs_aar.csv          SLR minus AAR, same layout (naive baseline, for comparison with Lee et al.)
# and to results/<baseline tag>/:
#   top_binding_AAR.csv     overhead lines ranked by congestion rent under AAR
#   dlr_lines_top25.csv, dlr_lines_top50.csv   input of the targeted-DLR experiment (column `l`)

using CSV, DataFrames, Dates, Statistics, Printf

const ROOT = joinpath(@__DIR__, "..", "results")
tag = length(ARGS) >= 1 ? ARGS[1] : "main"
base = length(ARGS) >= 2 ? ARGS[2] : tag
const ZONES = ["LZ_HOUSTON", "LZ_NORTH", "LZ_SOUTH", "LZ_WEST"]
const THERMAL = ["nk", "co", "ng", "ct", "st", "oil"]
const OTHER0 = ["hy", "bio", "ot", "es"]
const YEARS = 2019:2025

dir(t, y, c) = joinpath(ROOT, t, "$(y)_$(c)")
tag_of(c) = c == "DLR" ? tag : base

# daily results of one run, or nothing
function daily(y, c)
    f = joinpath(dir(tag_of(c), y, c), "daily.csv")
    isfile(f) || return nothing
    d = CSV.read(f, DataFrame)
    isempty(d) && return nothing
    @assert allunique(d.date) "duplicate dates in $f"
    return d
end

# days a run skipped because no attempt solved them (05_run.jl lists them in issues.csv)
function skipped_days(y, c, d)
    f = joinpath(dir(tag_of(c), y, c), "issues.csv")
    isfile(f) || return 0
    i = CSV.read(f, DataFrame)
    isempty(i) && return 0
    return length(setdiff(Set(i.date[i.outcome .== "skipped"]), Set(d.date)))
end

# share of the run's congestion revenue that comes from network limits priced at their cap (violated
# rows: the dispatch could not meet the limit and paid the shadow price cap instead)
function capped_share(y, c)
    f = joinpath(dir(tag_of(c), y, c), "binding.csv")
    (isfile(f) && filesize(f) > 0) || return NaN
    b = CSV.read(f, DataFrame)
    isempty(b) && return NaN
    rent = b.mu .* (b.limit .+ b.viol)
    return sum(rent[b.viol .> 1e-6]; init = 0.0) / max(sum(rent), 1e-9)
end

# totals over the rows of a daily table
function totals(d)
    s(col) = sum(d[!, col])
    r = Dict{Symbol,Float64}(
        :prod_cost => s(:prod_cost), :load_payment => s(:total_loadpay), :gen_revenue => s(:total_genrev),
        :congestion => s(:congestion), :thermal_margin => sum(s("genrev_$t") for t in THERMAL) - s(:prod_cost),
        :wind_solar_revenue => s(:genrev_wd) + s(:genrev_pv), :other_revenue => sum(s("genrev_$t") for t in OTHER0),
        :curtail_gwh => (s(:curtail_wind) + s(:curtail_solar)) / 1e3,
        :curtail_wind_gwh => s(:curtail_wind) / 1e3, :curtail_solar_gwh => s(:curtail_solar) / 1e3,
        :load_shed_mwh => s(:load_shed), :violation_mwh => s(:violation), :load_twh => sum(s("mwh_$z") for z in ZONES) / 1e6)
    for z in ZONES
        r[Symbol("loadpay_$z")] = s("loadpay_$z"); r[Symbol("mwh_$z")] = s("mwh_$z")
    end
    return r
end

# ---- each run on its own -----------------------------------------------------------------------
runs = Dict{Tuple{Int,String},DataFrame}()
isdone = Dict{Tuple{Int,String},Bool}()          # the run reached the end of its year
rows = DataFrame()
for y in YEARS, c in ("SLR", "AAR", "DLR")
    d = daily(y, c)
    isnothing(d) && continue
    runs[(y, c)] = d
    t = totals(d)
    nskip = skipped_days(y, c, d)
    isdone[(y, c)] = size(d, 1) + nskip == Dates.daysinyear(y)
    r = (year = y, case = c, days = size(d, 1), complete = isdone[(y, c)], skipped_days = nskip,
         shed_days = count(>(1e-3), d.load_shed), capped_rent_share = capped_share(y, c),
         load_twh = t[:load_twh], prod_cost = t[:prod_cost], load_payment = t[:load_payment],
         gen_revenue = t[:gen_revenue], congestion = t[:congestion], thermal_margin = t[:thermal_margin],
         wind_solar_revenue = t[:wind_solar_revenue], other_revenue = t[:other_revenue],
         curtail_wind_gwh = t[:curtail_wind_gwh], curtail_solar_gwh = t[:curtail_solar_gwh],
         load_shed_mwh = t[:load_shed_mwh], violation_mwh = t[:violation_mwh],
         mean_rating_ratio = mean(d.mean_rating_ratio), solve_hours = sum(d.seconds) / 3600,
         max_identity_gap = maximum(abs.(d.congestion .- d.rent_from_duals)))
    r = merge(r, NamedTuple(Symbol("loadpay_$z") => t[Symbol("loadpay_$z")] for z in ZONES),
              NamedTuple(Symbol("price_$z") => t[Symbol("loadpay_$z")] / t[Symbol("mwh_$z")] for z in ZONES))
    push!(rows, r)
end
isempty(rows) && error("no results under results/$tag")
mkpath(joinpath(ROOT, tag))
CSV.write(joinpath(ROOT, tag, "summary_annual.csv"), rows)
CSV.write(joinpath(ROOT, tag, "zone_prices.csv"),
          select(rows, :year, :case, :days, :complete, [Symbol("price_$z") for z in ZONES]...,
                 [:load_payment, :load_twh] => ((p, e) -> p ./ (e .* 1e6)) => :price_system))

# ---- case minus AAR over common dates ----------------------------------------------------------
function compare(case; by_month = false)
    out = DataFrame()
    pooled = Dict{Symbol,Float64}[]; pooled_a = Dict{Symbol,Float64}[]; ndays = 0
    for y in YEARS
        haskey(runs, (y, "AAR")) && haskey(runs, (y, case)) || continue
        a, x = runs[(y, "AAR")], runs[(y, case)]
        common = intersect(Set(a.date), Set(x.date))
        isempty(common) && continue
        a = a[in.(a.date, Ref(common)), :]; x = x[in.(x.date, Ref(common)), :]
        sort!(a, :date); sort!(x, :date)
        groups = by_month ? [(m, month.(a.date) .== m) for m in sort(unique(month.(a.date)))] : [(0, trues(size(a, 1)))]
        for (m, sel) in groups
            ta, tx = totals(a[sel, :]), totals(x[sel, :])
            push!(out, diffrow(y, m, sum(sel), isdone[(y, "AAR")] && isdone[(y, case)], ta, tx); cols = :union)
            by_month || (push!(pooled, tx); push!(pooled_a, ta); ndays += sum(sel))
        end
    end
    if !by_month && !isempty(pooled)                       # the whole study period
        add(ds) = Dict(k => sum(d[k] for d in ds) for k in keys(ds[1]))
        push!(out, diffrow(0, 0, ndays, all(out.complete), add(pooled_a), add(pooled)); cols = :union)
    end
    return out
end
function diffrow(y, m, n, complete, ta, tx)
    dd(k) = tx[k] - ta[k]
    r = Pair{Symbol,Any}[:year => y == 0 ? "all" : string(y), :month => m, :days => n, :complete => complete,
        :aar_load_payment => ta[:load_payment], :aar_prod_cost => ta[:prod_cost], :aar_congestion => ta[:congestion],
        :d_load_payment => dd(:load_payment), :d_load_payment_pct => 100 * dd(:load_payment) / ta[:load_payment],
        :d_prod_cost => dd(:prod_cost), :d_prod_cost_pct => 100 * dd(:prod_cost) / ta[:prod_cost],
        :d_thermal_margin => dd(:thermal_margin), :d_wind_solar_revenue => dd(:wind_solar_revenue),
        :d_other_revenue => dd(:other_revenue), :d_congestion => dd(:congestion),
        # what loads pay if congestion revenue is returned to them in full (as CRR auction revenue is in ERCOT)
        :d_load_payment_net_of_congestion => dd(:load_payment) - dd(:congestion)]
    # the decomposition is an identity; its residual should be rounding only
    g = Dict(r)
    push!(r, :decomposition_residual => g[:d_load_payment] - (g[:d_prod_cost] + g[:d_thermal_margin] +
                                        g[:d_wind_solar_revenue] + g[:d_other_revenue] + g[:d_congestion]))
    append!(r, [:aar_curtail_gwh => ta[:curtail_gwh], :d_curtail_gwh => dd(:curtail_gwh),
                :aar_load_shed_mwh => ta[:load_shed_mwh], :d_load_shed_mwh => dd(:load_shed_mwh),
                :d_violation_mwh => dd(:violation_mwh)])
    for z in ZONES
        append!(r, [Symbol("d_loadpay_$z") => dd(Symbol("loadpay_$z")),
                    Symbol("d_loadpay_pct_$z") => 100 * dd(Symbol("loadpay_$z")) / ta[Symbol("loadpay_$z")],
                    Symbol("d_price_$z") => tx[Symbol("loadpay_$z")] / tx[Symbol("mwh_$z")] - ta[Symbol("loadpay_$z")] / ta[Symbol("mwh_$z")]])
    end
    return (; r...)
end
lead = [:year, :month, :days, :complete]
for (case, file) in (("DLR", "dlr_vs_aar"), ("SLR", "slr_vs_aar"))
    for by_month in (false, true)
        t = compare(case; by_month = by_month)
        isempty(t) && continue
        t = select(t, lead, Not(lead))
        CSV.write(joinpath(ROOT, tag, file * (by_month ? "_monthly" : "") * ".csv"), by_month ? t : select(t, Not(:month)))
    end
end

# ---- overhead lines ranked by congestion rent under AAR (targeted-DLR experiment) ----------------
bind = DataFrame()
for y in YEARS
    f = joinpath(dir(base, y, "AAR"), "binding.csv")
    isfile(f) && filesize(f) > 0 && append!(bind, CSV.read(f, DataFrame); cols = :union)
end
if !isempty(bind) && hasproperty(bind, :overhead)
    b = bind[(bind.kind .!= "gtc") .& coalesce.(bind.overhead, false), :]
    b.rent = b.mu .* (b.limit .+ coalesce.(b.viol, 0.0))
    top = combine(groupby(b, [:l, :line, :kv]), :rent => sum => :rent, nrow => :binding_hours, :mu => mean => :mean_mu)
    sort!(top, :rent, rev = true)
    top.share = top.rent ./ sum(top.rent); top.cum_share = cumsum(top.share)
    CSV.write(joinpath(ROOT, base, "top_binding_AAR.csv"), top)
    for n in (25, 50)
        CSV.write(joinpath(ROOT, base, "dlr_lines_top$n.csv"), first(select(top, :l, :line, :kv, :rent), n))
    end
end

# ---- print ----------------------------------------------------------------------------------------
r1(x) = round.(x, digits = 1); r2(x) = round.(x, digits = 2)
println("results/$tag: ", size(rows, 1), " year-case runs")
show(select(rows, :year, :case, :days, :prod_cost => (x -> r2(x ./ 1e9)) => :cost_B,
            :load_payment => (x -> r2(x ./ 1e9)) => :loadpay_B, :congestion => (x -> r2(x ./ 1e9)) => :cong_B,
            [:curtail_wind_gwh, :curtail_solar_gwh] => ((a, b) -> r2((a .+ b) ./ 1e3)) => :curtail_TWh,
            :load_shed_mwh => (x -> round.(x)) => :shed_MWh, :shed_days, :violation_mwh => (x -> round.(x)) => :viol_MWh,
            :capped_rent_share => r2 => :cong_at_cap, :skipped_days,
            :max_identity_gap => (x -> round.(x)) => :id_gap, :solve_hours => r2 => :hours), allrows = true)
println()
f = joinpath(ROOT, tag, "dlr_vs_aar.csv")
if isfile(f)
    d = CSV.read(f, DataFrame)
    println("\nDLR minus AAR (common dates), \$ million unless noted")
    show(select(d, :year, :days, :d_load_payment => (x -> r1(x ./ 1e6)) => :dLoadPay, :d_load_payment_pct => r2 => :dLoadPay_pct,
                :d_prod_cost => (x -> r1(x ./ 1e6)) => :dCost, :d_thermal_margin => (x -> r1(x ./ 1e6)) => :dThermMargin,
                :d_wind_solar_revenue => (x -> r1(x ./ 1e6)) => :dWindSolarRev, :d_congestion => (x -> r1(x ./ 1e6)) => :dCongestion,
                :d_curtail_gwh => r1 => :dCurtail_GWh,
                [Symbol("d_loadpay_pct_$z") => r2 => Symbol(replace(z, "LZ_" => "d%_")) for z in ZONES]...,
                :decomposition_residual => (x -> round.(x)) => :resid), allrows = true)
    println()
end
