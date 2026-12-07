# Render.jl - Server-side rendering to HTML

"""
Self-closing HTML tags (void elements).
"""
const VOID_ELEMENTS = Set([
    :area,
    :base,
    :br,
    :col,
    :embed,
    :hr,
    :img,
    :input,
    :link,
    :meta,
    :param,
    :source,
    :track,
    :wbr,
])

"""
HTML attributes that don't need a value (boolean attributes).
"""
const BOOLEAN_ATTRIBUTES = Set([
    :async,
    :autofocus,
    :autoplay,
    :checked,
    :controls,
    :default,
    :defer,
    :disabled,
    :formnovalidate,
    :hidden,
    :ismap,
    :loop,
    :multiple,
    :muted,
    :nomodule,
    :novalidate,
    :open,
    :playsinline,
    :readonly,
    :required,
    :reversed,
    :selected,
])

"""
Tags where content should NOT be HTML escaped (raw text elements).
"""
const RAW_TEXT_ELEMENTS = Set([:script, :style])

"""
SSR context for tracking hydration keys and state.
"""
mutable struct SSRContext
    hydration_key::Int
    signals::Dict{Int, Any}   # Signal ID -> current value (for hydration)
    in_raw_text_element::Bool # True when inside script/style tags
    in_for_node::Bool         # True when inside ForNode items (skip data-hk)
    in_island::Bool           # True only inside <therapy-island> (skip data-hk outside)
end

SSRContext(hk::Int, signals::Dict{Int, Any}, in_raw::Bool, in_for::Bool) =
    SSRContext(hk, signals, in_raw, in_for, false)
SSRContext() = SSRContext(0, Dict{Int, Any}(), false, false, false)

"""
Generate next hydration key.
"""
function next_hydration_key!(ctx::SSRContext)::Int
    ctx.hydration_key += 1
    return ctx.hydration_key
end

"""
    render_to_string(node) -> String

Render a VNode tree to an HTML string.

# Examples
```julia
html = render_to_string(
    Div(:class => "container",
        H1("Hello World"),
        P("Welcome to Therapy.jl!")
    )
)
# => "<div class=\"container\"><h1>Hello World</h1><p>Welcome to Therapy.jl!</p></div>"
```
"""
function render_to_string(node)::String
    io = IOBuffer()
    ctx = SSRContext()
    render_html!(io, node, ctx)
    return String(take!(io))
end

"""
    render_to_string(node, ctx::SSRContext) -> String

Render with an existing SSR context (for hydration key tracking).
"""
function render_to_string(node, ctx::SSRContext)::String
    io = IOBuffer()
    render_html!(io, node, ctx)
    return String(take!(io))
end

@inline _is_reactive_text_child(child) = child isa SignalGetter ||
    child isa MemoAnalysisGetter ||
    child isa MemoGetter

"""
Internal: Render a node to the IO buffer.
"""
function render_html!(io::IO, s::Union{SecretValue, Base.SecretBuffer}, ctx::SSRContext)
    label = s isa SecretValue ? " `$(s.name)`" : ""
    throw(SecretLeakError(
        "Refused to render server-only secret$(label) into HTML output. " *
        "Keep secrets strictly on the server and use `public_env(\"PUBLIC_...\")` for browser-safe config."
    ))
end

function render_html!(io::IO, node::VNode, ctx::SSRContext)
    tag = string(node.tag)

    # Open tag
    print(io, "<", tag)

    # Add hydration key only inside <therapy-island> (skip for script/style and ForNode items)
    if ctx.in_island && node.tag ∉ RAW_TEXT_ELEMENTS && !ctx.in_for_node
        hk = next_hydration_key!(ctx)
        print(io, " data-hk=\"", hk, "\"")
    end

    # Render props
    render_props!(io, node.props, ctx)

    if node.tag in VOID_ELEMENTS
        # Self-closing
        print(io, " />")
    else
        print(io, ">")

        # Track if we're inside a raw text element (script/style)
        was_in_raw = ctx.in_raw_text_element
        if node.tag in RAW_TEXT_ELEMENTS
            ctx.in_raw_text_element = true
        end

        # Render children; wrap non-sole reactive signal/memo children in a dedicated
        # <span> with its own data-hk inside islands so hydration updates never clobber sibling text.
        has_siblings = length(node.children) > 1
        for child in node.children
            if ctx.in_island && has_siblings && !ctx.in_for_node && _is_reactive_text_child(child)
                child_hk = next_hydration_key!(ctx)
                print(io, "<span data-hk=\"", child_hk, "\">")
                render_html!(io, child, ctx)
                print(io, "</span>")
            else
                render_html!(io, child, ctx)
            end
        end

        # Restore raw text state
        ctx.in_raw_text_element = was_in_raw

        # Close tag
        print(io, "</", tag, ">")
    end
