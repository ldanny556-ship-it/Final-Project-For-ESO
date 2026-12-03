# Hourly inputs for one study year on the fixed Texas2k network.
#
# Everything hourly is an ERCOT or weather observation; only its placement on the synthetic
# buses is an assumption:
#   * Load: ERCOT native load by weather zone, split over the zone's loads in proportion to
#     their load in the case file (the method of the course's 2025 data set).
#   * Wind and solar: plants are in service from their EIA-860M online month. Each plant's
#     hourly shape comes from the weather at its bus; every hour is then scaled so that the
#     fleet total equals ERCOT's metered wind (solar) output in that hour.
#   * Hydro: ERCOT's metered hydro output spread over the hydro units by capacity.
#   * Gas price: daily Henry Hub spot price.
# All series use the model clock: hour 1 = 1 Jan 00:00 CST, no daylight saving.

using XLSX, CSV, DataFrames, Dates, Serialization, Statistics

const RAW_DIR = joinpath(@__DIR__, "..", "data", "raw")
const WEATHER_ZONES = ["COAST", "EAST", "FWEST", "NORTH", "NCENT", "SOUTH", "SCENT", "WEST"]
const WZ_ALIASES = Dict("FAR_WEST" => "FWEST", "NORTH_C" => "NCENT", "SOUTHERN" => "SOUTH", "SOUTH_C" => "SCENT")
const GAS_TYPES = ("ng", "ct", "st")

# hourly ramp limit as a share of capacity; types not listed can cross their range within an hour
const RAMP_FRAC = Dict("nk" => 0.20, "co" => 0.60, "st" => 0.60)

struct YearInputs
    year::Int
    nh::Int
    load_share::Vector{Float64}      # each load's share of its weather zone
    load_wz::Vector{Int}             # weather zone (index into WEATHER_ZONES) of each load
    zone_load::Matrix{Float32}       # nh x 8, MW
    availf::Matrix{Float32}          # nh x ngen, available share of Pmax (0 before a unit's online date)
    gas_price::Vector{Float64}       # $/MMBtu per day
    system::DataFrame                # ERCOT hourly wind / solar / hydro output used for the calibration
end
inputs_file(year) = joinpath(@__DIR__, "..", "data", "processed", "inputs_$(year).bin")
load_inputs(year) = deserialize(inputs_file(year))::YearInputs

# all rows of a worksheet as vectors (works for the ERCOT files whose sheet dimension is wrong)
function sheet_rows(sh; ncol = 110)
    out = Vector{Any}[]
    for r in XLSX.eachrow(sh)
        push!(out, Any[XLSX.getdata(sh, XLSX.getcell(r, c)) for c = 1:ncol])
    end
    return out
end

# ERCOT native load by weather zone [nh x 8]. Rows are consecutive hours, so row i is model hour i.
function read_native_load(year)
    rows = XLSX.openxlsx(joinpath(RAW_DIR, "ercot", "Native_Load_$(year).xlsx")) do xf
        sheet_rows(xf[XLSX.sheetnames(xf)[1]]; ncol = 10)
    end
    header = [ismissing(h) ? "" : uppercase(strip(string(h))) for h in rows[1]]
    header = [get(WZ_ALIASES, h, h) for h in header]
    cols = [findfirst(==(z), header) for z in WEATHER_ZONES]
    @assert all(!isnothing, cols) "weather zone columns not found in $(header)"
    data = [r for r in rows[2:end] if r[cols[1]] isa Real]
    nh = Dates.daysinyear(year) * 24
    @assert length(data) == nh "Native_Load_$(year): $(length(data)) rows, expected $nh"
    return Float32[data[h][c] for h = 1:nh, c in cols]
end

# ERCOT hourly output [MW] by fuel from the 15-minute Fuel Mix Report
function read_fuel_mix(year, fuels)
    file = joinpath(RAW_DIR, "ercot", "IntGenbyFuel$(year).xlsx")
    series = Dict(f => Tuple{Date,Vector{Float64}}[] for f in fuels)
    XLSX.openxlsx(file) do xf
        for sn in XLSX.sheetnames(xf)
            length(sn) == 3 && sn in Dates.ENGLISH.months_abbr || continue
            for r in sheet_rows(xf[sn])
                (r[1] isa Date || r[1] isa DateTime) && r[2] isa AbstractString || continue
                f = strip(r[2])
                haskey(series, f) || continue
                v = Float64[x for x in r[5:end] if x isa Real]          # MWh per 15 min, 00:15 ... 24:00
                # Fall-back day (first Sunday of November): the first pass through 01:15-02:00 (CDT) is in
                # four extra columns after 24:00 ("01:15 (DST)" ... "02:00 (DST)"). Put it back in time order.
                # (The spring-forward day has 92 intervals and needs nothing.)
                length(v) == 100 && (v = [v[1:4]; v[97:100]; v[5:96]])
                push!(series[f], (Date(r[1]), v))
            end
        end
    end
    nh = Dates.daysinyear(year) * 24
    out = Dict{String,Vector{Float64}}()
    for f in fuels
        isempty(series[f]) && (out[f] = zeros(nh); continue)
        q = reduce(vcat, [v for (_, v) in sort(series[f], by = first)])
        # intervals are consecutive, so four of them make one model hour; tolerate a few missing ones
        abs(length(q) - 4nh) <= 8 || error("$f $year: $(length(q)) intervals, expected $(4nh)")
        q = length(q) >= 4nh ? q[1:4nh] : vcat(q, fill(q[end], 4nh - length(q)))
        out[f] = [sum(@view q[4h-3:4h]) for h = 1:nh]
    end
    return out
