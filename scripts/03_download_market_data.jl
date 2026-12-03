# Download the ERCOT, EIA and gas-price files used to build the 2019-2025 inputs into data/raw/.
#
#   julia --project=. scripts/03_download_market_data.jl
#
# Sources
#   ERCOT Hourly Load Data Archives (native load by weather zone): https://www.ercot.com/gridinfo/load/load_hist
#   ERCOT Fuel Mix Report (15-minute generation by fuel):          https://www.ercot.com/gridinfo/generation
#   EIA-860M, December 2025 (generator inventory, online dates):   https://www.eia.gov/electricity/data/eia860m/
#   Henry Hub daily spot price (EIA series, via FRED DHHNGSP):     https://fred.stlouisfed.org/series/DHHNGSP
#   ERCOT Historical RTM Load Zone and Hub Prices (validation):    https://www.ercot.com/mp/data-products/data-product-details?id=NP6-785-ER

using Downloads

const RAW = joinpath(@__DIR__, "..", "data", "raw")
const HEADERS = ["User-Agent" => "Mozilla/5.0"]
mkpath(joinpath(RAW, "ercot")); mkpath(joinpath(RAW, "eia"))

function fetch(url, file)
    if isfile(file) && filesize(file) > 10_000
        println("have  ", basename(file)); return
    end
    Downloads.download(url, file; headers = HEADERS, timeout = 600)
    println("saved ", basename(file), "  (", round(filesize(file) / 1e6, digits = 1), " MB)")
end

# Windows 10+ ships a tar.exe that reads zip files; unzip elsewhere
const WINTAR = joinpath(get(ENV, "SystemRoot", "C:\\Windows"), "System32", "tar.exe")
unzip(zipfile, dir) = run(Sys.iswindows() ? `$WINTAR -xf $zipfile -C $dir` : `unzip -o -q $zipfile -d $dir`)

native_load = Dict(2019 => "2020/01/09", 2020 => "2021/01/12", 2021 => "2021/11/12", 2022 => "2022/02/08",
                   2023 => "2023/02/09", 2024 => "2024/02/06", 2025 => "2025/02/11")
for (y, d) in sort(collect(native_load))
    z = joinpath(RAW, "ercot", "Native_Load_$y.zip")
    fetch("https://www.ercot.com/files/docs/$d/Native_Load_$y.zip", z)
    isfile(joinpath(RAW, "ercot", "Native_Load_$y.xlsx")) || unzip(z, joinpath(RAW, "ercot"))
end

z = joinpath(RAW, "ercot", "FuelMixReport_PreviousYears.zip")
fetch("https://www.ercot.com/files/docs/2021/03/10/FuelMixReport_PreviousYears.zip", z)
isfile(joinpath(RAW, "ercot", "IntGenbyFuel2024.xlsx")) || unzip(z, joinpath(RAW, "ercot"))
fetch("https://www.ercot.com/files/docs/2025/02/07/IntGenbyFuel2025.xlsx", joinpath(RAW, "ercot", "IntGenbyFuel2025.xlsx"))

fetch("https://www.eia.gov/electricity/data/eia860m/archive/xls/december_generator2025.xlsx",
      joinpath(RAW, "eia", "december_generator2025.xlsx"))

# ERCOT Historical RTM Load Zone and Hub Prices (NP6-785-ER), used only to validate the AAR case.
# The document list gives one zip per year.
doclist = String(take!(Downloads.download("https://www.ercot.com/misapp/servlets/IceDocListJsonWS?reportTypeId=13061",
                                          IOBuffer(); headers = HEADERS)))
for m in eachmatch(r"\"FriendlyName\":\"RTMLZHBSPP_(\d{4})\"[^}]*?\"DocID\":\"(\d+)\"", doclist)
    y = parse(Int, m.captures[1])
    2019 <= y <= 2025 || continue
    any(f -> occursin("RTMLZHBSPP_$y", f) && endswith(f, ".xlsx"), readdir(joinpath(RAW, "ercot"))) && continue
    local zf = joinpath(RAW, "ercot", "RTMLZHBSPP_$y.zip")
    fetch("https://www.ercot.com/misdownload/servlets/mirDownload?doclookupId=$(m.captures[2])", zf)
    unzip(zf, joinpath(RAW, "ercot"))
end

hh = joinpath(RAW, "eia", "henry_hub_daily.csv")
isfile(hh) || Downloads.download("https://fred.stlouisfed.org/graph/fredgraph.csv?id=DHHNGSP&cosd=2018-12-25&coed=2025-12-31", hh)
println("done")
