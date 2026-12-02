# Check of the full-study model code on the proposal's 3-bus, 4-period toy example.
# The numbers printed here should match Table 1 of the proposal (which came from the B-theta
# form in Project.ipynb): production cost 78.6 / 68.4 / 60.9 k$, total load payment
# 121.6 / 116.9 / 125.5 k$, curtailment 502 / 222 / 10 MWh.
#
#   julia --project=. scripts/00_toy_check.jl

include(joinpath(@__DIR__, "..", "src", "ratings.jl"))
include(joinpath(@__DIR__, "..", "src", "lodf.jl"))
include(joinpath(@__DIR__, "..", "src", "model.jl"))
using Gurobi, HiGHS, Printf

T = 4
bus = DataFrame(name = ["West", "North", "Houston"], zone = ["LZ_WEST", "LZ_NORTH", "LZ_HOUSTON"])
branch = DataFrame(name = ["West-North", "West-Houston", "North-Houston"], fr_bus = [1, 1, 2], to_bus = [2, 3, 3],
                   x = [0.10, 0.10, 0.10], s = [200.0, 250.0, 300.0])
branch.B = 100.0 ./ branch.x
gas_price = 3.00
gen = DataFrame(name = ["North CCGT", "Houston CT", "Houston peaker", "West wind", "West solar"],
                bus = [2, 3, 3, 1, 1],
                cost = [7.0 * gas_price + 3.0, 10.5 * gas_price + 5.0, 13.0 * gas_price + 6.0, 0.0, 0.0],
                type = ["thermal", "thermal", "thermal", "renewable", "renewable"])
avail = [500.0 500.0 500.0 500.0;
         500.0 500.0 500.0 500.0;
         300.0 300.0 300.0 300.0;
         520.0 300.0  60.0 450.0;
           0.0 120.0 200.0   0.0]
ramp = [300.0, 500.0, 300.0, Inf, Inf]
p0 = [250.0, 200.0, 0.0, 0.0, 0.0]
load = DataFrame(bus = [1, 2, 3])
pd = [ 60.0  70.0  80.0  70.0;
      250.0 320.0 420.0 360.0;
      380.0 520.0 720.0 600.0]
Ta  = [18.0 25.0 38.0 27.0; 20.0 27.0 39.0 28.0; 22.0 29.0 38.0 29.0]
v   = [ 4.0  2.5  0.4  3.5;  4.5  2.5  0.3  4.0;  2.0  1.5  0.5  1.5]
phi = [70.0 60.0 30.0 80.0; 60.0 50.0 20.0 70.0; 45.0 45.0 30.0 45.0]
S   = [ 0.0 600.0 950.0 0.0; 0.0 600.0 950.0 0.0; 0.0 550.0 900.0 0.0]
is_day = [false, true, true, false]

w0 = SLR_WEATHER
I_slr = ampacity(DRAKE, 75.0, w0.Ta, w0.v, w0.phi, w0.S)
ratings = Dict(:SLR => repeat(branch.s, 1, T), :AAR => zeros(3, T), :DLR => zeros(3, T))
for l = 1:3, t = 1:T
    ratings[:AAR][l, t] = branch.s[l] * ampacity(DRAKE, 75.0, Ta[l, t], w0.v, w0.phi, is_day[t] ? w0.S : 0.0) / I_slr
    ratings[:DLR][l, t] = branch.s[l] * ampacity(DRAKE, 75.0, Ta[l, t], v[l, t], phi[l, t], S[l, t]) / I_slr
end

net = Net(bus, gen, load, branch)
gtc = [("West export", [1.0, 1.0, 0.0], fill(450.0, T))]
zones = bus.zone

for (sname, opt) in (("Gurobi", Gurobi.Optimizer), ("HiGHS", HiGHS.Optimizer))
    println("\n", sname)
    for r in (:SLR, :AAR, :DLR)
        sol = solve_day(net, gen.cost, avail, pd, ratings[r], opt; p0 = p0, ramp_up = ramp, ramp_dw = ramp, gtc = gtc)
        s = settle(sol, zones, zones, net, pd, avail, gen.type)
        @printf("%s: cost %.1f | load pay W %.1f N %.1f H %.1f total %.1f | rev thermal %.1f ren %.1f | cong %.1f (duals %.1f) | curtail %.0f MWh | shed %.1f | %d solves\n",
                r, sol.prod_cost / 1e3, s.loadpay["LZ_WEST"] / 1e3, s.loadpay["LZ_NORTH"] / 1e3, s.loadpay["LZ_HOUSTON"] / 1e3,
                s.total_loadpay / 1e3, s.genrev["thermal"] / 1e3, s.genrev["renewable"] / 1e3, s.congestion / 1e3,
                sol.rent_from_duals / 1e3, s.unused["renewable"], s.load_shed, sol.iterations)
    end
end
