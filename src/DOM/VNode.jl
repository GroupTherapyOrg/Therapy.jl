# VNode.jl - Virtual DOM node representation

"""
Raw HTML content that won't be escaped.
Use carefully - can introduce XSS if used with untrusted input.
"""
struct RawHtml
    content::String
end

"""
A virtual DOM node representing an HTML element or component.

VNodes are lightweight representations used for:
- Server-side rendering to HTML strings
- Client-side DOM construction
- Diffing and reconciliation
"""
struct VNode
    tag::Symbol
    props::Dict{Symbol, Any}
    children::Vector{Any}
end

"""
    VNode(tag::Symbol; kwargs...)

Create a VNode with the given tag and props.
"""
function VNode(tag::Symbol; kwargs...)
    VNode(tag, Dict{Symbol, Any}(kwargs), Any[])
end

"""
    VNode(tag::Symbol, children...; kwargs...)

Create a VNode with children and props.
"""
function VNode(tag::Symbol, children::Vararg{Any}; kwargs...)
    VNode(tag, Dict{Symbol, Any}(kwargs), collect(Any, children))
end

"""
Fragment for grouping multiple elements without a wrapper.
"""
struct Fragment
    children::Vector{Any}
end

Fragment(children...) = Fragment(collect(Any, children))

"""
A conditional render node that can be toggled by JS.
SolidJS-style: content is inserted/removed from the DOM (not display:none).
Supports optional fallback content shown when condition is false.
"""
struct ShowNode
    condition::Any        # Signal getter or function returning Bool or truthy value
    content::Any          # The rendered content (VNode, Fragment, etc.)
    fallback::Any         # Content shown when condition is false (nothing = no fallback)
    initial_visible::Bool # Initial visibility state
end

"""
    Show(condition; fallback=nothing) do ... end -> ShowNode

Conditionally render children based on a boolean condition.
SolidJS-style — content is inserted/removed from the DOM, not hidden with CSS.

When `fallback` is provided, it renders when the condition is false.

# Examples
```julia
visible, set_visible = create_signal(true)

# Without fallback
Show(visible) do
    Div("I'm visible!")
end

# With fallback
Show(visible; fallback=P("Nothing to show")) do
    Div("Content here!")
end
```
"""
function Show(render::Function, condition::Function; fallback = nothing)
    initial = Base.invokelatest(condition)
    visible = !isnothing(initial) && initial != false && initial != 0
    # During @island analysis or island SSR, always evaluate content so hydration markers
    # and DocumentFragment DOM exist when toggled client-side. Outside islands, stay lazy.
    should_eval = visible || is_signal_analysis_mode() || _reactive_task_state().in_island_ssr
    content = should_eval ? Base.invokelatest(render) : nothing
    ShowNode(condition, content, fallback, visible)
end

function Show(render::Function, condition::Bool; fallback = nothing)
    content = condition ? Base.invokelatest(render) : nothing
    ShowNode(() -> condition, content, fallback, condition)
end

# Support SignalGetter / MemoGetter / MemoAnalysisGetter directly as condition
function Show(
    render::Function,
    condition::Union{SignalGetter, MemoGetter, MemoAnalysisGetter};
    fallback = nothing,
)
    initial = Base.invokelatest(condition)
    visible = !isnothing(initial) && initial != false && initial != 0
    should_eval = visible || is_signal_analysis_mode() || _reactive_task_state().in_island_ssr
    content = should_eval ? Base.invokelatest(render) : nothing
    ShowNode(condition, content, fallback, visible)
end

# Positional syntax: Show(condition, render)
function Show(condition::Bool, render::Function)
    if condition
        render() # Return the content directly when true
    else
        nothing # Return nothing when false
    end
end

"""
Parse mixed args into props dict and children vector.
Handles both keyword-style props and positional children.
"""
function parse_element_args(args...; kwargs...)
    props = Dict{Symbol, Any}(kwargs)
    children = Any[]

    for arg in args
        if arg isa Pair{Symbol, <:Any}
            props[arg.first] = arg.second
        elseif arg isa Dict
            merge!(props, arg)
        else
            push!(children, arg)
        end
    end

    return props, children
end

"""
A list render node for iterating over collections.
Similar to SolidJS's <For> component.
"""
struct ForNode
    items::Any                    # Items to iterate (can be signal getter or vector)
    render::Function              # Function that takes (item, index) and returns VNode
    key::Union{Function, Nothing} # Optional key extraction function (item -> key)
end

ForNode(items, render::Function) = ForNode(items, render, nothing)

"""
    For(items; key=nothing) do item, index
        ...
    end -> ForNode

Render a list of items. When `key` is provided (e.g. `For(rows; key = r -> r.id)`),
the WasmGC compiler emits a pure-Julia keyed reconciler with `<template>` cloning
and O(1) structural updates.

# Examples
```julia
items, set_items = create_signal(["a", "b", "c"])

For(items) do item, index
    Li(item)
end
```
"""
function For(render::Function, items; key::Union{Function, Nothing} = nothing)
    ForNode(items, render, key)
end

# Alternative syntax: For(items, render; key=nothing)
function For(items, render::Function; key::Union{Function, Nothing} = nothing)
    ForNode(items, render, key)
end

# Disambiguation: when both args are Functions (e.g., render + MemoAnalysisGetter),
# do-block syntax always passes render first
function For(render::Function, items::Function; key::Union{Function, Nothing} = nothing)
    ForNode(items, render, key)
end

"""
    OutletNode

A special VNode that acts as a placeholder for child route content.
During rendering, it gets replaced with the actual child content.

Used for nested routing - parent layouts contain Outlet() which renders
the matched child route's content.

See `Outlet()` for usage.
"""
struct OutletNode
    # Optional fallback content if no child route matches
    fallback::Any
end
