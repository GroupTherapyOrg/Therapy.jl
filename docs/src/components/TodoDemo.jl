# TodoDemo.jl - Dynamic keyed list rendering with For() and Show().
#
# Demonstrates memo-derived Vector{String} slices, owner disposal when items
# shrink, and closure-based Show() conditions compiled to WasmGC.

function TodoDemo()
    return TodoList(items_data = [
        "Buy milk",
        "Write Julia code",
        "Ship to production",
        "Review PR",
        "Fix tests",
    ])
end

@island function TodoList(; items_data::Vector{String} = String[])
    remaining, set_remaining = create_signal(length(items_data))
    total, _ = create_signal(length(items_data))

    visible = create_memo(
        () -> begin
            n = remaining()
            result = String[]
            for i in 1:min(n, length(items_data))
                push!(result, items_data[i])
            end
            result
        end,
    )

    create_effect(() -> js("console.log('todo remaining:', \$1)", remaining()))

    return Div(
        :class => "w-full max-w-md mx-auto space-y-4",
        Div(
            :class => "flex items-center justify-between",
            H3(:class => "tv-title text-lg", "Todos"),
            Span(
                :class => "text-xs font-mono tabular-nums tv-muted",
                Span(:class => "tv-accent font-semibold", remaining),
                " / $(length(items_data))",
            ),
        ),
        Div(
            :class => "space-y-2",
            For(visible) do item
                Div(
                    :class => "tv-control-surface flex items-center px-4 py-2.5",
                    Span(:class => "text-sm text-[var(--text)]", item),
                )
            end,
        ),
        Div(
            :class => "flex items-center justify-center gap-3",
            Show(() -> remaining() > 0) do
                Button(
                    :class => "tv-pill tv-pill-sm text-red-600 dark:text-red-400",
                    :on_click => () -> set_remaining(remaining() - 1),
                    "Remove last",
                )
            end,
            Show(() -> remaining() < total()) do
                Button(
                    :class => "tv-pill tv-pill-sm tv-pill-accent",
                    :on_click => () -> set_remaining(remaining() + 1),
                    "Add back",
                )
            end,
        ),
        Show(() -> remaining() > 0) do
            P(
                :class => "text-xs text-center tv-muted",
                "Click 'Remove last' to shrink the list and dispose item owners.",
            )
        end,
    )
end
