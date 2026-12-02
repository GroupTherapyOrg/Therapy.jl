# SignalTypesDemo.jl - All four primitive and WasmGC signal types in one @island:
# Int64 (i64 global), Bool (i32 global), Float64 (f64 global), String (WasmGC ref).

@island function SignalTypesDemo()
    count, set_count = create_signal(0)
    active, set_active = create_signal(false)
    temp, set_temp = create_signal(98.6)
    name, set_name = create_signal("")

    create_effect(
        () -> js(
            "console.log('signals:', \$1, \$2, \$3, \$4)",
            count(),
            active(),
            temp(),
            name(),
        ),
    )

    return Div(
        :class => "w-full max-w-md mx-auto space-y-2.5",
        # Int64
        Div(
            :class => "tv-control-surface flex items-center justify-between px-4 py-2.5",
            Span(:class => "text-xs font-mono font-medium tv-muted", "Int64"),
            Div(
                :class => "flex items-center gap-2",
                Button(
                    :class => "tv-pill tv-pill-sm w-8 px-0 font-mono",
                    :on_click => () -> set_count(count() - 1),
                    "-",
                ),
                Span(
                    :class =>
                        "font-mono text-sm font-semibold tabular-nums text-[var(--text)] min-w-[3.5ch] text-center",
                    count,
                ),
                Button(
                    :class => "tv-pill tv-pill-sm w-8 px-0 font-mono",
                    :on_click => () -> set_count(count() + 1),
                    "+",
                ),
            ),
        ),
        # Bool
        Div(
            :class => "tv-control-surface flex items-center justify-between px-4 py-2.5",
            Span(:class => "text-xs font-mono font-medium tv-muted", "Bool"),
            Button(
                :class => "tv-pill tv-pill-sm font-mono",
                :on_click => () -> set_active(!active()),
                Span(:class => "tv-accent font-semibold", active),
            ),
        ),
        # Float64
        Div(
            :class => "tv-control-surface flex items-center justify-between px-4 py-2.5",
            Span(:class => "text-xs font-mono font-medium tv-muted", "Float64"),
            Div(
                :class => "flex items-center gap-2",
                Button(
                    :class => "tv-pill tv-pill-sm w-8 px-0 font-mono",
                    :on_click => () -> set_temp(temp() - 1.0),
                    "-",
                ),
                Span(
                    :class =>
                        "font-mono text-sm font-semibold tabular-nums text-[var(--text)] min-w-[5ch] text-center",
                    temp,
                ),
                Button(
                    :class => "tv-pill tv-pill-sm w-8 px-0 font-mono",
                    :on_click => () -> set_temp(temp() + 1.0),
                    "+",
                ),
            ),
        ),
        # String
        Div(
            :class =>
                "tv-control-surface flex items-center justify-between gap-3 px-4 py-2.5",
            Span(:class => "text-xs font-mono font-medium tv-muted shrink-0", "String"),
            Div(
                :class => "flex items-center gap-2.5 min-w-0",
                Input(
                    :type => "text",
                    :placeholder => "type here...",
                    :class =>
                        "w-32 px-3 py-1 rounded-full text-xs bg-[var(--stage-bg)] text-[var(--text)] shadow-[inset_0_0_0_1px_var(--hairline)] focus:outline-none focus:shadow-[inset_0_0_0_2px_var(--accent)] placeholder:text-[var(--text-3)]",
                    :on_input => set_name,
                ),
                Span(
                    :class =>
                        "font-mono text-xs font-semibold tv-accent truncate max-w-[10ch]",
                    name,
                ),
            ),
        ),
    )
end
