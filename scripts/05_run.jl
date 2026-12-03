# Run one year under one rating case: a 24-hour N-1 secure DC OPF for every day, chained through
# the ramp limits. Results are appended day by day to results/<tag>/<year>_<case>/, and a run that
# was interrupted continues from the last finished day.
#
#   julia --project=. scripts/05_run.jl <year> <SLR|AAR|DLR> [key=value ...]
#
# Options (defaults in brackets)
#   tag=main          name of the experiment (results folder)
#   days=1:365        days of the year to run
#   tmax=75           maximum conductor temperature [C]
#   dlr_cap=Inf       cap on DLR as a multiple of the static rating
#   wind_derate=1     multiplier on wind speed in the DLR case (conservative forecast)
#   temp_adder=0      added to air temperature in the DLR case [C]
#   dlr_lines=        CSV file with a column `l` of the lines that get DLR (others get AAR)
#   rating_scale=1    multiplier on every branch's static rating (how tight the synthetic network is;
#                     the sensitivity on the weakest assumption)
#   n1=true           enforce N-1 limits (4)
#   soft=true         N-1 limits can be violated at ERCOT's shadow price caps (false: hard limits)
#   skip=             CSV file with columns `l`, `c` of N-1 pairs that are not enforced
#   solver=gurobi     gurobi or highs

include(joinpath(@__DIR__, "..", "src", "network.jl"))
include(joinpath(@__DIR__, "..", "src", "ratings.jl"))
include(joinpath(@__DIR__, "..", "src", "lodf.jl"))
include(joinpath(@__DIR__, "..", "src", "model.jl"))
include(joinpath(@__DIR__, "..", "src", "inputs.jl"))
using Gurobi, HiGHS, Printf

year = parse(Int, ARGS[1])
rcase = Symbol(ARGS[2])
opt = Dict{String,String}(split(a, "=", limit = 2)[1] => split(a, "=", limit = 2)[2] for a in ARGS[3:end])
tag = get(opt, "tag", "main")
ndays = Dates.daysinyear(year)
days = haskey(opt, "days") ? (parse(Int, split(opt["days"], ":")[1]):parse(Int, split(opt["days"], ":")[2])) : (1:ndays)
tmax = parse(Float64, get(opt, "tmax", "75"))
dlr_cap = parse(Float64, get(opt, "dlr_cap", "Inf"))
wind_derate = parse(Float64, get(opt, "wind_derate", "1"))
temp_adder = parse(Float64, get(opt, "temp_adder", "0"))
use_n1 = parse(Bool, get(opt, "n1", "true"))
dlr_lines = haskey(opt, "dlr_lines") ? Set(CSV.read(opt["dlr_lines"], DataFrame).l) : nothing
eta_E, voll = 1.146, 5000.0
soft = parse(Bool, get(opt, "soft", "true"))

outdir = joinpath(@__DIR__, "..", "results", tag, "$(year)_$(rcase)")
mkpath(outdir)
f_daily, f_hourly, f_binding, f_state = (joinpath(outdir, n) for n in ("daily.csv", "hourly.csv", "binding.csv", "state.bin"))

bus, gen, load, branch = load_network()
rating_scale = parse(Float64, get(opt, "rating_scale", "1"))
branch.s .*= rating_scale          # PTDFs and LODFs do not depend on ratings
net = Net(bus, gen, load, branch; use_n1 = use_n1)
wx = load_weather(year)
inp = load_inputs(year)
hr = heat_rates(gen)
ramp = [haskey(RAMP_FRAC, gen.type[g]) ? RAMP_FRAC[gen.type[g]] * gen.pmax[g] : Inf for g = 1:size(gen, 1)]
types = unique(gen.type)
# Prices at which a network limit may be exceeded:
# * N-1 limits (4): ERCOT's generic shadow price caps for N-1 constraints in SCED: 4,500 $/MW above
#   200 kV, 3,500 $/MW for 100-200 kV, 2,800 $/MW below 100 kV (ERCOT Nodal Protocols Section 22,
#   Attachment P, Dec 5 2025, Sec. 3.5). soft=false: hard limits.
# * Base-case limits (3): VOLL (ERCOT's base-case cap is 5,251 $/MW). This changes nothing when the
#   limit can be met (load shed already costs VOLL); it only keeps a day feasible when it cannot, e.g.
#   when a unit with a ramp limit cannot back down fast enough behind a line whose rating falls. Such
#   MW are reported as violation.
n1_cap(kv) = kv > 200 ? 4500.0 : kv >= 100 ? 3500.0 : 2800.0
penalty(kind, l, c) = kind == :thermal ? voll :
                      (soft && kind == :n1) ? n1_cap(branch.kv[l]) : Inf
if haskey(opt, "skip")
    sk = CSV.read(opt["skip"], DataFrame)
    skipset = Set(zip(sk.l, sk.c))
    println(length(skipset), " N-1 pairs not enforced")
else
    skipset = Set{Tuple{Int,Int}}()
end
if get(opt, "solver", "gurobi") == "gurobi"
    env = Gurobi.Env()
    optimizer = () -> Gurobi.Optimizer(env)
    attrs = Dict{String,Any}("Threads" => 1)   # threads did not speed up these small LPs; run more jobs instead
else
    optimizer = HiGHS.Optimizer
    attrs = Dict{String,Any}()
end

