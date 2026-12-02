# TableOfContents.jl - Grid-integrated sticky right-hand table of contents.
#
# Occupies its own 12rem grid track at xl+ breakpoints so it never overlaps wide
# interactive @island demos or plot dashboards, and hides cleanly below xl.

function TableOfContents(sections::Vector{Tuple{String, String}})
    return Nav(
        Symbol("aria-label") => "On this page",
        :class =>
            "hidden xl:block sticky top-28 self-start max-h-[calc(100vh-8rem)] overflow-y-auto",
        Div(
            :class => "space-y-1",
            P(:class => "text-xs font-medium tv-muted mb-3 px-3", "On This Page"),
            For(sections) do (id, label)
                A(
                    :href => "#$id",
                    :class =>
                        "block rounded-full px-3 py-1.5 text-[13px] tv-body no-underline hover:bg-[var(--pill-hover)] transition-colors",
                    label,
                )
            end,
        ),
    )
end

function PageWithTOC(sections::Vector{Tuple{String, String}}, content)
    return Div(
        :class => "xl:grid xl:grid-cols-[minmax(0,1fr)_12rem] xl:gap-16",
        Div(:class => "min-w-0", content),
        TableOfContents(sections),
    )
end
