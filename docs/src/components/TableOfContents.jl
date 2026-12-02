# TableOfContents.jl - Grid-integrated sticky right-hand table of contents.
#
# Occupies its own 12rem grid track at xl+ breakpoints so it never overlaps wide
# interactive @island demos or plot dashboards, and hides cleanly below xl.

function TableOfContents(sections::Vector{Tuple{String, String}})
    return Nav(
        Symbol("aria-label") => "On this page",
        :class =>
            "hidden xl:block sticky top-24 self-start max-h-[calc(100vh-7rem)] overflow-y-auto border-l border-[var(--hairline)] pl-4",
        Div(
            :class => "space-y-0.5",
            P(
                :class =>
                    "text-[11px] font-mono uppercase tracking-wider tv-muted mb-3 px-2",
                "On This Page",
            ),
            For(sections) do (id, label)
                A(
                    :href => "#$id",
                    :class =>
                        "block rounded-lg px-2 py-1.5 text-[13px] tv-body no-underline hover:bg-[var(--pill-hover)] hover:text-[var(--text)] transition-colors",
                    label,
                )
            end,
        ),
    )
end

function PageWithTOC(sections::Vector{Tuple{String, String}}, content)
    return Div(
        :class => "xl:grid xl:grid-cols-[minmax(0,1fr)_12rem] xl:gap-14",
        Div(:class => "min-w-0", content),
        TableOfContents(sections),
    )
end
