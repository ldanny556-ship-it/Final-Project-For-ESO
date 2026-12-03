# Network loader for the Texas2k series25 case (ercot2025_matpower_data/).
# Based on load_opf_data from the course notebook, with the extra columns the DLR study needs:
# bus kV / lat / lon / weather zone / load zone, and for each branch its reactance-based
# susceptance, voltage class, whether it is an overhead line, its midpoint and its bearing.

using PowerModels, DataFrames, CSV, Memento, Logging
Memento.config!("error")
Memento.setlevel!(Memento.getlogger(PowerModels), "error")
Logging.disable_logging(Logging.Warn)

const CASE_DIR  = joinpath(@__DIR__, "..", "ercot2025_matpower_data")
const CASE_FILE = joinpath(CASE_DIR, "Texas2k_series25_2025.m")

# ERCOT settles load in four competitive load zones; the case has the eight weather zones.
# This mapping is an assumption (the real zone boundaries follow utility service areas).
const LOAD_ZONE = Dict("COAST" => "LZ_HOUSTON",
                       "NORTH" => "LZ_NORTH", "NCENT" => "LZ_NORTH", "EAST" => "LZ_NORTH",
                       "SOUTH" => "LZ_SOUTH", "SCENT" => "LZ_SOUTH",
                       "WEST"  => "LZ_WEST",  "FWEST" => "LZ_WEST")
const ZONES = ["LZ_HOUSTON", "LZ_NORTH", "LZ_SOUTH", "LZ_WEST"]

# compass bearing [deg, 0 = north, clockwise] of the line from (lat1, lon1) to (lat2, lon2)
function bearing(lat1, lon1, lat2, lon2)
    p1, p2, dl = deg2rad(lat1), deg2rad(lat2), deg2rad(lon2 - lon1)
    y = sin(dl) * cos(p2)
    x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
    return mod(rad2deg(atan(y, x)), 360.0)
end

"""
    load_network(path = CASE_FILE)

Returns `bus, gen, load, branch` DataFrames, all power in MW.
Row i of `bus` is column i of the hourly capacity-factor files, row i of `load` is column i of
the demand file, and row i of `gen` / `branch` is row i of mpc.gen / mpc.branch.
"""
function load_network(path = CASE_FILE)
    nd = make_basic_network(PowerModels.parse_file(path, validate = true))
    base = nd["baseMVA"]
    nbus, ngen, nload, nline = length(nd["bus"]), length(nd["gen"]), length(nd["load"]), length(nd["branch"])

    bidx = CSV.read(joinpath(dirname(path), "bus_index.csv"), DataFrame)
    bus = DataFrame(bus_id = [nd["bus"][string(i)]["source_id"][2] for i = 1:nbus],
                    kv  = [Float64(nd["bus"][string(i)]["base_kv"]) for i = 1:nbus],
                    lat = [Float64(nd["bus"][string(i)]["lat"]) for i = 1:nbus],
                    lon = [Float64(nd["bus"][string(i)]["lon"]) for i = 1:nbus])
    @assert bus.bus_id == bidx.bus_id "bus order does not match bus_index.csv"
    bus.weather_zone = String.(bidx.weather_zone)
    bus.zone = [LOAD_ZONE[z] for z in bus.weather_zone]

    gen = DataFrame(bus  = [Int(nd["gen"][string(g)]["gen_bus"]) for g = 1:ngen],
                    pmax = [nd["gen"][string(g)]["pmax"] * base for g = 1:ngen],
                    type = [String(nd["gen"][string(g)]["type"]) for g = 1:ngen])
    # linear gencost (model 2): PowerModels stores the p^1 coefficient multiplied by baseMVA
    gen.cost = map(1:ngen) do g
        c = Float64.(nd["gen"][string(g)]["cost"])
        length(c) >= 2 ? c[end-1] / base : 0.0
    end
    gidx = CSV.read(joinpath(dirname(path), "gen_index.csv"), DataFrame)
    @assert gidx.bus_col == gen.bus "generator order does not match gen_index.csv"
    for col in (:eia_plant, :eia_gen, :prime_mover, :heat_rate_btu_kwh, :tamu_c1, :tamu_c2)
        gen[!, col] = gidx[!, col]
    end

    load = DataFrame(bus = [Int(nd["load"][string(d)]["load_bus"]) for d = 1:nload],
                     pd  = [nd["load"][string(d)]["pd"] * base for d = 1:nload])

    branch = DataFrame(fr_bus = [Int(nd["branch"][string(l)]["f_bus"]) for l = 1:nline],
                       to_bus = [Int(nd["branch"][string(l)]["t_bus"]) for l = 1:nline])
    r = [nd["branch"][string(l)]["br_r"] for l = 1:nline]
    x = [nd["branch"][string(l)]["br_x"] for l = 1:nline]
    branch.x = x
    branch.B = base .* x ./ (r .^ 2 .+ x .^ 2)                   # MW/rad, same as the course loader
    branch.s = [nd["branch"][string(l)]["rate_a"] * base for l = 1:nline]
    # voltage class = the higher end, so a generator step-up or 230/115 kV transformer is classed by
    # the system it connects to (as ERCOT's shadow price caps are), not by its low side
    branch.kv = max.(bus.kv[branch.fr_bus], bus.kv[branch.to_bus])
    # overhead line = not a transformer and both ends at the same voltage and at different places
    samekv = bus.kv[branch.fr_bus] .== bus.kv[branch.to_bus]
    istrafo = [Bool(nd["branch"][string(l)]["transformer"]) for l = 1:nline]
    moved = (bus.lat[branch.fr_bus] .!= bus.lat[branch.to_bus]) .| (bus.lon[branch.fr_bus] .!= bus.lon[branch.to_bus])
    branch.overhead = samekv .& .!istrafo .& moved
    branch.lat = (bus.lat[branch.fr_bus] .+ bus.lat[branch.to_bus]) ./ 2
    branch.lon = (bus.lon[branch.fr_bus] .+ bus.lon[branch.to_bus]) ./ 2
    branch.bearing = bearing.(bus.lat[branch.fr_bus], bus.lon[branch.fr_bus], bus.lat[branch.to_bus], bus.lon[branch.to_bus])
    branch.name = ["$(bus.bus_id[branch.fr_bus[l]])-$(bus.bus_id[branch.to_bus[l]])" for l = 1:nline]

    return bus, gen, load, branch
end

# MERRA-2 grid used by NASA POWER: 0.5 deg latitude x 0.625 deg longitude
merra_lat(lat) = round(lat / 0.5) * 0.5
merra_lon(lon) = round((lon + 180) / 0.625) * 0.625 - 180
cell_key(lat, lon) = (merra_lat(lat), merra_lon(lon))
cell_file(dir, key) = joinpath(dir, "power_$(key[1])_$(key[2]).csv")
