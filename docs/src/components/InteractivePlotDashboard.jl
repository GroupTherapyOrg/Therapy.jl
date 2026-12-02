# InteractivePlotDashboard.jl - 2x2 WasmMakie Figure driven by 3 WasmGC signals.
#
# One @island, one <canvas>, four Makie subplots (lines!, scatter!, barplot!,
# heatmap!) updated together in a single reactive create_effect pass.
#
# Automatically compiles as a live WasmGC @island when WasmMakie exposes
# WasmTarget v0.6 `ccall((:op, "canvas2d"), ...)` stubs; otherwise renders the
# identical 2x2 WasmMakie figure as a build-time SSR preview via html_snippet.

import WasmMakie as WM
using WasmMakie: lines!, scatter!, barplot!, heatmap!
using Therapy: RawHtml

function _wasmmakie_supports_wasm_v2()::Bool
    isdefined(WM, :WASMTARGET_V2) && return Bool(getfield(WM, :WASMTARGET_V2))
    isdefined(WM, :canvas_move_to) || return false
    try
        for ci in Base.code_lowered(WM.canvas_move_to, (Float64, Float64))
            for stmt in ci.code
                if stmt isa Expr && stmt.head === :foreigncall
                    return true
                end
            end
        end
    catch
    end
    return false
end

const _DASHBOARD_WASM_V2_READY = _wasmmakie_supports_wasm_v2()

function _build_dashboard_figure(fi::Int64, npts::Int64, sh::Int64)
    f = Float64(fi)
    phase = Float64(sh) * 0.5

    fig = WM.Figure(size = (1000.0, 560.0))

    # [1,1] lines! - depends on freq + n_pts
    ax_ln = WM.Axis(
        fig[1, 1];
        title = "lines!",
        subtitle = "freq + n_pts",
        xlabel = "x",
        ylabel = "sin(freq*x)",
    )
    n_ln = npts * Int64(12)
    xs_ln = Float64[]
    ys_ln = Float64[]
    i = Int64(1)
    while i <= n_ln
        xi = Float64(i) / Float64(n_ln) * 6.28318
        push!(xs_ln, xi)
        push!(ys_ln, sin(xi * f))
        i = i + Int64(1)
    end
    lines!(ax_ln, xs_ln, ys_ln; color = :blue, linewidth = 2.0)

    # [1,2] scatter! - depends on n_pts
    ax_sc = WM.Axis(
        fig[1, 2];
        title = "scatter!",
        subtitle = "n_pts",
        xlabel = "x",
        ylabel = "y",
    )
    xs_sc = Float64[]
    ys_sc = Float64[]
    seed = UInt64(1)
    j = Int64(1)
    while j <= npts
        seed = seed * UInt64(6364136223846793005) + UInt64(1442695040888963407)
        fx = Float64(seed >> 32) / Float64(typemax(UInt32))
        seed = seed * UInt64(6364136223846793005) + UInt64(1442695040888963407)
        fy = Float64(seed >> 32) / Float64(typemax(UInt32))
        push!(xs_sc, fx * 10.0)
        push!(ys_sc, fy * 10.0)
        j = j + Int64(1)
    end
    scatter!(ax_sc, xs_sc, ys_sc; color = :red, markersize = 8.0)

    # [2,1] barplot! - depends on shift
    ax_bp = WM.Axis(
        fig[2, 1];
        title = "barplot!",
        subtitle = "shift",
        xlabel = "category",
        ylabel = "value",
    )
    base = Float64[3.0, 7.0, 2.0, 5.0, 8.0, 4.0, 6.0]
    nb = Int64(length(base))
    xs_bp = Float64[]
    hs_bp = Float64[]
    k = Int64(1)
    while k <= nb
        push!(xs_bp, Float64(k))
        idx = (k - Int64(1) + sh) % nb
        if idx < Int64(0)
            idx = idx + nb
        end
        push!(hs_bp, base[idx + Int64(1)])
        k = k + Int64(1)
    end
    barplot!(ax_bp, xs_bp, hs_bp; color = :green)

    # [2,2] heatmap! - depends on freq + shift
    ax_hm = WM.Axis(
        fig[2, 2];
        title = "heatmap!",
        subtitle = "freq + shift",
        xlabel = "x",
        ylabel = "y",
    )
    nx = Int64(20)
    ny = Int64(12)
    values = Float64[]
    col = Int64(0)
    while col < ny
        rowi = Int64(0)
        while rowi < nx
            x = Float64(rowi) / Float64(nx) * 6.28318
            y = Float64(col) / Float64(ny) * 6.28318
            push!(values, sin(x * f + phase) * cos(y * f))
            rowi = rowi + Int64(1)
        end
        col = col + Int64(1)
    end
    xs_hm = Float64[]
    e = Int64(0)
    while e <= nx
        push!(xs_hm, Float64(e) / Float64(nx) * 10.0)
        e = e + Int64(1)
    end
    ys_hm = Float64[]
    e = Int64(0)
    while e <= ny
        push!(ys_hm, Float64(e) / Float64(ny) * 6.0)
        e = e + Int64(1)
    end
    heatmap!(ax_hm, xs_hm, ys_hm, values, nx, ny)

    return fig
