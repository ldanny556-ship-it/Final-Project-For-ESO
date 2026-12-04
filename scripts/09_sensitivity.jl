# Sensitivity table: the DLR - AAR result of each experiment next to the main run, over the same
# complete years. Run scripts/06_summarize.jl for every tag first (for a DLR-only experiment:
# `06_summarize.jl <tag> main`).
#
#   julia --project=. scripts/09_sensitivity.jl [tags...]   (default: every results/ folder with a dlr_vs_aar.csv)
#
# Writes results/sensitivity.csv.

using CSV, DataFrames, Printf

root = joinpath(@__DIR__, "..", "results")
tags = isempty(ARGS) ? [t for t in readdir(root) if isfile(joinpath(root, t, "dlr_vs_aar.csv")) && t != "main"] : ARGS
read_years(t) = (d = CSV.read(joinpath(root, t, "dlr_vs_aar.csv"), DataFrame; types = Dict(:year => String));
                 d[(d.year .!= "all") .& d.complete, :])
isfile(joinpath(root, "main", "dlr_vs_aar.csv")) ||
    error("results/main/dlr_vs_aar.csv not found: run the main study and scripts/06_summarize.jl first")
main = read_years("main")
const COLS = [:aar_load_payment, :d_load_payment, :d_congestion, :d_prod_cost, :d_load_payment_net_of_congestion,
              :d_curtail_gwh, :d_loadpay_LZ_WEST, :d_loadpay_LZ_HOUSTON, :aar_load_shed_mwh, :d_load_shed_mwh]
function sums(d, years)
    s = d[in.(d.year, Ref(years)), :]
    return Dict(c => sum(s[!, c]) for c in COLS)
end
out = DataFrame()
for t in ["main"; tags]
    d = t == "main" ? main : read_years(t)
    yrs = intersect(Set(d.year), Set(main.year))
    isempty(yrs) && (println("skip $t: no complete year in common with main"); continue)
    for (name, src) in (t == "main" ? [("main", main)] : [("main (same years)", main), (t, d)])
        s = sums(src, yrs)
        push!(out, (experiment = name == "main (same years)" ? "main, years of $t" : name,
                    years = join(sort(collect(yrs)), " "),
                    aar_load_payment_M = s[:aar_load_payment] / 1e6,
                    d_load_payment_M = s[:d_load_payment] / 1e6,
                    d_load_payment_pct = 100 * s[:d_load_payment] / s[:aar_load_payment],
                    d_congestion_M = s[:d_congestion] / 1e6, d_prod_cost_M = s[:d_prod_cost] / 1e6,
                    d_net_of_congestion_M = s[:d_load_payment_net_of_congestion] / 1e6,
                    d_curtail_gwh = s[:d_curtail_gwh], d_west_M = s[:d_loadpay_LZ_WEST] / 1e6,
                    d_houston_M = s[:d_loadpay_LZ_HOUSTON] / 1e6,
                    aar_load_shed_mwh = s[:aar_load_shed_mwh], d_load_shed_mwh = s[:d_load_shed_mwh]))
    end
end
CSV.write(joinpath(root, "sensitivity.csv"), out)
show(transform(out, names(out, Real) .=> (x -> round.(x, digits = 1)) .=> names(out, Real)), allrows = true, truncate = 40)
println()
