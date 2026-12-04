# Light validation of the AAR baseline against ERCOT's actual real-time load zone prices.
#
#   julia --project=. scripts/07_validate.jl [tag, default main] [case, default AAR]
#
# Needs scripts/03 (ERCOT price workbooks) and finished or partial runs of scripts/05.
# Writes
#   data/processed/ercot_rtm_lz_hourly.csv   actual hourly prices in the model clock (kept in the repo)
#   results/<tag>/validation_annual.csv       one row per year: model vs actual, all hours and normal hours
#   results/<tag>/figures/validation.png      system price and West-North spread by year
#
# What is compared (only over the hours the model has run):
#   * load-weighted average price of each load zone and of the system, model vs ERCOT actual
#   * the same over "normal" hours, when ERCOT's bus-average hub price was below $200/MWh. Above that
#     the price is set by scarcity pricing (ORDC adders), which a cost-based dispatch leaves out by
#     design (Section 3 of the proposal); $200/MWh is above every unit's energy cost in the model.
#   * the West - North spread, the price signal of the West Texas export congestion that DLR relaxes,
#     and the share of hours in which it exceeds $5/MWh
#   * the hourly correlation of model and actual prices over normal hours

include(joinpath(@__DIR__, "..", "src", "network.jl"))
include(joinpath(@__DIR__, "..", "src", "inputs.jl"))
using Plots, Printf

tag = length(ARGS) >= 1 ? ARGS[1] : "main"
case = length(ARGS) >= 2 ? ARGS[2] : "AAR"
const POINTS = ["LZ_HOUSTON", "LZ_NORTH", "LZ_SOUTH", "LZ_WEST", "HB_BUSAVG"]
const NORMAL_CAP = 200.0
const SPREAD_GAP = 5.0
actual_file = joinpath(@__DIR__, "..", "data", "processed", "ercot_rtm_lz_hourly.csv")

# ---------------------------------------------------------------------------------------------
# 1. ERCOT 15-minute settlement point prices -> hourly averages in the model clock (CST, no DST)
# ---------------------------------------------------------------------------------------------
# ERCOT publishes in Central Prevailing Time with hour-ending labels. DST runs from 02:00 on the
# second Sunday of March to 02:00 on the first Sunday of November; on that day the second 01:00
# hour is flagged as repeated and is standard time.
function dst_bounds(y)
    mar = Date(y, 3, 1); start = mar + Day(mod(7 - dayofweek(mar), 7) + 7)   # second Sunday
    nov = Date(y, 11, 1); stop = nov + Day(mod(7 - dayofweek(nov), 7))      # first Sunday
    return start, stop
end
function is_dst(d::Date, h0::Int, repeated::Bool)
    start, stop = dst_bounds(year(d))
    start < d < stop && return true
    d == start && return h0 >= 2
    d == stop && return h0 == 0 || (h0 == 1 && !repeated)
    return false
end
todate(x) = x isa Date ? x : x isa DateTime ? Date(x) : Date(strip(string(x)), dateformat"mm/dd/yyyy")
toint(x) = x isa Real ? Int(x) : parse(Int, strip(string(x)))

function read_rtm(y)
    dir = joinpath(RAW_DIR, "ercot")
    f = joinpath(dir, only(filter(n -> occursin("RTMLZHBSPP_$y", n) && endswith(n, ".xlsx"), readdir(dir))))
    nh = Dates.daysinyear(y) * 24
    total = zeros(nh, length(POINTS)); count = zeros(Int, nh, length(POINTS))
    col = Dict(p => k for (k, p) in enumerate(POINTS))
    t0 = DateTime(y, 1, 1)
    XLSX.openxlsx(f) do xf
        for sn in XLSX.sheetnames(xf)
            for r in sheet_rows(xf[sn]; ncol = 7)
                r[7] isa Real || continue
                name, ptype = strip(string(r[5])), strip(string(r[6]))
                haskey(col, name) || continue
                startswith(name, "LZ_") && ptype != "LZ" && continue          # skip the LZEW rows
                d = todate(r[1]); h0 = toint(r[2]) - 1
                t = DateTime(d) + Hour(h0) - Hour(is_dst(d, h0, strip(string(r[4])) == "Y") ? 1 : 0)
                h = Dates.value(Hour(t - t0)) + 1
                1 <= h <= nh || continue
                total[h, col[name]] += r[7]; count[h, col[name]] += 1
            end
        end
    end
    price = total ./ max.(count, 1)
    # a missing hour (none expected) takes the previous hour's price
    for k in eachindex(POINTS), h = 2:nh
        count[h, k] == 0 && (price[h, k] = price[h-1, k])
    end
    df = DataFrame(year = y, h = 1:nh, date = Date.(t0 .+ Hour.(0:nh-1)), hour = mod.(0:nh-1, 24))
    for (k, p) in enumerate(POINTS)
        df[!, p] = round.(price[:, k], digits = 3)
    end
    @printf("  %d: %d hours, %d with no price\n", y, nh, sum(count[:, 1] .== 0))
    return df
