# Multi-period N-1 secure DC OPF for one day and one rating case.
#
# This is the model of Section 3, solved in its equivalent PTDF form: the angles and flows are
# eliminated (f = PTDF * net injection), so the LP only has generation and load-shed variables,
# one balance row per hour, ramp rows, and the network rows (3)-(5). Base-case limits (3) and
# post-contingency limits (4) are added only when violated and the LP is re-solved until none
# are. The solution, LMPs and congestion rents are the same as in the B-theta form; this form is
# what makes several years of daily 2,751-bus problems solvable.

using JuMP, DataFrames, LinearAlgebra
const MOI = JuMP.MOI

struct Net
    nbus::Int
    nline::Int
    ptdf::Matrix{Float64}
    lodf::Matrix{Float64}
    cont::Vector{Int}            # screened contingencies E^C (outages that island nothing)
    gen_bus::Vector{Int}
    load_bus::Vector{Int}
    line_name::Vector{String}
end

function Net(bus, gen, load, branch; ref = size(bus, 1), use_n1 = true)
    ptdf = get_ptdf(branch, size(bus, 1); ref = ref)
    lodf, cont = use_n1 ? get_lodf(branch, ptdf) : (zeros(0, 0), Int[])
    return Net(size(bus, 1), size(branch, 1), ptdf, lodf, cont, gen.bus, load.bus, String.(branch.name))
end

# net injection at each bus [nbus x T]
function injections(net::Net, PG, LS, pd)
    inj = zeros(net.nbus, size(pd, 2))
    for g in eachindex(net.gen_bus)
        @views inj[net.gen_bus[g], :] .+= PG[g, :]
    end
    for d in eachindex(net.load_bus)
        @views inj[net.load_bus[d], :] .-= pd[d, :] .- LS[d, :]
    end
    return inj
end

# Violated limits at the current flows. Returns (l, c, t, MW over the limit); c = 0 is the base case.
# N-1 limits are checked for every screened outage c in E^C and every monitored line l in E \ {c}.
# For N-1, only the worst contingency of each (line, hour) is returned.
function screen(net::Net, f, Fmax, eta_E, have; tol = 1e-3, skip = Set{Tuple{Int,Int}}())
    nline, T = size(f)
    out = Tuple{Int,Int,Int,Float64}[]
    for t = 1:T, l = 1:nline
        v = abs(f[l, t]) - Fmax[l, t]
        v > tol && !((l, 0, t) in have) && push!(out, (l, 0, t, v))
    end
    isempty(net.cont) && return out
    lim = eta_E .* Fmax
    worst_v = fill(tol, nline, T); worst_c = zeros(Int, nline, T)
    L = net.lodf
    @inbounds for c in net.cont
        for t = 1:T
            fc = f[c, t]
            abs(fc) < 1e-3 && continue
            # Fast vectorized pass: largest overload in this contingency and hour. Most (c, t) pairs
            # have none, and then the detailed loop is skipped. (L[c, c] = 0, so the outaged line itself
            # only shows up here if its base-case flow is already over the emergency rating.)
            m = -Inf
            @fastmath @simd for l = 1:nline
                m = max(m, abs(f[l, t] + L[l, c] * fc) - lim[l, t])
            end
            m > tol || continue
            for l = 1:nline
                l == c && continue      # the outaged line is not monitored in its own contingency
                v = abs(f[l, t] + L[l, c] * fc) - lim[l, t]
                # rows already in the model are skipped (they can only be over the limit if they are soft)
                if v > worst_v[l, t] && !((l, c, t) in have) && !((l, c) in skip)
                    worst_v[l, t] = v; worst_c[l, t] = c
                end
            end
        end
    end
    for t = 1:T, l = 1:nline
        worst_c[l, t] > 0 && push!(out, (l, worst_c[l, t], t, worst_v[l, t]))
    end
    return out
end

