# Figures and the main table of the report, from the tables written by scripts/06_summarize.jl.
#
#   julia --project=. scripts/08_figures.jl [tag, default main]
#
# Every figure reads only results/<tag>/dlr_vs_aar*.csv, which are its backup data.
#   figures/fig_decomposition.png  DLR - AAR change in load payment by year, split into its parts
#   figures/fig_zones.png          DLR - AAR change in each load zone's payment, % by year
#   figures/fig_monthly.png        DLR - AAR change by calendar month, gross and net of congestion revenue
#   table_main.csv                 whole-period table: AAR level, DLR - AAR change and its parts, by zone

using CSV, DataFrames, Plots, Printf, Dates

tag = length(ARGS) >= 1 ? ARGS[1] : "main"
dir = joinpath(@__DIR__, "..", "results", tag)
figdir = joinpath(dir, "figures"); mkpath(figdir)
ann = CSV.read(joinpath(dir, "dlr_vs_aar.csv"), DataFrame; types = Dict(:year => String))
mon = CSV.read(joinpath(dir, "dlr_vs_aar_monthly.csv"), DataFrame)
years = ann[ann.year .!= "all", :]
total = ann[ann.year .== "all", :]
const ZONES = ["LZ_HOUSTON", "LZ_NORTH", "LZ_SOUTH", "LZ_WEST"]
zname(z) = titlecase(replace(z, "LZ_" => ""))
M = 1e6

# Reference palette (light mode): categorical slots in fixed order, text inks, diverging blue/red
# with a gray midpoint. See the dataviz notes in README.
SLOT = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac"]
INK, INK2, GRID = "#191919", "#666666", "#bbbbbb"
# Sizes are for the report page: size / 100 = inches at full scale (Figure 1 spans the text width,
# Figures 2a and 2b sit side by side), saved at 300 dpi.
gr()
default(fontfamily = "Helvetica", guidefontcolor = INK2, tickfontcolor = INK2, titlefontcolor = INK,
        foreground_color_axis = GRID, foreground_color_border = GRID, gridalpha = 0.12, framestyle = :axes,
        legendfontcolor = INK, legend_foreground_color = nothing, titlefontsize = 9, guidefontsize = 8,
        tickfontsize = 7, legendfontsize = 7, dpi = 300)
partial = [!c for c in years.complete]
xlabels = years.year .* [p ? "*" : "" for p in partial]
note = any(partial) ? "  (* = part of the year)" : ""

# ---- Figure 1: decomposition of the change in load payment ------------------------------------
parts = [(:d_congestion, "Congestion revenue"), (:d_prod_cost, "Production cost"),
         (:d_thermal_margin, "Thermal generators' margin"), (:d_wind_solar_revenue, "Wind and solar revenue"),
         (:d_other_revenue, "Other zero-cost units' revenue")]
x = 1:size(years, 1)
p1 = plot(title = "Change in what loads pay, DLR minus AAR, and where it comes from" * note,
          ylabel = "\$ million per year", legend = :outerright, xticks = (x, xlabels), size = (680, 290),
          left_margin = 3Plots.mm, bottom_margin = 2Plots.mm)
hline!(p1, [0], color = GRID, lw = 1, label = "")
pos = zeros(length(x)); neg = zeros(length(x))
for (k, (col, label)) in enumerate(parts)
    v = years[!, col] ./ M
    lo = [vi >= 0 ? pos[i] : neg[i] + vi for (i, vi) in enumerate(v)]
    hi = [vi >= 0 ? pos[i] + vi : neg[i] for (i, vi) in enumerate(v)]
    bar!(p1, x, hi, fillrange = lo, bar_width = 0.62, color = SLOT[k], linecolor = :white, linewidth = 1, label = label)
    pos .+= max.(v, 0); neg .+= min.(v, 0)
end
scatter!(p1, x, years.d_load_payment ./ M, color = INK, markershape = :diamond, ms = 7, msw = 0,
         label = "Total change in load payment")
for (i, v) in enumerate(years.d_load_payment ./ M)
    annotate!(p1, x[i] + 0.36, v, text(@sprintf("%+.0f", v), 7, INK, :left))
end
lo_all = min(minimum(neg), minimum(years.d_load_payment ./ M), 0.0)
hi_all = max(maximum(pos), maximum(years.d_load_payment ./ M), 0.0)
pad = 0.08 * max(hi_all - lo_all, 1.0)
plot!(p1, ylims = (lo_all - pad, hi_all + pad), xlims = (0.4, length(x) + 0.75))
savefig(p1, joinpath(figdir, "fig_decomposition.png"))

