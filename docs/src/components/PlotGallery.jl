# PlotGallery.jl - Build-time static WasmMakie plots rendered via html_snippet.
# Zero Wasm, zero hydration: each card embeds a canvas + Canvas2D command stream.

import WasmMakie as WM
using WasmMakie: lines!, scatter!, barplot!, heatmap!, band!, density!, surface!, wireframe!
using Therapy: RawHtml

function _gallery_cell(title::String, subtitle::String, snippet::String)
    return Div(
        :class => "tv-stage p-3.5 space-y-2.5",
        Div(
            :class => "flex items-baseline justify-between gap-2 px-0.5",
            Span(:class => "text-sm font-medium font-mono text-[var(--text)]", title),
            Span(:class => "text-xs tv-muted", subtitle),
        ),
        Div(
            :class => "tv-plot-canvas rounded-md bg-white overflow-hidden",
            RawHtml(snippet),
        ),
    )
end

function PlotGallery()
    W, H = 380.0, 260.0
    fig_snip(build; fonts::Bool) = begin
        fig = WM.Figure(size = (W, H))
        build(fig)
        WM.html_snippet(fig; fonts)
    end

    xs = collect(0.0:0.05:6.3)
    sin_ys = [sin(x) for x in xs]
    cos_ys = [cos(x) * 0.6 for x in xs]

    cells = [
        _gallery_cell(
            "Axis3 · surface!",
            "3D Blinn-Phong + wireframe",
            fig_snip(fonts = true) do fig
                ax = WM.Axis3(fig[1, 1]; title = "3D wave", azimuth = 4.0, elevation = 0.42, perspectiveness = 0.25)
                nx, ny = 21, 21
                gx = [-5.0 + 10.0 * (i - 1) / (nx - 1) for i in 1:nx]
                gy = [-5.0 + 10.0 * (j - 1) / (ny - 1) for j in 1:ny]
                gz = Float64[]
                for yj in gy, xi in gx
                    r = sqrt(xi * xi + yj * yj)
                    push!(gz, r == 0.0 ? 1.0 : sin(r) / r)
                end
                sf = surface!(ax, gx, gy, gz, Int64(nx), Int64(ny); colormap = :viridis)
                wireframe!(ax, gx, gy, gz, Int64(nx), Int64(ny); color = (0.0, 0.0, 0.0, 0.2), linewidth = 0.5)
                WM.Colorbar(fig[1, 2], sf)
            end,
        ),
        _gallery_cell(
            "Axis3 · Lorenz 3D",
            "lines! + scatter! + Colorbar",
            fig_snip(fonts = false) do fig
                ax = WM.Axis3(fig[1, 1]; title = "Lorenz attractor", azimuth = 3.9, elevation = 0.35, perspectiveness = 0.25)
                n = 1100
                lx, ly, lz, lc = Vector{Float64}(undef, n), Vector{Float64}(undef, n), Vector{Float64}(undef, n), Vector{Float64}(undef, n)
                x, y, z = 1.0, 1.0, 1.0
                for k in 1:n
                    lx[k], ly[k], lz[k] = x, y, z
                    dx = 10.0 * (y - x); dy = x * (28.0 - z) - y; dz = x * y - (8.0 / 3.0) * z
                    lc[k] = sqrt(dx*dx + dy*dy + dz*dz)
                    x += 0.008 * dx; y += 0.008 * dy; z += 0.008 * dz
                end
                ln = lines!(ax, lx, ly, lz; color = lc, colormap = :plasma, linewidth = 1.5)
                WM.Colorbar(fig[1, 2], ln)
            end,
        ),
        _gallery_cell(
            "lines!",
            "two waves, cycled colors",
            fig_snip(fonts = false) do fig
                ax = WM.Axis(fig[1, 1]; title = "waves", xlabel = "x", ylabel = "y")
                lines!(ax, xs, sin_ys; linewidth = 2.0)
                lines!(ax, xs, cos_ys; linewidth = 2.0)
            end,
        ),
        _gallery_cell(
            "scatter!",
            "markers and sizes",
            fig_snip(fonts = false) do fig
                ax = WM.Axis(fig[1, 1]; title = "scatter")
                scatter!(
                    ax,
                    [1.0, 2.0, 3.0, 4.0, 5.0],
                    [2.0, 4.5, 3.0, 5.5, 4.0];
                    color = :red,
                    markersize = 12.0,
                )
                scatter!(
                    ax,
                    [1.5, 2.5, 3.5, 4.5],
                    [4.0, 2.0, 4.8, 2.8];
                    marker = :rect,
                    markersize = 10.0,
                    color = :purple,
                )
            end,
        ),
        _gallery_cell(
            "barplot!",
            "categorical bars",
            fig_snip(fonts = false) do fig
                ax = WM.Axis(fig[1, 1]; title = "bars", xlabel = "category")
                barplot!(
                    ax,
                    [1.0, 2.0, 3.0, 4.0, 5.0],
                    [3.0, 7.0, 2.0, 5.0, 8.0];
                    color = :orange,
                )
            end,
        ),
        _gallery_cell(
            "heatmap! + Colorbar",
            "flat grid, viridis",
            fig_snip(fonts = false) do fig
                ax = WM.Axis(fig[1, 1]; title = "field")
                nx, ny = 24, 16
                vals = Float64[]
                for j in 0:(ny - 1), i in 0:(nx - 1)
                    push!(vals, sin(i / nx * 6.28) * cos(j / ny * 6.28))
                end
                xe = [Float64(i) for i in 0:nx]
                ye = [Float64(j) for j in 0:ny]
                hm = heatmap!(ax, xe, ye, vals, Int64(nx), Int64(ny))
                WM.Colorbar(fig[1, 2], hm)
            end,
        ),
        _gallery_cell(
            "band!",
            "shaded interval",
            fig_snip(fonts = false) do fig
                ax = WM.Axis(fig[1, 1]; title = "band")
                lo = [sin(x) - 0.3 - 0.1 * x for x in xs]
                hi = [sin(x) + 0.3 + 0.1 * x for x in xs]
                band!(ax, xs, lo, hi)
                lines!(ax, xs, sin_ys; color = :black, linewidth = 1.5)
            end,
        ),
        _gallery_cell(
            "density!",
            "kernel density",
            fig_snip(fonts = false) do fig
                ax = WM.Axis(fig[1, 1]; title = "density")
                vals = Float64[]
                seed = UInt64(7)
                for _ in 1:200
                    seed = seed * UInt64(6364136223846793005) + UInt64(1442695040888963407)
                    a = Float64(seed >> 32) / Float64(typemax(UInt32))
                    seed = seed * UInt64(6364136223846793005) + UInt64(1442695040888963407)
                    b = Float64(seed >> 32) / Float64(typemax(UInt32))
                    push!(vals, (a + b) * 3.0)
                end
                density!(ax, vals)
            end,
        ),
    ]

    return Div(:class => "grid grid-cols-1 md:grid-cols-2 gap-5", cells...)
end