end

# (year, month) each EIA generator came online, from the EIA-860M operating inventory
function read_online_dates()
    rows = XLSX.openxlsx(joinpath(RAW_DIR, "eia", "december_generator2025.xlsx")) do xf
        sheet_rows(xf["Operating"]; ncol = 20)
    end
    ih = findfirst(r -> r[1] isa AbstractString && r[1] == "Entity ID", rows)
    hdr = string.(coalesce.(rows[ih], ""))
    cp, cg, cm, cy = (findfirst(==(n), hdr) for n in ("Plant ID", "Generator ID", "Operating Month", "Operating Year"))
    d = Dict{Tuple{Int,String},Tuple{Int,Int}}()
    for r in rows[ih+1:end]
        r[cp] isa Real && r[cy] isa Real && r[cm] isa Real || continue
        d[(Int(r[cp]), strip(string(r[cg])))] = (Int(r[cy]), Int(r[cm]))
    end
    return d
end

# daily Henry Hub price for the year, days without a quote take the previous quote
function read_gas_price(year)
    df = CSV.read(joinpath(RAW_DIR, "eia", "henry_hub_daily.csv"), DataFrame; types = Dict(1 => Date, 2 => String))
    price = Dict(d => tryparse(Float64, coalesce(p, "")) for (d, p) in zip(df[:, 1], df[:, 2]))
    out = Float64[]
    last = NaN
    for d in Date(year - 1, 12, 25):Day(1):Date(year, 12, 31)
        p = get(price, d, nothing)
        isnothing(p) || (last = p)
        Dates.year(d) == year && push!(out, last)
    end
    @assert !any(isnan, out)
    return out
end

# generic wind power curve (cut-in 3, rated 12, cut-out 25 m/s) at hub height, from the 50 m wind
function wind_cf(v50)
    v = v50 * (100 / 50)^0.143
    return v < 3 ? 0.0 : v < 12 ? (v^3 - 27) / (1728 - 27) : v <= 25 ? 1.0 : 0.0
end

# scale the weather-based shapes so the online fleet's total equals the metered output of each hour
function calibrate!(cf, cap_online, target)
    nh, n = size(cf)
    for h = 1:nh
        cap = @view cap_online[h, :]
        tgt = min(target[h], sum(cap))
        if tgt <= 0
            cf[h, :] .= 0; continue
        end
        raw = Float64.(@view cf[h, :])
        sum(cap .* raw) < 1e-3 * tgt && (raw .= 1.0)          # no usable shape this hour: spread by capacity
        x = zeros(n); free = trues(n); rest = tgt
        for _ = 1:20                                           # units that hit their capacity are fixed at 1
            alpha = rest / sum(cap[free] .* raw[free])
            over = free .& (alpha .* raw .>= 1)
            if !any(over)
                x[free] .= alpha .* raw[free]; break
            end
            x[over] .= 1; free[over] .= false; rest = tgt - sum(cap[.!free] .* x[.!free])
            any(free) && sum(cap[free] .* raw[free]) > 0 || break
        end
        cf[h, :] .= x
    end
    return cf
end