# Continue an interrupted run. A run stopped part-way through a day may have written some of that
# day's rows (or half a row), so every output keeps only the rows up to the last finished day.
function trim_after!(file, last_date)
    isfile(file) || return
    lines = readlines(file)
    isempty(lines) && return
    nf = count(==(','), lines[1])
    complete(l) = occursin(r"^\d{4}-\d{2}-\d{2},", l) && count(==(','), l) == nf   # a whole row, not a fragment
    keep = [lines[1]; [l for l in lines[2:end] if complete(l) && Date(first(l, 10)) <= last_date]]
    open(io -> foreach(l -> println(io, l), keep), file, "w")
end
p0, carry, done = nothing, Tuple{Int,Int}[], 0
if isfile(f_state) && isfile(f_daily)
    st = deserialize(f_state)
    p0, carry, done = st.p0, st.carry, st.day
    foreach(f -> trim_after!(f, Date(year, 1, 1) + Day(done - 1)), (f_daily, f_hourly, f_binding))
    println("continuing after day $done")
else
    foreach(f -> rm(f, force = true), (f_daily, f_hourly, f_binding))
end

@printf("%d %s (%s): %d buses, %d lines, %d contingencies\n", year, rcase, tag, net.nbus, net.nline, length(net.cont))
for d in days
    d <= done && continue
    date = Date(year, 1, 1) + Day(d - 1)
    hours, pd, avail = day_inputs(inp, gen, d)
    Fmax = line_ratings(branch, wx, hours; Tmax = tmax, dlr_lines = dlr_lines, dlr_cap = dlr_cap,
                        wind_derate = wind_derate, temp_adder = temp_adder)[rcase]
    cost = unit_costs(gen, hr, inp.gas_price[d])
    sol = solve_day(net, cost, avail, pd, Fmax, optimizer; p0 = p0, ramp_up = ramp, ramp_dw = ramp,
                    eta_E = eta_E, voll = voll, carry = carry, attrs = attrs, penalty = penalty, skip = skipset)
    s = settle(sol, bus.zone, ZONES, net, pd, avail, gen.type)

    daily = DataFrame(date = date, gas_price = inp.gas_price[d], prod_cost = sol.prod_cost,
                      total_loadpay = s.total_loadpay, total_genrev = s.total_genrev,
                      congestion = s.congestion, rent_from_duals = sol.rent_from_duals,
                      load_shed = s.load_shed, violation = sol.violation, curtail_wind = s.unused["wd"], curtail_solar = s.unused["pv"])
    for z in ZONES
        daily[!, "loadpay_$z"] = [s.loadpay[z]]; daily[!, "mwh_$z"] = [s.energy[z]]
    end
    for t in types
        daily[!, "genrev_$t"] = [s.genrev[t]]; daily[!, "genmwh_$t"] = [s.genmwh[t]]
    end
    daily.n_thermal = [count(==(:thermal), sol.binding.kind)]
    daily.n_n1 = [count(==(:n1), sol.binding.kind)]
    daily.mean_rating_ratio = [sum(Fmax[branch.overhead, :]) / (24 * sum(branch.s[branch.overhead]))]
    daily.rows = [sol.n_rows]; daily.solves = [sol.iterations]
    daily.seconds = [round(sol.build_time + sol.solve_time, digits = 1)]
    CSV.write(f_daily, daily; append = isfile(f_daily))

    served = pd .- sol.LS
    hourly = DataFrame(date = date, hour = 0:23, lambda = sol.lambda)
    for z in ZONES
        idx = findall(b -> bus.zone[b] == z, load.bus)
        hourly[!, "price_$z"] = [sum(sol.LMP[load.bus[i], t] * served[i, t] for i in idx) / max(sum(served[idx, t]), 1e-9) for t = 1:24]
    end
    hourly.load = vec(sum(pd, dims = 1)); hourly.shed = vec(sum(sol.LS, dims = 1))
    for (t, n) in (("wd", "wind"), ("pv", "solar"))
        idx = gen.type .== t
        hourly[!, "$(n)_avail"] = vec(sum(avail[idx, :], dims = 1)); hourly[!, "$(n)_used"] = vec(sum(sol.PG[idx, :], dims = 1))
    end
    hourly.lmp_min = vec(minimum(sol.LMP, dims = 1)); hourly.lmp_max = vec(maximum(sol.LMP, dims = 1))
    CSV.write(f_hourly, hourly; append = isfile(f_hourly))

    b = sol.binding
    binding = DataFrame(date = fill(date, size(b, 1)), hour = b.t .- 1, kind = String.(b.kind), l = b.l,
                        line = [k == :gtc ? "" : net.line_name[l] for (k, l) in zip(b.kind, b.l)],
                        c = b.c, outage = [c == 0 ? "" : net.line_name[c] for c in b.c],
                        kv = [k == :gtc ? 0.0 : branch.kv[l] for (k, l) in zip(b.kind, b.l)],
                        overhead = [k != :gtc && branch.overhead[l] for (k, l) in zip(b.kind, b.l)],
                        mu = b.mu, limit = b.limit, viol = b.viol, static = [k == :gtc ? 0.0 : branch.s[l] for (k, l) in zip(b.kind, b.l)])
    CSV.write(f_binding, binding; append = isfile(f_binding))

    global p0, carry = sol.PG[:, end], sol.carry
    serialize(f_state, (p0 = p0, carry = carry, day = d))
    @printf("%s  cost %6.2f M  loadpay %6.2f M  cong %5.2f M  curt %6.0f MWh  shed %5.0f  binding %d+%d  rows %d  solves %d  %.1f s\n",
            date, sol.prod_cost / 1e6, s.total_loadpay / 1e6, s.congestion / 1e6, s.unused["wd"] + s.unused["pv"], s.load_shed,
            daily.n_thermal[1], daily.n_n1[1], sol.n_rows, sol.iterations, sol.build_time + sol.solve_time)
    flush(stdout)
end
