# IEEE 738 steady-state line ratings (SI units) and the hourly SLR / AAR / DLR rating matrices.
# The heat-balance functions are the ones from the proposal's toy example.

using Dates, Serialization

Base.@kwdef struct Conductor
    name::String
    D::Float64            # diameter [m]
    R25::Float64          # AC resistance at 25 C [ohm/m]
    R75::Float64          # AC resistance at 75 C [ohm/m]
    emis::Float64 = 0.8
    absorb::Float64 = 0.8
end

# The synthetic grid has no conductor data, so we assume one ACSR conductor per voltage class.
# Ratings enter the model only as the ratio I_r / I_SLR. Both currents are evaluated at the same
# conductor temperature Tmax, so the resistance R(Tmax) cancels and the ratio depends on the
# conductor only through its diameter (and emissivity / absorptivity); bundling does not change it.
# Drake values are the IEEE 738 example; Cardinal and Bluebird are from manufacturer ACSR tables.
const DRAKE    = Conductor(name = "795 kcmil Drake",     D = 0.02814, R25 = 7.283e-5, R75 = 8.688e-5)
const CARDINAL = Conductor(name = "954 kcmil Cardinal",  D = 0.03038, R25 = 6.20e-5,  R75 = 7.40e-5)
const BLUEBIRD = Conductor(name = "2156 kcmil Bluebird", D = 0.04475, R25 = 2.88e-5,  R75 = 3.38e-5)
conductor_for(kv) = kv >= 345 ? BLUEBIRD : kv >= 200 ? CARDINAL : DRAKE

# linear in temperature through the 25 and 75 C values
cond_resistance(c::Conductor, Tc) = c.R25 + (c.R75 - c.R25) / 50 * (Tc - 25)

# convective cooling [W/m]: the larger of the two forced-convection formulas and natural convection
# phi = angle between wind and line [deg], He = elevation [m]
function q_convective(c::Conductor, Tc, Ta, v, phi; He = 0.0)
    Tc <= Ta && return 0.0
    Tfilm = (Tc + Ta) / 2
    mu_f  = 1.458e-6 * (Tfilm + 273)^1.5 / (Tfilm + 383.4)                    # viscosity of air
    rho_f = (1.293 - 1.525e-4 * He + 6.379e-9 * He^2) / (1 + 0.00367 * Tfilm)   # air density
    k_f   = 2.424e-2 + 7.477e-5 * Tfilm - 4.407e-9 * Tfilm^2                    # conductivity of air
    p = deg2rad(phi)
    K_angle = 1.194 - cos(p) + 0.194 * cos(2p) + 0.368 * sin(2p)
    N_Re = c.D * rho_f * v / mu_f
    qc1 = K_angle * (1.01 + 1.35 * N_Re^0.52) * k_f * (Tc - Ta)
    qc2 = K_angle * 0.754 * N_Re^0.6 * k_f * (Tc - Ta)
    qcn = 3.645 * sqrt(rho_f) * c.D^0.75 * (Tc - Ta)^1.25
    return max(qc1, qc2, qcn)
end

# radiative cooling [W/m]
q_radiative(c::Conductor, Tc, Ta) = 17.8 * c.D * c.emis * (((Tc + 273) / 100)^4 - ((Ta + 273) / 100)^4)

# solar heating [W/m], S = solar flux on the conductor [W/m^2]
q_solar(c::Conductor, S) = c.absorb * S * c.D

# ampacity [A] at conductor temperature Tmax
function ampacity(c::Conductor, Tmax, Ta, v, phi, S; He = 0.0)
    net = q_convective(c, Tmax, Ta, v, phi; He = He) + q_radiative(c, Tmax, Ta) - q_solar(c, S)
    return sqrt(max(net, 0.0) / cond_resistance(c, Tmax))
end

# SLR assumptions: 40 C, 0.61 m/s perpendicular wind, full sun, sea level
const SLR_WEATHER = (Ta = 40.0, v = 0.61, phi = 90.0, S = 1000.0)

