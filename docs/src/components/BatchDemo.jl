# BatchDemo.jl - Auto-batched event handlers in WasmGC.
# Each click updates two signals, while the dependent effect runs once.

@island function BatchDemo()
    a, set_a = create_signal(0)
    b, set_b = create_signal(0)

    create_effect(() -> js("console.log('effect: a=', \$1, 'b=', \$2)", a(), b()))

    return Div(
        :class => "w-full max-w-sm mx-auto space-y-4",
        Div(
            :class => "tv-control-surface px-4 py-3 text-center",
            P(
                :class => "text-lg font-medium text-[var(--text)] font-mono tabular-nums",
                "a=",
                Span(:class => "tv-accent font-semibold", a),
                "  b=",
                Span(:class => "tv-accent-secondary font-semibold", b),
            ),
        ),
        Div(
            :class => "flex justify-center gap-3",
            Button(
                :class => "tv-pill tv-pill-accent",
                :on_click =>
                    () -> begin
                        set_a(a() + 1)
                        set_b(b() + 10)
                    end,
                "Increment both",
            ),
            Button(
                :class => "tv-pill",
                :on_click =>
                    () -> begin
                        set_a(0)
                        set_b(0)
                    end,
                "Reset",
            ),
        ),
        P(
            :class => "text-xs text-center tv-muted",
            "Open the browser console: each click logs ",
            Strong(:class => "text-[var(--text)]", "one"),
            " effect, not two.",
        ),
    )
end
