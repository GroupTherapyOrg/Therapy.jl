# NotebookDemo.jl - Interactive reactive notebook cell demo compiled to WasmGC.
#
# A pure-Therapy, trim-verifiable @island combining a two-way range slider
# (:on_input), multiple derived create_memo cells, and Show() code toggling.

@island function NotebookDemo(; n_init::Int = 12)
    n, set_n = create_signal(n_init)
    show_code, set_show_code = create_signal(1)

    tri_sum = create_memo(
        () -> begin
            k = n()
            s = Int64(0)
            i = Int64(1)
            while i <= k
                s = s + i
                i = i + Int64(1)
            end
            s
        end,
    )

    sq_sum = create_memo(
        () -> begin
            k = n()
            s = Int64(0)
            i = Int64(1)
            while i <= k
                s = s + i * i
                i = i + Int64(1)
            end
            s
        end,
    )

    return Div(
        :class => "w-full max-w-xl mx-auto space-y-3",
        # Notebook header bar
        Div(
            :class => "flex items-center justify-between gap-3",
            Div(
                :class => "flex items-center gap-2",
                Span(:class => "w-2 h-2 rounded-full bg-[var(--accent)]"),
                Span(
                    :class => "font-mono text-xs font-medium text-[var(--text)]",
                    "series.jl",
                ),
            ),
            Button(
                :type => "button",
                :class => "tv-pill tv-pill-sm font-mono",
                :on_click => () -> set_show_code(1 - show_code()),
                "Toggle code",
            ),
        ),
        # Cell 1: @bind slider input
        Div(
            :class => "tv-control-surface p-4 space-y-2.5",
            Div(
                :class => "flex items-center gap-3",
                Span(:class => "font-mono text-xs tv-muted shrink-0", "n"),
                Input(
                    :type => "range",
                    :min => "1",
                    :max => "50",
                    :value => n,
                    :on_input => set_n,
                    :class => "flex-1 accent-[var(--accent)] cursor-pointer",
                ),
                Span(
                    :class =>
                        "font-mono text-sm font-semibold tabular-nums tv-accent min-w-[3ch] text-right",
                    n,
                ),
            ),
            Show(show_code) do
                Div(
                    :class =>
                        "rounded-md border border-[var(--hairline)] bg-[var(--code-bg)] text-[var(--code-text)] px-3 py-2 font-mono text-xs overflow-x-auto",
                    "n, set_n = create_signal(12)  # bound to range slider",
                )
            end,
        ),
        # Cell 2: sum(1:n) reactive memo
        Div(
            :class => "tv-control-surface p-4 space-y-2.5",
            Div(
                :class => "flex items-center justify-between gap-3",
                Span(:class => "font-mono text-xs tv-muted", "sum(1:n)"),
                Span(
                    :class =>
                        "font-mono text-base font-semibold tabular-nums text-[var(--text)]",
                    tri_sum,
                ),
            ),
            Show(show_code) do
                Div(
                    :class =>
                        "rounded-md border border-[var(--hairline)] bg-[var(--code-bg)] text-[var(--code-text)] px-3 py-2 font-mono text-xs overflow-x-auto",
                    "tri_sum = create_memo(() -> sum(1:n()))",
                )
            end,
        ),
        # Cell 3: sum(i^2 for i in 1:n) reactive memo
        Div(
            :class => "tv-control-surface p-4 space-y-2.5",
            Div(
                :class => "flex items-center justify-between gap-3",
                Span(:class => "font-mono text-xs tv-muted", "sum(abs2, 1:n)"),
                Span(
                    :class =>
                        "font-mono text-base font-semibold tabular-nums tv-accent-secondary",
                    sq_sum,
                ),
            ),
            Show(show_code) do
                Div(
                    :class =>
                        "rounded-md border border-[var(--hairline)] bg-[var(--code-bg)] text-[var(--code-text)] px-3 py-2 font-mono text-xs overflow-x-auto",
                    "sq_sum = create_memo(() -> sum(i -> i * i, 1:n()))",
                )
            end,
        ),
    )
end