# angle [0, 90 deg] between the wind and the line; wind direction and line bearing are compass degrees
function wind_angle(wind_dir, line_bearing)
    a = mod(wind_dir - line_bearing, 180.0)
    return a > 90 ? 180 - a : a
end

# ---------------------------------------------------------------------------------------------
# Weather: one year of hourly data per grid cell, in the model's clock (CST = UTC-6, like the
# course data files), built from the NASA POWER files by scripts/02_build_weather.jl.
# ---------------------------------------------------------------------------------------------
struct Weather
    cells::Vector{Tuple{Float64,Float64}}          # (lat, lon) of each cell centre
    index::Dict{Tuple{Float64,Float64},Int}
    elev::Vector{Float32}                          # m
    Ta::Matrix{Float32}                            # hours x cells, C
    v10::Matrix{Float32}                           # m/s at 10 m
    wdir::Matrix{Float32}                          # deg
    v50::Matrix{Float32}                           # m/s at 50 m
    S::Matrix{Float32}                             # W/m^2 global horizontal
end
weather_file(year) = joinpath(@__DIR__, "..", "data", "processed", "weather_$(year).bin")
load_weather(year) = deserialize(weather_file(year))::Weather

"""
    line_ratings(branch, wx, hours; Tmax, dlr_lines, dlr_cap, wind_derate, temp_adder)

Ratings [MW] as (nline x length(hours)) matrices for SLR, AAR and DLR.
`hours` are rows of the year's weather (hour 1 = 1 Jan 00:00 CST).

* SLR: the case's static rating.
* AAR: actual air temperature, full sun by day and none at night, SLR wind.
* DLR: actual air temperature, wind speed and direction (10 m), and sun. It may fall below AAR.
* Branches that are not overhead lines keep their static rating in every case.

Options: `dlr_lines` gives DLR to only those lines (the others get AAR); `dlr_cap` caps DLR at a
multiple of the static rating (limits of terminal equipment); `wind_derate` multiplies the wind
speed and `temp_adder` is added to the air temperature in the DLR case (conservative-forecast
sensitivity).
"""
function line_ratings(branch, wx::Weather, hours; Tmax = 75.0, dlr_lines = nothing, dlr_cap = Inf,
                      wind_derate = 1.0, temp_adder = 0.0)
    nline, T = size(branch, 1), length(hours)
    w0 = SLR_WEATHER
    slr = repeat(Float64.(branch.s), 1, T)
    aar, dlr = copy(slr), copy(slr)
    for l = 1:nline
        branch.overhead[l] || continue
        c = conductor_for(branch.kv[l])
        k = wx.index[cell_key(branch.lat[l], branch.lon[l])]
        # The line's elevation enters all three cases alike, so the ratios below move with the
        # weather only. (Thinner air at altitude cools less; West Texas lines sit near 900 m.)
        He = Float64(wx.elev[k])
        I_slr = ampacity(c, Tmax, w0.Ta, w0.v, w0.phi, w0.S; He = He)
        s = branch.s[l]
        usedlr = isnothing(dlr_lines) || l in dlr_lines
        for (j, h) in enumerate(hours)
            Ta, S = Float64(wx.Ta[h, k]), Float64(wx.S[h, k])
            S_aar = S > 5.0 ? w0.S : 0.0
            aar[l, j] = s * ampacity(c, Tmax, Ta, w0.v, w0.phi, S_aar; He = He) / I_slr
            if usedlr
                phi = wind_angle(Float64(wx.wdir[h, k]), branch.bearing[l])
                I = ampacity(c, Tmax, Ta + temp_adder, wind_derate * Float64(wx.v10[h, k]), phi, S; He = He)
                dlr[l, j] = min(s * I / I_slr, dlr_cap * s)
            else
                dlr[l, j] = aar[l, j]
            end
        end
    end
    return Dict(:SLR => slr, :AAR => aar, :DLR => dlr)
end
