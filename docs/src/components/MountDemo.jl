# MountDemo.jl - Contrasts on_mount (runs once after hydration) with
# create_effect (re-runs whenever a tracked signal changes).

@island function MountDemo()
    count, set_count = create_signal(0)

    on_mount(() -> js("console.log('on_mount: I ran once!')"))
    create_effect(() -> js("console.log('create_effect: count is', \$1)", count()))

    return Div(
        :class => "w-full max-w-md space-y-4 flex flex-col items-center",
        Div(
            :class => "flex items-center gap-4",
            Button(
                :class => "tv-pill tv-pill-accent",
                :on_click => () -> set_count(count() + 1),
                "Click me",
            ),
            P(
                :class =>
                    "tv-control-surface px-4 py-2 text-sm font-mono tabular-nums text-[var(--text)]",
                "count: ",
                count,
            ),
        ),
        P(
            :class => "text-xs tv-muted text-center",
            "Open the console (F12): on_mount logs once on hydration, while create_effect logs on every click.",
        ),
    )
end