function build_inputs(year, bus, gen, load, wx)
    nh = Dates.daysinyear(year) * 24
    ngen = size(gen, 1)
    month_of_hour = [Dates.month(DateTime(year, 1, 1) + Hour(h - 1)) for h = 1:nh]

    # load
    zone_load = read_native_load(year)
    load_wz = [findfirst(==(bus.weather_zone[b]), WEATHER_ZONES) for b in load.bus]
    zone_pd = [sum(load.pd[load_wz .== z]) for z = 1:8]
    load_share = load.pd ./ zone_pd[load_wz]

    # In-service flags from EIA online dates. Units of the case that are not in the December 2025
    # operating inventory are recent or planned projects; they are in service in 2025 only, as in the
    # course's 2025 data set.
    online_date = read_online_dates()
    online = trues(nh, ngen)
    nmatch = 0
    for g = 1:ngen
        key = (Int(gen.eia_plant[g]), strip(string(gen.eia_gen[g])))
        nmatch += haskey(online_date, key)
        oy, om = get(online_date, key, (2025, 1))
        for h = 1:nh
            online[h, g] = (oy, om) <= (year, month_of_hour[h])
        end
    end

    # availability
    mix = read_fuel_mix(year, ["Wind", "Solar", "Hydro"])
    availf = ones(Float32, nh, ngen)
    for (t, fuel, shape) in (("wd", "Wind", (h, k) -> wind_cf(wx.v50[h, k])), ("pv", "Solar", (h, k) -> wx.S[h, k] / 1000))
        idx = findall(gen.type .== t)
        cells = [wx.index[cell_key(bus.lat[b], bus.lon[b])] for b in gen.bus[idx]]
        cf = Float64[shape(h, k) for h = 1:nh, k in cells]
        cap = [online[h, g] ? gen.pmax[g] : 0.0 for h = 1:nh, g in idx]
        calibrate!(cf, cap, mix[fuel])
        availf[:, idx] .= cf
    end
    hy = findall(gen.type .== "hy")
    availf[:, hy] .= min.(1.0, mix["Hydro"] ./ sum(gen.pmax[hy]))
    availf[:, gen.type .== "es"] .= 0          # batteries are left out of the model
    availf[.!online] .= 0

    system = DataFrame(hour = 1:nh, wind = mix["Wind"], solar = mix["Solar"], hydro = mix["Hydro"],
                       load = vec(sum(zone_load, dims = 2)))
    println("  $year: load ", round(sum(zone_load) / 1e6, digits = 1), " TWh, peak ", round(maximum(system.load) / 1e3, digits = 1),
            " GW | EIA dates for $nmatch of $ngen units | year-end fleet: wind ",
            round(sum(gen.pmax[(gen.type .== "wd") .& online[end, :]]) / 1e3, digits = 1), " GW, solar ",
            round(sum(gen.pmax[(gen.type .== "pv") .& online[end, :]]) / 1e3, digits = 1), " GW, thermal ",
            round(sum(gen.pmax[in.(gen.type, Ref(("nk", "co", "ng", "ct", "st", "oil"))) .& online[end, :]]) / 1e3, digits = 1), " GW")
    for (t, fuel) in (("wd", "Wind"), ("pv", "Solar"))
        idx = findall(gen.type .== t)
        got = sum(availf[:, idx] * gen.pmax[idx])
        println("         $fuel: ERCOT ", round(sum(mix[fuel]) / 1e6, digits = 2), " TWh, placed on the grid ", round(got / 1e6, digits = 2), " TWh")
    end
    return YearInputs(year, nh, load_share, load_wz, zone_load, availf, read_gas_price(year), system)
end

# Unit energy cost [$/MWh] at a gas price. Gas units: heat rate x gas price, where the EIA heat
# rate of the unit's type is scaled by the unit's cost coefficient in the original TAMU case
# relative to its type (keeps the efficiency ranking between units). Other units: case-file cost.
function heat_rates(gen)
    hr = zeros(size(gen, 1))
    for g = 1:size(gen, 1)
        gen.type[g] in GAS_TYPES || continue
        same = findall((gen.type .== gen.type[g]) .& isequal.(gen.heat_rate_btu_kwh, gen.heat_rate_btu_kwh[g]))
        c1 = Float64.(coalesce.(gen.tamu_c1[same], 0.0))
        rel = gen.tamu_c1[g] > 0 && mean(c1) > 0 ? gen.tamu_c1[g] / mean(c1) : 1.0
        hr[g] = gen.heat_rate_btu_kwh[g] / 1000 * rel          # MMBtu/MWh
    end
    return hr
end
unit_costs(gen, hr, gas_price) = [gen.type[g] in GAS_TYPES ? hr[g] * gas_price : gen.cost[g] for g = 1:size(gen, 1)]

# model inputs of day d: hours, demand [nload x 24], available capacity [ngen x 24]
function day_inputs(inp::YearInputs, gen, d)
    hours = (24 * (d - 1) + 1):(24 * d)
    pd = [inp.load_share[i] * inp.zone_load[h, inp.load_wz[i]] for i in eachindex(inp.load_share), h in hours]
    avail = [gen.pmax[g] * inp.availf[h, g] for g = 1:size(gen, 1), h in hours]
    return hours, Float64.(pd), Float64.(avail)
end