end

function render_html!(io::IO, node::ComponentInstance, ctx::SSRContext)
    # Render the component, then render its output
    rendered = render_component(node)
    render_html!(io, rendered, ctx)
end

function render_html!(io::IO, node::Fragment, ctx::SSRContext)
    for child in node.children
        render_html!(io, child, ctx)
    end
end

function render_html!(io::IO, node::ShowNode, ctx::SSRContext)
    # Show wrapper: content span + optional fallback span
    # JS captures innerHTML from both, swaps between them on signal change.

    # Content wrapper
    style = node.initial_visible ? "" : " style=\"display:none\""
    if ctx.in_island
        hk = next_hydration_key!(ctx)
        print(io, "<span data-hk=\"", hk, "\" data-show=\"true\"", style, ">")
    else
        print(io, "<span data-show=\"true\"", style, ">")
    end
    if node.content !== nothing
        render_html!(io, node.content, ctx)
    end
    print(io, "</span>")

    # Fallback wrapper (only if fallback provided)
    if node.fallback !== nothing
        fb_style = node.initial_visible ? " style=\"display:none\"" : ""
        if ctx.in_island
            fb_hk = next_hydration_key!(ctx)
            print(
                io,
                "<span data-hk=\"",
                fb_hk,
                "\" data-show-fallback=\"true\"",
                fb_style,
                ">",
            )
        else
            print(io, "<span data-show-fallback=\"true\"", fb_style, ">")
        end
        render_html!(io, node.fallback, ctx)
        print(io, "</span>")
    end
end

function render_html!(io::IO, node::IslandVNode, ctx::SSRContext)
    # Render island with wrapper element for hydration
    # The therapy-island element marks the hydration boundary
    name = lowercase(string(node.name))
    print(io, "<therapy-island data-component=\"", name, "\"")

    def = get_island(node.name)
    if node.hydrate !== :idle || (def !== nothing && def.hydrate !== node.hydrate)
        print(io, " data-hydrate=\"", string(node.hydrate), "\"")
    end

    # Serialize props as data-props JSON attribute for hydration
    if !isempty(node.props)
        props_json = _props_to_json(node.props)
        print(io, " data-props=\"", escape_html(props_json), "\"")
    end

    print(io, ">")

    # IMPORTANT: Reset hydration key counter for island content
    # This ensures island-internal hk values match between:
    # 1. compile_island() which analyzes the registered component in isolation
    # 2. Page rendering where the island appears at any position
    # Save the current hk & island state, reset to 0 & in_island=true, then restore
    saved_hk = ctx.hydration_key
    saved_in_island = ctx.in_island
    ctx.hydration_key = 0
    ctx.in_island = true
    try
        render_html!(io, node.content, ctx)
    finally
        ctx.hydration_key = saved_hk
        ctx.in_island = saved_in_island
    end

    print(io, "</therapy-island>")
end

function render_html!(io::IO, slot::ChildrenSlot, ctx::SSRContext)
    # Render children slot content wrapped in <therapy-children> element.
    # During hydration, the parent island's cursor skips past this element.
    # Slotted SSR children do not consume parent island hydration keys; nested
    # islands inside re-enable `in_island` and maintain their own hk namespace.
    print(io, "<therapy-children>")
    if slot.content !== nothing
        saved_hk = ctx.hydration_key
        saved_in_island = ctx.in_island
        ctx.in_island = false
        try
            render_html!(io, slot.content, ctx)
        finally
            ctx.hydration_key = saved_hk
            ctx.in_island = saved_in_island
        end
    end
    print(io, "</therapy-children>")
end

function render_html!(io::IO, node::IslandDef, ctx::SSRContext)
    # If an IslandDef is rendered directly, call it first to get IslandVNode
    render_html!(io, Base.invokelatest(node), ctx)
end

function render_html!(io::IO, node::AbstractString, ctx::SSRContext)
    # Don't escape content inside script/style tags (raw text elements)
    if ctx.in_raw_text_element
        print(io, node)
    else
        # Escape HTML entities
        print(io, escape_html(node))
    end
end

function render_html!(io::IO, node::RawHtml, ctx::SSRContext)
    # Raw HTML - no escaping (use carefully!)
    print(io, node.content)
