# ShowDemo.jl - SolidJS-style Show() with fallback and owner disposal.
# Toggling inserts or removes real DOM nodes rather than toggling CSS display.

@island function ShowDemo(; initial_visible::Int = 1)
    visible, set_visible = create_signal(initial_visible)

    create_effect(() -> js("console.log('ShowDemo visible:', \$1)", visible()))

    return Div(
        :class => "w-full max-w-md space-y-4 mx-auto",
        Div(
            :class => "flex justify-center",
            Button(
                :class => "tv-pill tv-pill-accent",
                :on_click => () -> set_visible(1 - visible()),
                "Toggle Content",
            ),
        ),
        Show(
            visible;
            fallback = Div(
                :class =>
                    "p-5 rounded-2xl border border-dashed border-[var(--hairline-strong)] bg-[var(--surface)] tv-body text-center space-y-1.5",
                P(
                    :class => "text-sm font-medium text-[var(--text)]",
                    "Content is hidden. Click Toggle to restore it.",
                ),
                P(
                    :class => "text-xs font-mono tv-muted",
                    "Rendered via the ",
                    Code(:class => "tv-code tv-accent", "fallback"),
                    " prop while the condition is false.",
                ),
            ),
        ) do
            Div(
                :class =>
                    "p-5 rounded-2xl border border-[var(--accent-edge)] bg-[var(--accent-soft)] space-y-1.5",
                P(
                    :class => "font-semibold tv-accent text-sm",
                    "Mounted in the DOM right now",
                ),
                P(
                    :class => "text-sm tv-body",
                    "Inspect this element: clicking Toggle ",
                    Strong(:class => "text-[var(--text)]", "removes"),
                    " these nodes and swaps in the fallback branch.",
                ),
            )
        end,
    )
end