end

if isfile(actual_file)
    actual = CSV.read(actual_file, DataFrame)
else
    println("extracting ERCOT real-time load zone prices")
    actual = reduce(vcat, [read_rtm(y) for y in 2019:2025])
    CSV.write(actual_file, actual)
end

# ---------------------------------------------------------------------------------------------
# 2. Compare with the model, year by year
# ---------------------------------------------------------------------------------------------
lz_of_wz = [LOAD_ZONE[w] for w in WEATHER_ZONES]
wavg(x, w) = sum(x .* w) / sum(w)
rows = DataFrame()
profile = DataFrame()          # West - North spread by hour of day (normal hours), per year
for y in 2019:2025
    f = joinpath(@__DIR__, "..", "results", tag, "$(y)_$(case)", "hourly.csv")
    isfile(f) || continue
    m = CSV.read(f, DataFrame)
    m.h = [Dates.value(d - Date(y, 1, 1)) * 24 + hr + 1 for (d, hr) in zip(m.date, m.hour)]
    a = actual[actual.year .== y, :]
    j = innerjoin(m, a, on = :h, makeunique = true)
    inp = load_inputs(y)
    w = Dict(z => vec(sum(inp.zone_load[j.h, lz_of_wz .== z], dims = 2)) for z in ZONES)
    wsys = sum(w[z] for z in ZONES)
    normal = j.HB_BUSAVG .< NORMAL_CAP
    r = Dict{Symbol,Any}(:year => y, :case => case, :hours => size(j, 1), :complete => size(j, 1) == inp.nh,
                         :normal_hours => sum(normal))
    for (sel, sfx) in ((trues(size(j, 1)), ""), (normal, "_normal"))
        for z in ZONES
            r[Symbol("actual_$(z)$sfx")] = wavg(j[sel, z], w[z][sel])
            r[Symbol("model_$(z)$sfx")] = wavg(j[sel, "price_$z"], w[z][sel])
        end
        r[Symbol("actual_system$sfx")] = sum(wavg(j[sel, z], w[z][sel]) * sum(w[z][sel]) for z in ZONES) / sum(wsys[sel])
        r[Symbol("model_system$sfx")] = sum(wavg(j[sel, "price_$z"], w[z][sel]) * sum(w[z][sel]) for z in ZONES) / sum(wsys[sel])
        sa = j[sel, "LZ_WEST"] .- j[sel, "LZ_NORTH"]; sm = j[sel, "price_LZ_WEST"] .- j[sel, "price_LZ_NORTH"]
        r[Symbol("actual_west_minus_north$sfx")] = mean(sa)
        r[Symbol("model_west_minus_north$sfx")] = mean(sm)
        r[Symbol("actual_share_spread_gt5$sfx")] = mean(abs.(sa) .> SPREAD_GAP)
        r[Symbol("model_share_spread_gt5$sfx")] = mean(abs.(sm) .> SPREAD_GAP)
    end
    sys_a = sum(j[normal, z] .* w[z][normal] for z in ZONES) ./ wsys[normal]
    sys_m = sum(j[normal, "price_$z"] .* w[z][normal] for z in ZONES) ./ wsys[normal]
    r[:corr_system_normal] = cor(sys_a, sys_m)
    r[:corr_west_minus_north_normal] = cor(j[normal, "LZ_WEST"] .- j[normal, "LZ_NORTH"], j[normal, "price_LZ_WEST"] .- j[normal, "price_LZ_NORTH"])
    push!(rows, NamedTuple(r); cols = :union)
    jn = j[normal, :]
    append!(profile, combine(groupby(jn, :hour), nrow => :n,
                             [:LZ_WEST, :LZ_NORTH] => ((w, x) -> mean(w .- x)) => :actual_west_minus_north,
                             [:price_LZ_WEST, :price_LZ_NORTH] => ((w, x) -> mean(w .- x)) => :model_west_minus_north) |>
                     df -> insertcols!(df, 1, :year => y))
