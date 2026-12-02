# DataTable.jl - Two-tier SSR + WasmGC @island sortable, paginated table.
#
# Tier 1: DataTable() runs at build/request time with full Julia access.
# Tier 2: DataExplorer() compiles to WasmGC, sorting row indices by any
#   column using Julia string comparisons and paginating via reactive memos.

function DataTable()
    names = [
        "Alice",
        "Bob",
        "Carol",
        "Dave",
        "Eve",
        "Frank",
        "Grace",
        "Heidi",
        "Ivan",
        "Judy",
        "Karl",
        "Laura",
        "Mallory",
        "Niaj",
        "Oscar",
        "Peggy",
        "Quinn",
        "Rupert",
        "Sybil",
        "Trent",
    ]
    ages = [
        "28",
        "35",
        "42",
        "23",
        "31",
        "45",
        "27",
        "33",
        "29",
        "38",
        "41",
        "26",
        "34",
        "30",
        "36",
        "24",
        "39",
        "44",
        "32",
        "37",
    ]
    scores = [
        "95.2",
        "87.1",
        "91.8",
        "78.4",
        "93.6",
        "82.3",
        "96.1",
        "88.5",
        "90.3",
        "84.7",
        "76.9",
        "94.2",
        "89.1",
        "85.6",
        "92.4",
        "79.8",
        "86.3",
        "77.5",
        "91.1",
        "83.9",
    ]
    cities = [
        "Portland",
        "Austin",
        "Denver",
        "Seattle",
        "Boston",
        "Chicago",
        "Miami",
        "Phoenix",
        "Dallas",
        "Atlanta",
        "Detroit",
        "Oakland",
        "Tampa",
        "Raleigh",
        "Nashville",
        "Memphis",
        "Richmond",
        "Boulder",
        "Eugene",
        "Tucson",
    ]

    return DataExplorer(
        col_names = names,
        col_ages = ages,
        col_scores = scores,
        col_cities = cities,
    )
end

@island function DataExplorer(;
    col_names::Vector{String} = String[],
    col_ages::Vector{String} = String[],
    col_scores::Vector{String} = String[],
    col_cities::Vector{String} = String[],
)
    visible_count, set_visible_count = create_signal(10)
    total_rows, _ = create_signal(length(col_names))
    sort_col, set_sort_col = create_signal(0) # 0=none, +N=col N asc, -N=desc

    visible_indices = create_memo(
        () -> begin
            c = sort_col()
            n = visible_count()
            total = length(col_names)

            indices = Int64[]
            for i in 1:total
                push!(indices, Int64(i))
            end

            if c == 1 || c == -1
                for ii in 2:length(indices)
                    key_idx = indices[ii]
                    jj = ii - 1
                    while jj >= 1
                        if c > 0
                            if isless(col_names[indices[jj]], col_names[key_idx])
                                break
                            end
                        else
                            if isless(col_names[key_idx], col_names[indices[jj]])
                                break
                            end
                        end
                        indices[jj + 1] = indices[jj]
                        jj -= 1
                    end
                    indices[jj + 1] = key_idx
                end
            elseif c == 2 || c == -2
                for ii in 2:length(indices)
                    key_idx = indices[ii]
                    jj = ii - 1
                    while jj >= 1
                        if c > 0
                            if isless(col_ages[indices[jj]], col_ages[key_idx])
                                break
                            end
                        else
                            if isless(col_ages[key_idx], col_ages[indices[jj]])
                                break
                            end
                        end
                        indices[jj + 1] = indices[jj]
                        jj -= 1
                    end
                    indices[jj + 1] = key_idx
                end
            elseif c == 3 || c == -3
                for ii in 2:length(indices)
                    key_idx = indices[ii]
                    jj = ii - 1
                    while jj >= 1
                        if c > 0
                            if isless(col_scores[indices[jj]], col_scores[key_idx])
                                break
                            end
                        else
                            if isless(col_scores[key_idx], col_scores[indices[jj]])
                                break
                            end
                        end
                        indices[jj + 1] = indices[jj]
                        jj -= 1
                    end
                    indices[jj + 1] = key_idx
                end
            elseif c == 4 || c == -4
                for ii in 2:length(indices)
                    key_idx = indices[ii]
                    jj = ii - 1
                    while jj >= 1
                        if c > 0
                            if isless(col_cities[indices[jj]], col_cities[key_idx])
                                break
                            end
                        else
                            if isless(col_cities[key_idx], col_cities[indices[jj]])
                                break
                            end
                        end
                        indices[jj + 1] = indices[jj]
                        jj -= 1
                    end
                    indices[jj + 1] = key_idx
                end
            end

            result = Int64[]
            for i in 1:min(n, length(indices))
                push!(result, indices[i])
            end
            result
        end,
    )

    sort_by_name() = begin
        if sort_col() == 1
            set_sort_col(-1)
        else
            set_sort_col(1)
        end
    end
    sort_by_age() = begin
        if sort_col() == 2
            set_sort_col(-2)
        else
            set_sort_col(2)
        end
    end
    sort_by_score() = begin
        if sort_col() == 3
            set_sort_col(-3)
        else
            set_sort_col(3)
        end
    end
    sort_by_city() = begin
        if sort_col() == 4
            set_sort_col(-4)
        else
            set_sort_col(4)
        end
    end

    th_class = "text-left px-4 py-3 text-xs font-mono uppercase tracking-wider text-[var(--text-2)] cursor-pointer hover:text-[var(--accent)] transition-colors select-none"

    create_effect(
        () -> js(
            "console.log('table: col=', \$1, 'showing', \$2)",
            sort_col(),
            visible_count(),
        ),
    )

    return Div(
        :class => "w-full max-w-3xl mx-auto",
        Div(
            :class => "tv-control-surface overflow-x-auto",
            Table(
                :class => "w-full text-sm",
                Thead(Tr(
                    :class => "border-b border-[var(--hairline)] bg-[var(--surface-2)]/60",
                    Th(:class => th_class, :on_click => sort_by_name, "Name"),
                    Th(:class => th_class, :on_click => sort_by_age, "Age"),
                    Th(:class => th_class, :on_click => sort_by_score, "Score"),
                    Th(:class => th_class, :on_click => sort_by_city, "City"),
                )),
                Tbody(
                    For(visible_indices) do idx
                        Tr(
                            :class =>
                                "border-t border-[var(--hairline)] hover:bg-[var(--surface-2)]/40 transition-colors",
                            Td(
                                :class => "px-4 py-2.5 font-medium text-[var(--text)]",
                                col_names[idx],
                            ),
                            Td(
                                :class => "px-4 py-2.5 font-mono tabular-nums tv-body",
                                col_ages[idx],
                            ),
                            Td(
                                :class => "px-4 py-2.5 font-mono tabular-nums tv-accent",
                                col_scores[idx],
                            ),
                            Td(:class => "px-4 py-2.5 tv-body", col_cities[idx]),
                        )
                    end,
                ),
            ),
        ),
        Div(
            :class => "flex items-center justify-center gap-3 pt-4",
            Show(() -> visible_count() < total_rows()) do
                Button(
                    :class => "tv-pill tv-pill-sm",
                    :on_click => () -> set_visible_count(visible_count() + 10),
                    "show more",
                )
            end,
            Show(() -> visible_count() > 10) do
                Button(
                    :class => "tv-pill tv-pill-sm",
                    :on_click => () -> set_visible_count(visible_count() - 10),
                    "show less",
                )
            end,
        ),
    )
end