# ---- Figure 2: change in each zone's payment, % --------------------------------------------------
Z = Matrix(years[:, [Symbol("d_loadpay_pct_$z") for z in ZONES]])'          # zones x years
lim = max(maximum(abs, Z), 1.0)
div = cgrad(["#1757ac", "#84b9f3", "#efefef", "#f5a3a3", "#c42f30"], [0, 0.35, 0.5, 0.65, 1])
p2 = heatmap(1:size(Z, 2), 1:size(Z, 1), Z, c = div, clims = (-lim, lim), xticks = (1:size(Z, 2), xlabels),
             yticks = (1:length(ZONES), zname.(ZONES)), yflip = true, colorbar_title = "% change",
             title = "(a) Change in each zone's payment, DLR minus AAR (%)" * note, size = (400, 250),
             left_margin = 1Plots.mm, framestyle = :box)
for i in axes(Z, 1), j in axes(Z, 2)
    annotate!(p2, j, i, text(@sprintf("%+.1f", Z[i, j]), 7, abs(Z[i, j]) > 0.6lim ? :white : INK))
end
savefig(p2, joinpath(figdir, "fig_zones.png"))

# ---- Figure 3: by calendar month, pooled over years -----------------------------------------------
g = combine(groupby(mon, :month), :d_load_payment => sum => :gross, :d_load_payment_net_of_congestion => sum => :net,
            :aar_load_payment => sum => :base, :days => sum => :days)
sort!(g, :month)
p3 = plot(title = "(b) DLR minus AAR by month, all years pooled", ylabel = "% of AAR load payment",
          xticks = (1:12, first.(Dates.monthabbr.(1:12), 1)), xlims = (0.5, 12.5), legend = :bottomleft, size = (400, 250),
          left_margin = 1Plots.mm)
hline!(p3, [0], color = GRID, lw = 1, label = "")
plot!(p3, g.month, 100 .* g.gross ./ g.base, color = SLOT[1], lw = 2, marker = :circle, ms = 4, msw = 0,
      label = "What loads pay")
plot!(p3, g.month, 100 .* g.net ./ g.base, color = SLOT[2], lw = 2, ls = :dash, marker = :diamond, ms = 5, msw = 0,
      label = "Net of congestion revenue")
savefig(p3, joinpath(figdir, "fig_monthly.png"))

# ---- Main table: the whole study period --------------------------------------------------------
t = total[1, :]
rows = [("Days compared", string(t.days)),
        ("Load payment under AAR (\$ million)", @sprintf("%.0f", t.aar_load_payment / M)),
        ("Change in load payment (\$ million)", @sprintf("%+.0f (%+.2f%%)", t.d_load_payment / M, t.d_load_payment_pct)),
        ("  of which: congestion revenue", @sprintf("%+.0f", t.d_congestion / M)),
        ("  production cost", @sprintf("%+.0f (%+.2f%%)", t.d_prod_cost / M, t.d_prod_cost_pct)),
        ("  thermal generators' margin", @sprintf("%+.0f", t.d_thermal_margin / M)),
        ("  wind and solar revenue", @sprintf("%+.0f", t.d_wind_solar_revenue / M)),
        ("  other zero-cost units' revenue", @sprintf("%+.0f", t.d_other_revenue / M)),
        ("Change net of congestion revenue (\$ million)", @sprintf("%+.0f", t.d_load_payment_net_of_congestion / M)),
        ("Change in curtailment (GWh)", @sprintf("%+.0f (AAR: %.0f)", t.d_curtail_gwh, t.aar_curtail_gwh)),
        ("Change in load shed (MWh)", @sprintf("%+.0f (AAR: %.0f)", t.d_load_shed_mwh, t.aar_load_shed_mwh))]
for z in ZONES
    push!(rows, ("Change in $(zname(z)) zone payment", @sprintf("%+.0f \$M (%+.2f%%)", t[Symbol("d_loadpay_$z")] / M, t[Symbol("d_loadpay_pct_$z")])))
end
table = DataFrame(item = first.(rows), value = last.(rows))
CSV.write(joinpath(dir, "table_main.csv"), table)
show(table, allrows = true, truncate = 60); println()
println("saved results/$tag/figures/fig_decomposition.png, fig_zones.png, fig_monthly.png and table_main.csv")