end

function render_html!(io::IO, node::Number, ctx::SSRContext)
    print(io, node)
end

function render_html!(io::IO, node::Bool, ctx::SSRContext)
    # Don't render booleans (like React)
end

function render_html!(io::IO, node::Nothing, ctx::SSRContext)
    # Don't render nothing
end

function render_html!(io::IO, node::Function, ctx::SSRContext)
    # Call function (e.g., signal getter or hot-reloaded component) safely across world ages
    result = Base.invokelatest(node)
    render_html!(io, result, ctx)
end

function render_html!(io::IO, node::SignalGetter, ctx::SSRContext)
    # Call signal getter safely across world ages and render its value
    result = Base.invokelatest(node)
    render_html!(io, result, ctx)
end

function render_html!(io::IO, node::MemoAnalysisGetter, ctx::SSRContext)
    # Call memo getter safely across world ages and render its cached value
    result = Base.invokelatest(node)
    render_html!(io, result, ctx)
end

function render_html!(io::IO, node::MemoGetter, ctx::SSRContext)
    # Call runtime memo getter safely across world ages and render its cached value
    result = Base.invokelatest(node)
    render_html!(io, result, ctx)
end

function render_html!(io::IO, node::SignalSetter, ctx::SSRContext)
    # Setters shouldn't be rendered as content, but handle gracefully
    # This shouldn't normally happen in well-formed templates
end

function render_html!(io::IO, node::Vector, ctx::SSRContext)
    for child in node
        render_html!(io, child, ctx)
    end
end

function render_html!(io::IO, node::ForNode, ctx::SSRContext)
    # Get the items (could be a signal/memo getter, function, or a vector)
    items = if node.items isa Function ||
            node.items isa SignalGetter ||
            node.items isa MemoAnalysisGetter ||
            node.items isa MemoGetter
        Base.invokelatest(node.items)
    else
        node.items
    end

    # ForNode items don't get data-hk attributes — they're managed by therapyFor runtime
    was_in_for = ctx.in_for_node
    ctx.in_for_node = true

    # Render each item (use invokelatest to handle world age from @island macro)
    for (index, item) in enumerate(items)
        # Try to call with (item, index), fall back to just (item) on arity MethodError only
        rendered = try
            Base.invokelatest(node.render, item, index)
        catch e
            (e isa MethodError && e.f === node.render) || rethrow(e)
            Base.invokelatest(node.render, item)
        end
        render_html!(io, rendered, ctx)
    end

    ctx.in_for_node = was_in_for
end

function render_html!(io::IO, node::SuspenseNode, ctx::SSRContext)
    # Render a Suspense boundary
    # During SSR, we render either the fallback (if loading) or children (if ready)
    if ctx.in_island
        hk = next_hydration_key!(ctx)
        print(io, "<span data-hk=\"", hk, "\" data-suspense=\"true\">")
    else
        print(io, "<span data-suspense=\"true\">")
    end

    if node.initial_loading
        # Render fallback content while loading
        if node.fallback !== nothing
            fallback_content = node.fallback isa Function ? Base.invokelatest(node.fallback) : node.fallback
            render_html!(io, fallback_content, ctx)
        end
    else
        # Render children when ready
        if node.children !== nothing
            render_html!(io, node.children, ctx)
        end
    end

    print(io, "</span>")
end

function render_html!(io::IO, node::ErrorBoundaryNode, ctx::SSRContext)
    # Render an ErrorBoundary
    # During SSR, we render either the children (if no error) or fallback (if error)
    if ctx.in_island
        hk = next_hydration_key!(ctx)
        print(io, "<span data-hk=\"", hk, "\" data-error-boundary=\"true\"")
    else
        print(io, "<span data-error-boundary=\"true\"")
    end

    if node.error !== nothing
        # Add error info as data attribute for debugging
        print(io, " data-error=\"", escape_html(string(typeof(node.error))), "\"")
    end
    print(io, ">")

    if node.error !== nothing
        # Render fallback with error info
        if node.fallback !== nothing
            # Create a no-op reset function for SSR (real reset happens on client)
            reset_fn = () -> nothing
            fallback_content = if node.fallback isa Function
                # Fallback expects (error, reset) arguments; narrow catch to arity MethodError
                try
                    Base.invokelatest(node.fallback, node.error, reset_fn)
                catch e
                    (e isa MethodError && e.f === node.fallback) || rethrow(e)
                    # Fallback might only take error, try that
                    try
                        Base.invokelatest(node.fallback, node.error)
                    catch e2
                        (e2 isa MethodError && e2.f === node.fallback) || rethrow(e2)
                        # Last resort: return text representation
                        "Error: $(node.error)"
                    end
                end
            else
                node.fallback
            end
            render_html!(io, fallback_content, ctx)
        else
            # No fallback, render generic error message
            print(
                io,
                "<div class=\"error\">Error: ",
                escape_html(string(node.error)),
                "</div>",
            )
        end
    else
        # Render children when no error
        if node.children !== nothing
            render_html!(io, node.children, ctx)
        end
    end

    print(io, "</span>")
