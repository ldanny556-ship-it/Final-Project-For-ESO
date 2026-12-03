# Turn the NASA POWER cell files (UTC) into one weather file per year in the model's clock
# (CST = UTC-6, hour 1 = 1 Jan 00:00 CST), data/processed/weather_YYYY.bin.
#
#   julia --project=. scripts/02_build_weather.jl

include(joinpath(@__DIR__, "..", "src", "network.jl"))
include(joinpath(@__DIR__, "..", "src", "ratings.jl"))

const WEATHER_DIR = joinpath(@__DIR__, "..", "data", "raw", "weather")
const YEARS = 2019:2025

# read one cell file: returns elevation and a (nhours x 5) matrix [T2M WS10M WD10M WS50M SOLAR], UTC,
# starting 2019-01-01 00:00 UTC
function read_cell(file)
    lines = readlines(file)
    iend = findfirst(startswith("-END HEADER-"), lines)
    ielev = findfirst(l -> occursin("Elevation", l), lines)
    elev = parse(Float64, match(r"=\s*(-?[\d\.]+)\s*meters", lines[ielev]).captures[1])
    @assert startswith(lines[iend+1], "YEAR,MO,DY,HR,T2M,WS10M,WD10M,WS50M,ALLSKY_SFC_SW_DWN")
    n = length(lines) - iend - 1
    X = Matrix{Float32}(undef, n, 5)
    for i = 1:n
        p = split(lines[iend+1+i], ',')
        for j = 1:5
            X[i, j] = parse(Float32, p[4+j])
        end
    end
    # missing values (-999): use the same hour of the previous day, else zero
    nmiss = count(X .< -900)
    for j = 1:5, i = 1:n
        if X[i, j] < -900
            X[i, j] = i > 24 ? X[i-24, j] : 0f0
        end
    end
    return elev, X, nmiss
end

files = filter(f -> startswith(f, "power_") && endswith(f, ".csv"), readdir(WEATHER_DIR))
cells = Tuple{Float64,Float64}[]
elevs = Float32[]
data = Matrix{Float32}[]
total_missing = 0
for f in files
    p = split(replace(f, "power_" => "", ".csv" => ""), '_')
    elev, X, nmiss = read_cell(joinpath(WEATHER_DIR, f))
    push!(cells, (parse(Float64, p[1]), parse(Float64, p[2])))
    push!(elevs, elev); push!(data, X)
    global total_missing += nmiss
end
nutc = size(data[1], 1)
@assert all(size(X, 1) == nutc for X in data)
println(length(cells), " cells, ", nutc, " UTC hours, ", total_missing, " missing values filled")

t0 = DateTime(2019, 1, 1)
index = Dict(c => k for (k, c) in enumerate(cells))
mkpath(dirname(weather_file(2019)))
for y in YEARS
    nh = Dates.daysinyear(y) * 24
    first_utc = Dates.value(Hour(DateTime(y, 1, 1, 6) - t0)) + 1        # 00:00 CST = 06:00 UTC
    want = first_utc:first_utc+nh-1
    rows = clamp.(want, 1, nutc)          # the data end at 2025-12-31 23:00 UTC: the last 6 h of 2025 (CST)
    col(j) = hcat([X[rows, j] for X in data]...)
    S = col(5)
    S[want .> nutc, :] .= 0f0             # ... repeat the final hour's weather, but are after sunset: no sun
    wx = Weather(cells, index, elevs, col(1), col(2), col(3), col(4), S)
    serialize(weather_file(y), wx)
    println(y, ": ", nh, " hours, mean T ", round(sum(wx.Ta) / length(wx.Ta), digits = 1),
            " C, mean 10 m wind ", round(sum(wx.v10) / length(wx.v10), digits = 2), " m/s")
end
