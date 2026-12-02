# InteractiveCounter.jl - WasmGC @island demonstrating create_signal, create_memo, and create_effect.
# Compiled to a compact WebAssembly module via WasmTarget v0.6.

@island function InteractiveCounter(; initial::Int = 0)
    count, set_count = create_signal(initial)
    doubled = create_memo(() -> count() * 2)

    create_effect(
        () -> js("console.log('count:', \$1, 'doubled:', \$2)", count(), doubled()),
    )

    return Div(
        :class => "flex flex-col items-center gap-4",
        Div(
            :class => "flex items-center gap-5",
            Button(
                :on_click => () -> set_count(count() - 1),
                :class => "tv-pill tv-pill-icon font-mono text-lg select-none",
                "-",
            ),
            Span(
                :class =>
                    "text-4xl font-mono font-semibold tabular-nums text-[var(--text)] min-w-[3.5ch] text-center",
                count,
            ),
            Button(
                :on_click => () -> set_count(count() + 1),
                :class => "tv-pill tv-pill-icon font-mono text-lg select-none",
                "+",
            ),
        ),
        Span(
            :class =>
                "inline-flex items-center gap-1.5 text-xs font-mono font-medium px-3.5 py-1.5 rounded-full bg-[var(--stage-bg)] shadow-[inset_0_0_0_1px_var(--hairline-strong)] text-[var(--text-2)]",
            "doubled ",
            Span(:class => "tv-accent font-semibold tabular-nums", doubled),
        ),
    )
end
