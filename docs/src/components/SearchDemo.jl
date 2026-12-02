# SearchDemo.jl - Real-time search filtering with pagination compiled to WasmGC.
#
# Tier 1: SearchDemo() runs at SSR/build time with full Julia access.
# Tier 2: SearchableList() is an @island storing `query` as a WasmGC string
#   signal and filtering `items_data` inside a reactive memo.

function SearchDemo()
    items = [
        "Julia",
        "Python",
        "Rust",
        "Go",
        "JavaScript",
        "TypeScript",
        "Haskell",
        "Elixir",
        "Ruby",
        "Swift",
        "Kotlin",
        "Scala",
        "C",
        "C++",
        "C#",
        "R",
        "MATLAB",
        "Fortran",
        "Lisp",
        "Clojure",
        "Erlang",
        "Dart",
        "Zig",
        "Nim",
        "Crystal",
        "OCaml",
        "F#",
        "Lua",
        "Perl",
        "PHP",
        "Java",
        "Assembly",
        "Prolog",
        "Scheme",
        "Racket",
        "COBOL",
        "Bash",
    ]
    return SearchableList(items_data = items, visible_init = 12)
end

@island function SearchableList(;
    items_data::Vector{String} = String[],
    visible_init::Int = 12,
)
    query, set_query = create_signal("")
    visible_count, set_visible_count = create_signal(visible_init)
    total_count, _ = create_signal(length(items_data))

    visible_items = create_memo(
        () -> begin
            q = lowercase(query())
            n = visible_count()

            filtered = String[]
            for i in 1:length(items_data)
                if length(q) == 0 || startswith(lowercase(items_data[i]), q)
                    push!(filtered, items_data[i])
                end
            end

            result = String[]
            for i in 1:min(n, length(filtered))
                push!(result, filtered[i])
            end
            result
        end,
    )

    create_effect(
        () -> js("console.log('showing', \$1, 'of', \$2)", visible_count(), total_count()),
    )

    return Div(
        :class => "w-full max-w-2xl space-y-5",
        Div(
            :class => "relative",
            Input(
                :type => "text",
                :placeholder => "Search languages...",
                :class => "tv-search pr-28",
                :on_input => set_query,
            ),
            Span(
                :class =>
                    "absolute right-4 top-1/2 -translate-y-1/2 text-xs font-mono tv-muted",
                "$(length(items_data)) languages",
            ),
        ),
        Div(
            :class => "grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-2.5",
            For(visible_items) do item
                Div(
                    :class =>
                        "tv-control-surface px-3.5 py-2.5 text-sm font-medium text-[var(--text)]",
                    item,
                )
            end,
        ),
        Div(
            :class => "flex items-center justify-center gap-3",
            Show(() -> visible_count() < total_count()) do
                Button(
                    :class => "tv-pill tv-pill-sm",
                    :on_click => () -> set_visible_count(visible_count() + 12),
                    "show more",
                )
            end,
            Show(() -> visible_count() > 12) do
                Button(
                    :class => "tv-pill tv-pill-sm",
                    :on_click => () -> set_visible_count(visible_count() - 12),
                    "show less",
                )
            end,
        ),
    )
end