end

function render_html!(io::IO, node::OutletNode, ctx::SSRContext)
    # Render an Outlet placeholder
    # The Outlet is resolved to child content by the router's render_with_layouts function
    # By the time we get here, the OutletNode should have been resolved to actual content
    content = render_outlet(node)
    hk_attr = if ctx.in_island
        " data-hk=\"$(next_hydration_key!(ctx))\""
    else
        ""
    end

    if content !== nothing
        # Wrap in a span with data-outlet marker for client-side navigation
        print(io, "<span", hk_attr, " data-outlet=\"true\">")
        render_html!(io, content, ctx)
        print(io, "</span>")
    else
        # Render empty outlet placeholder
        print(io, "<span", hk_attr, " data-outlet=\"empty\"></span>")
    end
end

"""
Render props as HTML attributes.

Event handler normalization:
- :on_click with String value → renders as onclick="value" (SSR pattern)
- :on_click with Function/closure → skipped (islands compile to JS)
- :onclick (raw) → renders as onclick="value" (legacy, deprecated)

This allows unified syntax: always use :on_click => "action()" or :on_click => () -> julia_code()
"""
function render_props!(io::IO, props::Dict{Symbol, Any}, ctx::SSRContext)
    for (key, value) in props
        if value isa SecretValue || value isa Base.SecretBuffer
            label = value isa SecretValue ? " `$(value.name)`" : ""
            throw(SecretLeakError(
                "Refused to render server-only secret$(label) into HTML attribute `$(key)`. " *
                "Never pass secrets into DOM attributes or client props."
            ))
        end
        key_str = string(key)

        # Handle event handlers with unified :on_click syntax
        if startswith(key_str, "on_")
            if value isa AbstractString
                # String handler: :on_click => "jsFunc()" → onclick="jsFunc()"
                # Convert on_click to onclick (remove underscore)
                html_event = replace(key_str, "_" => "") # on_click → onclick
                print(io, " ", html_event, "=\"", escape_html(value), "\"")
            end
            # Skip closures/functions - islands compile these to JS
            continue
        end

        # Handle special cases
        if key == :class
            cls_val = if value isa Function ||
                    value isa SignalGetter ||
                    value isa MemoAnalysisGetter ||
                    value isa MemoGetter
                Base.invokelatest(value)
            else
                value
            end
            print(io, " class=\"", escape_html(string(cls_val)), "\"")
        elseif key == :style && value isa Dict
            print(io, " style=\"", render_style(value), "\"")
        elseif key == :dangerously_set_inner_html
            # Skip, handled in children
            continue
        elseif key in BOOLEAN_ATTRIBUTES
            bval = if value isa Function ||
                    value isa SignalGetter ||
                    value isa MemoAnalysisGetter ||
                    value isa MemoGetter
                Base.invokelatest(value)
            else
                value
            end
            if bval === true
                print(io, " ", string(key))
            end
        elseif value !== nothing && value !== false
            attr_name = replace(string(key), "_" => "-")
            if value isa Function ||
                    value isa SignalGetter ||
                    value isa MemoAnalysisGetter ||
                    value isa MemoGetter
                # Call signal/memo getters to render their current value
                print(io, " ", attr_name, "=\"", escape_html(string(Base.invokelatest(value))), "\"")
            else
                print(io, " ", attr_name, "=\"", escape_html(string(value)), "\"")
            end
        end
    end
end

"""
Render a style dict to CSS string.
"""
function render_style(style::Dict)::String
    parts = String[]
    for (key, value) in style
        # Convert camelCase to kebab-case
        css_key = replace(string(key), r"([A-Z])" => s"-\1")
        css_key = lowercase(css_key)
        push!(parts, "$css_key: $value")
    end
    return escape_html(join(parts, "; "))
end

"""
Simple JSON serialization for island props (no external dependency).
Handles: String, Number, Bool, Nothing, Vector, Dict.
"""
function _props_to_json(props::Dict{Symbol, Any})::String
    io = IOBuffer()
    _json_value(io, props)
    return String(take!(io))