end

if _DASHBOARD_WASM_V2_READY
    @island function InteractivePlotDashboard()
        freq, set_freq = create_signal(Int64(3))
        n_pts, set_n_pts = create_signal(Int64(12))
        shift, set_shift = create_signal(Int64(0))

        create_effect(
            () -> begin
                fig = _build_dashboard_figure(freq(), n_pts(), shift())
                WM.render!(fig, WM.WasmCtx())
            end,
        )

        btn_cls = "tv-pill tv-pill-sm w-8 px-0 font-mono select-none"

        return Div(
            :class => "flex flex-col items-center gap-5 w-full",
            Div(
                :class =>
                    "w-full rounded-lg bg-white border border-[var(--hairline)] overflow-hidden p-2",
                Canvas(
                    :width => 1000,
                    :height => 560,
                    :style => "display:block;width:100%;height:auto;",
                ),
            ),
            Div(
                :class => "flex flex-wrap justify-center gap-4 pt-1",
                Div(
                    :class => "tv-control-surface flex items-center gap-2.5 px-3.5 py-2",
                    Span(:class => "text-xs font-mono tv-muted", "freq"),
                    Button(
                        :on_click => () -> set_freq(max(Int64(1), freq() - Int64(1))),
                        :class => btn_cls,
                        "-",
                    ),
                    Span(
                        :class =>
                            "text-sm font-mono font-semibold tabular-nums text-[var(--text)] min-w-[2.5ch] text-center",
                        freq,
                    ),
                    Button(
                        :on_click => () -> set_freq(freq() + Int64(1)),
                        :class => btn_cls,
                        "+",
                    ),
                ),
                Div(
                    :class => "tv-control-surface flex items-center gap-2.5 px-3.5 py-2",
                    Span(:class => "text-xs font-mono tv-muted", "n_pts"),
                    Button(
                        :on_click => () -> set_n_pts(max(Int64(4), n_pts() - Int64(4))),
                        :class => btn_cls,
                        "-",
                    ),
                    Span(
                        :class =>
                            "text-sm font-mono font-semibold tabular-nums text-[var(--text)] min-w-[3ch] text-center",
                        n_pts,
                    ),
                    Button(
                        :on_click => () -> set_n_pts(n_pts() + Int64(4)),
                        :class => btn_cls,
                        "+",
                    ),
                ),
                Div(
                    :class => "tv-control-surface flex items-center gap-2.5 px-3.5 py-2",
                    Span(:class => "text-xs font-mono tv-muted", "shift"),
                    Button(
                        :on_click => () -> set_shift(shift() - Int64(1)),
                        :class => btn_cls,
                        "-",
                    ),
                    Span(
                        :class =>
                            "text-sm font-mono font-semibold tabular-nums text-[var(--text)] min-w-[3ch] text-center",
                        shift,
                    ),
                    Button(
                        :on_click => () -> set_shift(shift() + Int64(1)),
                        :class => btn_cls,
                        "+",
                    ),
                ),
            ),
        )
    end
else
    function InteractivePlotDashboard()
        fig = _build_dashboard_figure(Int64(3), Int64(12), Int64(0))
        snippet = WM.html_snippet(fig; fonts = false)
        return Div(
            :class => "flex flex-col items-center gap-4 w-full",
            Div(
                :class =>
                    "w-full rounded-lg bg-white border border-[var(--hairline)] overflow-hidden p-2 [&_canvas]:block [&_canvas]:w-full [&_canvas]:h-auto",
                RawHtml(snippet),
            ),
            Div(
                :class =>
                    "tv-control-surface flex flex-wrap items-center justify-center gap-x-4 gap-y-1.5 px-4 py-2 text-xs font-mono tv-muted",
                Span("freq = 3"),
                Span("n_pts = 12"),
                Span("shift = 0"),
                Span(
                    :class => "text-[var(--text-2)]",
                    "Build-time WasmMakie SSR preview (live WasmGC controls enable once WasmMakie updates to WasmTarget v0.6)",
                ),
            ),
        )
    end
end
