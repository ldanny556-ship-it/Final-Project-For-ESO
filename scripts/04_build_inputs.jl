# Build the hourly model inputs of each study year, data/processed/inputs_YYYY.bin.
# Needs scripts 01-03 to have run.
#
#   julia --project=. scripts/04_build_inputs.jl [years...]

include(joinpath(@__DIR__, "..", "src", "network.jl"))
include(joinpath(@__DIR__, "..", "src", "ratings.jl"))
include(joinpath(@__DIR__, "..", "src", "inputs.jl"))

years = isempty(ARGS) ? collect(2019:2025) : parse.(Int, ARGS)
bus, gen, load, branch = load_network()
for y in years
    inp = build_inputs(y, bus, gen, load, load_weather(y))
    serialize(inputs_file(y), inp)
end
