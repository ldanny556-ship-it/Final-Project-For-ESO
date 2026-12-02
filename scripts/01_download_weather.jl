# Download hourly 2019-2025 weather from NASA POWER (MERRA-2 temperature and wind, CERES solar)
# for every MERRA-2 grid cell that contains a line midpoint or a wind/solar plant.
# One CSV per cell in data/raw/weather/. Cells already on disk are skipped, so it can be re-run.
#
#   julia --project=. scripts/01_download_weather.jl

include(joinpath(@__DIR__, "..", "src", "network.jl"))
using Downloads, Printf

const WEATHER_DIR = joinpath(@__DIR__, "..", "data", "raw", "weather")
const PARAMS = "T2M,WS10M,WD10M,WS50M,ALLSKY_SFC_SW_DWN"
const START, STOP = "20190101", "20251231"

bus, gen, load, branch = load_network()
cells = Set{Tuple{Float64,Float64}}()
for l = 1:size(branch, 1)
    branch.overhead[l] && push!(cells, cell_key(branch.lat[l], branch.lon[l]))
end
for g = 1:size(gen, 1)
    gen.type[g] in ("wd", "pv") && push!(cells, cell_key(bus.lat[gen.bus[g]], bus.lon[gen.bus[g]]))
end
cells = sort(collect(cells))
println(length(cells), " grid cells")

mkpath(WEATHER_DIR)
failed = 0
for (k, key) in enumerate(cells)
    file = cell_file(WEATHER_DIR, key)
    isfile(file) && filesize(file) > 1_000_000 && continue
    url = "https://power.larc.nasa.gov/api/temporal/hourly/point?parameters=$PARAMS&community=RE" *
          "&longitude=$(key[2])&latitude=$(key[1])&start=$START&end=$STOP&format=CSV&time-standard=UTC"
    ok = false
    for attempt = 1:4
        try
            Downloads.download(url, file; timeout = 300)
            ok = filesize(file) > 1_000_000
        catch err
            @printf("  cell %s attempt %d failed: %s\n", key, attempt, sprint(showerror, err)[1:min(end, 100)])
        end
        ok && break
        sleep(5 * attempt)
    end
    global failed += !ok
    k % 20 == 0 && println("  $k / $(length(cells))")
    sleep(0.5)   # stay well under the API's rate limit
end
println("done, ", failed, " cells failed")