"""
    solve_day(net, cost, avail, pd, Fmax, optimizer; kwargs...)

* `cost[g]`  [\$/MWh] energy cost of each generator (0 for wind and solar)
* `avail[g,t]` [MW] available capacity (Pmax for thermal units, weather-limited for wind/solar)
* `pd[d,t]` [MW] demand
* `Fmax[l,t]` [MW] line ratings of the rating case
* `p0[g]` output in the last hour of the previous day (`nothing` on the first day)
* `ramp_up[g]`, `ramp_dw[g]` [MW/h], `Inf` for units that can cross their range within an hour
* `gtc`: vector of (name, weights::Vector over lines, limit::Vector over hours)
* `penalty(kind, l, c)`: price per MW at which a network row may be violated (`Inf` = hard limit).
  This mirrors ERCOT's shadow price caps: a limit that no dispatch can meet is violated at the
  cap instead of shedding load at VOLL.
* `skip`: N-1 pairs (l, c) that are not enforced
* `carry`: (l, c) pairs to include from the start in every hour (the pairs that were binding the
  day before); this only saves iterations, it does not change the solution
"""
function solve_day(net::Net, cost, avail, pd, Fmax, optimizer;
                   p0 = nothing, ramp_up = fill(Inf, length(cost)), ramp_dw = fill(Inf, length(cost)),
                   gtc = [], eta_E = 1.146, voll = 5000.0, carry = Tuple{Int,Int}[],
                   penalty = (kind, l, c) -> Inf, skip = Set{Tuple{Int,Int}}(), max_new = 400, max_iter = 60, tol = 1e-3, attrs = Dict{String,Any}())
    tstart = time()
    ngen, T = size(avail)
    nload = size(pd, 1)
    gb, lb = net.gen_bus, net.load_bus

    m = Model(optimizer)
    set_silent(m)
    set_string_names_on_creation(m, false)
    for (k, v) in attrs
        set_optimizer_attribute(m, k, v)
    end

    # (6) capacity / available wind and solar / load shed <= load, as variable bounds
    @variable(m, 0 <= PG[g = 1:ngen, t = 1:T] <= avail[g, t])
    @variable(m, 0 <= LS[d = 1:nload, t = 1:T] <= pd[d, t])

    # (1) summed over buses: system balance. Its dual is the energy component of the LMPs.
    @constraint(m, bal[t = 1:T], sum(PG[g, t] for g = 1:ngen) + sum(LS[d, t] for d = 1:nload) == sum(pd[d, t] for d = 1:nload))

    # (7) ramp limits; hour 1 uses the last hour of the previous day
    for g = 1:ngen
        (isfinite(ramp_up[g]) || isfinite(ramp_dw[g])) || continue
        for t = 1:T
            if t == 1
                isnothing(p0) && continue
                isfinite(ramp_up[g]) && @constraint(m, PG[g, 1] <= p0[g] + ramp_up[g])
                isfinite(ramp_dw[g]) && @constraint(m, PG[g, 1] >= p0[g] - ramp_dw[g])
            else
                isfinite(ramp_up[g]) && @constraint(m, PG[g, t] - PG[g, t-1] <= ramp_up[g])
                isfinite(ramp_dw[g]) && @constraint(m, PG[g, t-1] - PG[g, t] <= ramp_dw[g])
            end
        end
    end

    @objective(m, Min, sum(cost[g] * PG[g, t] for g = 1:ngen, t = 1:T) + voll * sum(LS))

    # network rows: lo <= a' * injection <= hi, written in the generation and load-shed variables
    rows = NamedTuple[]          # (kind, l, c, t, a, F, con)
    function add_row!(kind, l, c, t, a, lo, hi)
        const_term = sum(a[lb[d]] * pd[d, t] for d = 1:nload)
        ex = AffExpr(0.0)
        for g = 1:ngen
            avail[g, t] > 0 && a[gb[g]] != 0 && add_to_expression!(ex, a[gb[g]], PG[g, t])
        end
        for d = 1:nload
            pd[d, t] > 0 && a[lb[d]] != 0 && add_to_expression!(ex, a[lb[d]], LS[d, t])
        end
        pen = penalty(kind, l, c)
        slack = nothing
        if isfinite(pen)                 # ex - over + under stays within the limit; over and under cost `pen`
            slack = @variable(m, [1:2], lower_bound = 0.0)
            add_to_expression!(ex, -1.0, slack[1]); add_to_expression!(ex, 1.0, slack[2])
            set_objective_coefficient(m, slack[1], pen); set_objective_coefficient(m, slack[2], pen)
        end
        con = isfinite(lo) ? @constraint(m, lo + const_term <= ex <= hi + const_term) :
                             @constraint(m, ex <= hi + const_term)
        push!(rows, (kind = kind, l = l, c = c, t = t, a = a, F = hi, con = con, slack = slack))
    end
    row_vec(l, c) = c == 0 ? net.ptdf[l, :] : net.ptdf[l, :] .+ net.lodf[l, c] .* net.ptdf[c, :]
    have = Set{Tuple{Int,Int,Int}}()
    function add_limit!(l, c, t)
        (l, c, t) in have && return
        F = c == 0 ? Fmax[l, t] : eta_E * Fmax[l, t]
        add_row!(c == 0 ? :thermal : :n1, l, c, t, row_vec(l, c), -F, F)
        push!(have, (l, c, t))
    end

    # (5) GTCs: stability limits, the same in every rating case
    for (k, (name, w, limit)) in enumerate(gtc)
        a = net.ptdf' * w
        for t = 1:T
            add_row!(:gtc, k, 0, t, a, -Inf, limit[t])
        end
    end
    for (l, c) in carry, t = 1:T
        (l, c) in skip && continue
        add_limit!(l, c, t)
    end
    tbuild = time()

    # (3), (4): solve, add the violated limits, solve again
    iter = 0
    local PGv, LSv, f
    while true
        iter += 1
        optimize!(m)
        termination_status(m) == MOI.OPTIMAL || error("solve failed: $(termination_status(m))")
        PGv, LSv = value.(PG), value.(LS)
        f = net.ptdf * injections(net, PGv, LSv, pd)
        viol = screen(net, f, Fmax, eta_E, have; tol = tol, skip = skip)
        isempty(viol) && break
        iter >= max_iter && error("N-1 loop did not converge in $max_iter iterations ($(length(viol)) violations left)")
        sort!(viol, by = x -> -x[4])
        for (l, c, t, _) in viol[1:min(end, max_new)]
            add_limit!(l, c, t)
        end
    end
    tend = time()

    # LMPs: energy component + congestion component of every binding network row.
    # One more MW of load at bus i moves a row's left-hand side by -a[i], so LMP_i = lambda + sum_k dual_k * a_k[i].
    lambda = dual.(bal)
    LMP = repeat(lambda', net.nbus, 1)
    binding = DataFrame(kind = Symbol[], t = Int[], l = Int[], c = Int[], mu = Float64[], limit = Float64[], viol = Float64[])
    rent = 0.0
    for r in rows
        d = dual(r.con)
        abs(d) > 1e-7 || continue
        @views LMP[:, r.t] .+= d .* r.a
        viol = isnothing(r.slack) ? 0.0 : sum(value.(r.slack))
        rent += abs(d) * (r.F + viol)                # mu * flow on the constraint
        push!(binding, (r.kind, r.t, r.l, r.c, abs(d), r.F, viol))
    end
    carry_next = unique([(r.l, r.c) for r in eachrow(binding) if r.kind != :gtc])

    return (obj = objective_value(m), prod_cost = sum(cost[g] * PGv[g, t] for g = 1:ngen, t = 1:T),
            PG = PGv, LS = LSv, f = f, lambda = lambda, LMP = LMP, binding = binding,
            rent_from_duals = rent, violation = sum(binding.viol), carry = carry_next, n_rows = length(rows), iterations = iter,
            build_time = tbuild - tstart, solve_time = tend - tbuild)
end

"""
    settle(sol, zone_of_bus, zones, net, pd, avail, groups)

Settlement of one day at the LMPs (financial balance from class):
LoadPay_z = sum of LMP x served load over the zone's buses; GenRev = sum of LMP x output;
congestion revenue = LoadPay - GenRev. `groups[g]` labels each generator (e.g. its fuel type);
revenue, cost-free energy and curtailment are reported by group.
"""
function settle(sol, zone_of_bus, zones, net::Net, pd, avail, groups)
    T = size(pd, 2)
    served = pd .- sol.LS
    loadpay = Dict(z => 0.0 for z in zones); energy = Dict(z => 0.0 for z in zones)
    for d in eachindex(net.load_bus), t = 1:T
        b = net.load_bus[d]
        loadpay[zone_of_bus[b]] += sol.LMP[b, t] * served[d, t]
        energy[zone_of_bus[b]] += served[d, t]
    end
    labels = unique(groups)
    genrev = Dict(k => 0.0 for k in labels); genmwh = Dict(k => 0.0 for k in labels)
    unused = Dict(k => 0.0 for k in labels)
    for g in eachindex(net.gen_bus), t = 1:T
        genrev[groups[g]] += sol.LMP[net.gen_bus[g], t] * sol.PG[g, t]
        genmwh[groups[g]] += sol.PG[g, t]
        unused[groups[g]] += avail[g, t] - sol.PG[g, t]
    end
    total_loadpay, total_genrev = sum(values(loadpay)), sum(values(genrev))
    return (loadpay = loadpay, energy = energy, total_loadpay = total_loadpay,
            genrev = genrev, genmwh = genmwh, unused = unused, total_genrev = total_genrev,
            congestion = total_loadpay - total_genrev, load_shed = sum(sol.LS))
end