end

function _json_value(io::IO, d::Dict)
    print(io, "{")
    # Sort keys alphabetically for deterministic prop ordering.
    # JS accesses props by index matching compile-time alphabetical order.
    sorted_keys = sort(collect(keys(d)), by = string)
    first = true
    for k in sorted_keys
        first || print(io, ",")
        first = false
        _json_value(io, string(k))
        print(io, ":")
        _json_value(io, d[k])
    end
    print(io, "}")
end

function _json_value(io::IO, v::AbstractVector)
    print(io, "[")
    for (i, x) in enumerate(v)
        i > 1 && print(io, ",")
        _json_value(io, x)
    end
    print(io, "]")
end

function _json_value(io::IO, s::Union{SecretValue, Base.SecretBuffer})
    label = s isa SecretValue ? " `$(s.name)`" : ""
    throw(SecretLeakError(
        "Refused to serialize server-only secret$(label) into `@island` hydration props. " *
        "Secrets must never cross from the server into browser WebAssembly or JavaScript."
    ))
end

function _json_value(io::IO, s::AbstractString)
    print(io, "\"")
    for c in s
        if c == '"'
            print(io, "\\\"")
        elseif c == '\\'
            print(io, "\\\\")
        elseif c == '\b'
            print(io, "\\b")
        elseif c == '\f'
            print(io, "\\f")
        elseif c == '\n'
            print(io, "\\n")
        elseif c == '\r'
            print(io, "\\r")
        elseif c == '\t'
            print(io, "\\t")
        elseif c == '\u2028'
            print(io, "\\u2028")
        elseif c == '\u2029'
            print(io, "\\u2029")
        elseif codepoint(c) < 0x20
            print(io, "\\u", lowercase(string(UInt32(codepoint(c)); base = 16, pad = 4)))
        else
            print(io, c)
        end
    end
    print(io, "\"")
end

function _json_value(io::IO, nt::NamedTuple)
    print(io, "{")
    ks = keys(nt)
    for (i, k) in enumerate(ks)
        i > 1 && print(io, ",")
        _json_value(io, string(k))
        print(io, ":")
        _json_value(io, nt[k])
    end
    print(io, "}")
end

_json_value(io::IO, n::AbstractFloat) = isfinite(n) ? print(io, n) : print(io, "null")
_json_value(io::IO, n::Number) = print(io, n)
_json_value(io::IO, b::Bool) = print(io, b ? "true" : "false")
_json_value(io::IO, ::Nothing) = print(io, "null")
_json_value(io::IO, s::Symbol) = _json_value(io, string(s))

"""
Escape HTML entities.
"""
function escape_html(s::AbstractString)::String
    s = replace(s, "&" => "&amp;")
    s = replace(s, "<" => "&lt;")
    s = replace(s, ">" => "&gt;")
    s = replace(s, "\"" => "&quot;")
    s = replace(s, "'" => "&#39;")
    return s
end

"""
    render_page(node; title="Therapy App", wasm_url=nothing, head_extra="") -> String

Render a complete HTML document with the Therapy.jl runtime.

# Arguments
- `node`: The root VNode or component to render
- `title`: Page title (default: "Therapy App")
- `wasm_url`: URL to the Wasm module (optional, enables client-side reactivity)
- `head_extra`: Extra HTML to include in <head>

# Examples
```julia
html = render_page(
    MyApp(),
    title="My App",
    wasm_url="/app.wasm"
)
```
"""
function render_page(
    node;
    title::String = "Therapy App",
    wasm_url::Union{String, Nothing} = nothing,
    head_extra::String = "",
)
    body_content = render_to_string(node)

    runtime_js = get_runtime_js()
    wasm_script = ""
    script_block = isempty(runtime_js) ? "" : "<script>\n$(runtime_js)\n</script>\n"

    return """
    <!DOCTYPE html>
    <html lang="en">
    <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>$(escape_html(title))</title>
        $(head_extra)
    </head>
    <body>
        $(body_content)
        $(script_block)$(wasm_script)
    </body>
    </html>
    """
end

"""
Get the Therapy.jl runtime JavaScript code.

Deprecated: the old TherapyRuntime class (Runtime/JS/runtime.js) is removed.
Islands now use auto-generated WASM glue (__tw) with externref DOM imports.
This function is kept for API compatibility but returns empty string.
"""
function get_runtime_js()::String
    return ""
end
