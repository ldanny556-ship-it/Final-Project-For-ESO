# PTDF and LODF matrices for the DC power flow.

using LinearAlgebra, SparseArrays

"""
    get_ptdf(branch, nbus; ref = nbus)

PTDF (nline x nbus): flow on each line per MW injected at bus i and withdrawn at the reference
bus. Equivalent to eliminating theta from f = B (theta_i - theta_j) with theta_ref = 0.
"""
function get_ptdf(branch, nbus; ref = nbus)
    nline = size(branch, 1)
    A = sparse(vcat(1:nline, 1:nline), vcat(branch.fr_bus, branch.to_bus),
               vcat(ones(nline), -ones(nline)), nline, nbus)
    Bd = spdiagm(0 => Float64.(branch.B))
    keep = setdiff(1:nbus, ref)
    BA = Bd * A[:, keep]                       # nline x (nbus-1)
    Bbus = Symmetric(A[:, keep]' * BA)
    F = cholesky(Bbus)                         # fails if the network is not connected
    ptdf = zeros(nline, nbus)
    ptdf[:, keep] = (F \ Matrix(BA'))'
    return ptdf
end

"""
    get_lodf(branch, ptdf)

LODF L[l, c]: share of line c's pre-outage flow that moves onto line l when c trips,
L[l,c] = (PTDF[l,fr(c)] - PTDF[l,to(c)]) / (1 - (PTDF[c,fr(c)] - PTDF[c,to(c)])).
Also returns the outages that do not island any bus. L[c, c] is set to 0: the outaged line is not
monitored in its own contingency.
"""
function get_lodf(branch, ptdf; tol = 1e-6)
    nline = size(branch, 1)
    L = zeros(nline, nline)
    valid = Int[]
    for c = 1:nline
        fr, to = branch.fr_bus[c], branch.to_bus[c]
        denom = 1 - (ptdf[c, fr] - ptdf[c, to])
        abs(denom) < tol && continue           # radial branch: its outage islands a bus
        push!(valid, c)
        @views L[:, c] .= (ptdf[:, fr] .- ptdf[:, to]) ./ denom
        L[c, c] = 0.0
    end
    return L, valid
end