end
CSV.write(joinpath(@__DIR__, "..", "results", tag, "validation_hour_of_day.csv"), profile)
pooled = combine(groupby(profile, :hour), [:actual_west_minus_north, :n] => ((v, n) -> sum(v .* n) / sum(n)) => :actual,
                 [:model_west_minus_north, :n] => ((v, n) -> sum(v .* n) / sum(n)) => :model)
sort!(pooled, :hour)
isempty(rows) && error("no model results under results/$tag for $case")
lead = [:year, :case, :hours, :complete, :normal_hours]
rows = select(rows, lead, Not(lead))
CSV.write(joinpath(@__DIR__, "..", "results", tag, "validation_annual.csv"), rows)

r2(x) = round.(x, digits = 2)
show(select(rows, :year, :hours, :complete, :normal_hours,
            :actual_system => r2 => :act_all, :model_system => r2 => :mod_all,
            :actual_system_normal => r2 => :act_norm, :model_system_normal => r2 => :mod_norm,
            :actual_west_minus_north_normal => r2 => :act_WmN, :model_west_minus_north_normal => r2 => :mod_WmN,
            :actual_share_spread_gt5_normal => r2 => :act_gt5, :model_share_spread_gt5_normal => r2 => :mod_gt5,
            :corr_system_normal => r2 => :r_sys, :corr_west_minus_north_normal => r2 => :r_WmN), allrows = true)
println()

# ---------------------------------------------------------------------------------------------
# 3. Figure: two panels, one measure each (no dual axis)
# ---------------------------------------------------------------------------------------------
# Colors: slots 1-2 of the reference categorical palette (validated all-pairs, light mode).
# The two ERCOT series are one hue: solid = all hours, dashed = normal hours.
MODEL_C, ACTUAL_C, INK, INK2 = "#257de0", "#f47230", "#191919", "#666666"
gr()
default(fontfamily = "Helvetica", guidefontcolor = INK2, tickfontcolor = INK2, titlefontcolor = INK,
        foreground_color_axis = "#bbbbbb", foreground_color_border = "#bbbbbb",
        gridalpha = 0.12, gridlinewidth = 1, framestyle = :axes, legendfontcolor = INK, legend_foreground_color = nothing,
        titlefontsize = 9, guidefontsize = 8, tickfontsize = 7, legendfontsize = 7, dpi = 300)   # sized for the report page
yrs = rows.year
xt = (yrs, string.(yrs) .* [c ? "" : "*" for c in rows.complete])
p1 = plot(title = "(a) System average energy price, by year", ylabel = "\$/MWh (load-weighted)",
          legend = :outerbottom, legend_columns = 2, ylims = (0, :auto), xticks = xt,
          xlims = (minimum(yrs) - 0.4, maximum(yrs) + 0.4))
plot!(p1, yrs, rows.actual_system, label = "ERCOT actual, all hours", color = ACTUAL_C, lw = 2, marker = :circle, ms = 5, msw = 0)
plot!(p1, yrs, rows.actual_system_normal, label = "ERCOT actual, hours < \$200", color = ACTUAL_C, lw = 2, ls = :dash, marker = :circle, ms = 5, msw = 0)
plot!(p1, yrs, rows.model_system, label = "Model ($case)", color = MODEL_C, lw = 2, marker = :diamond, ms = 6, msw = 0)

p2 = plot(title = "(b) West minus North by hour (CST), hours < \$200", ylabel = "\$/MWh",
          legend = :outerbottom, legend_columns = 2, xlims = (-0.5, 23.5),
          xticks = (0:6:18, [lpad(h, 2, '0') * ":00" for h in 0:6:18]))   # hour beginning
hline!(p2, [0], color = "#bbbbbb", lw = 1, label = "")
plot!(p2, pooled.hour, pooled.actual, label = "ERCOT actual", color = ACTUAL_C, lw = 2, ls = :dash, marker = :circle, ms = 4, msw = 0)
plot!(p2, pooled.hour, pooled.model, label = "Model ($case)", color = MODEL_C, lw = 2, marker = :diamond, ms = 5, msw = 0)

fig = plot(p1, p2, layout = (1, 2), size = (720, 300), left_margin = 3Plots.mm, bottom_margin = 2Plots.mm)
figdir = joinpath(@__DIR__, "..", "results", tag, "figures"); mkpath(figdir)
savefig(fig, joinpath(figdir, "validation.png"))
println("saved results/$tag/figures/validation.png", all(rows.complete) ? "" : "  (* = year not finished)")
