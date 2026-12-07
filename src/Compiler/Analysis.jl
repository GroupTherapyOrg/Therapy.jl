# Analysis.jl - Analyze components to extract reactive structure
#
# This module runs a component and tracks:
# - Signals created (state)
# - Event handlers defined
# - DOM structure with signal bindings

# Helper to check if something is a signal getter (Function or SignalGetter struct)
is_signal_getter(x) = x isa Function || x isa SignalGetter
# Helper to check if something is a signal setter (Function or SignalSetter struct)
is_signal_setter(x) = x isa Function || x isa SignalSetter
# Helper to check if something is callable (for event handlers)
is_handler(x) = x isa Function

"""
Represents a signal discovered during component analysis.
"""
struct AnalyzedSignal
    id::UInt64
    name::Symbol
    initial_value::Any
    type::Type
    shared_name::Union{String, Nothing} # non-nothing = shared across islands
end

"""
Represents extracted IR from an event handler closure.
Used for direct compilation instead of tracing.
"""
struct HandlerIR
    closure::Function                   # The original closure
    ir::Core.CodeInfo                   # Typed IR from code_typed
    return_type::Type                   # Return type from code_typed
    captured_getters::Dict{Int, UInt64} # field_idx -> signal_id for getters
    captured_setters::Dict{Int, UInt64} # field_idx -> signal_id for setters
end

"""
Represents an event handler discovered during component analysis.
"""
struct AnalyzedHandler
    id::Int
    event::Symbol         # :on_click, :on_input, etc.
    target_hk::Int        # Hydration key of the element
    handler::Function     # The actual handler function
    handler_ir::HandlerIR # Fail-closed typed IR for canonical WT compilation
end

"""
Represents a DOM binding where a signal value is displayed.
"""
struct AnalyzedBinding
    signal_id::UInt64
    target_hk::Int                    # Hydration key of the element to update
    attribute::Union{Symbol, Nothing} # nothing for text content, :class, :value, etc.
end

"""
Represents a two-way input binding.
The input's value is bound to a signal, and changes update the signal.
"""
struct AnalyzedInputBinding
    signal_id::UInt64  # The signal bound to this input
    target_hk::Int     # Hydration key of the input element
    handler_id::Int    # ID of the generated handler
    input_type::Symbol # :text, :number, :checkbox, etc.
end

"""
Represents a Show conditional rendering node.
"""
struct AnalyzedShow
    signal_id::UInt64      # The signal that controls visibility (primary dep for tracking)
    target_hk::Int         # Hydration key of the Show content wrapper
    initial_visible::Bool  # Initial visibility state
    content_hk_start::Int  # First hk inside Show content (inclusive)
    content_hk_end::Int    # Last hk inside Show content (inclusive)
    fallback_hk::Int       # Hydration key of fallback wrapper (0 = no fallback)
    condition_fn::Any      # Closure condition (nothing = bare signal, Function = closure)
    memo_deps::Vector{Int} # Memo indices that the condition depends on
end

# Backward-compatible constructors
AnalyzedShow(
    signal_id,
    target_hk,
    initial_visible,
    content_hk_start,
    content_hk_end,
    fallback_hk,
) = AnalyzedShow(
    signal_id,
    target_hk,
    initial_visible,
    content_hk_start,
    content_hk_end,
    fallback_hk,
    nothing,
    Int[],
)

AnalyzedShow(
    signal_id,
    target_hk,
    initial_visible,
    content_hk_start,
    content_hk_end,
    fallback_hk,
    condition_fn,
) = AnalyzedShow(
    signal_id,
    target_hk,
    initial_visible,
    content_hk_start,
    content_hk_end,
    fallback_hk,
    condition_fn,
    Int[],
)

"""
Represents a theme binding where a signal controls dark/light mode.
When the signal is 1, dark mode is enabled; when 0, light mode.
"""
struct AnalyzedThemeBinding
    signal_id::UInt64 # The signal that controls the theme
end

"""
Represents a reactive effect discovered during component analysis.
Compiled to a JS function that runs after signal changes.
"""
struct AnalyzedEffect
    id::Int
    fn::Function
    signal_deps::Vector{UInt64} # Signal IDs this effect directly reads
    memo_deps::Vector{Int}      # Memo indices this effect reads
end

"""
Represents a memo (derived computation) discovered during component analysis.
Compiled to a JS function that recomputes when dependencies change.
"""
struct AnalyzedMemo
    idx::Int # 0-based index (memo_0, memo_1, ...)
    fn::Function
    dependencies::Vector{UInt64} # Signal IDs this memo reads
    initial_value::Any
end

"""
Represents a For() list rendering node in an @island.
When items signal/memo changes, the For container re-renders its children.
"""
struct AnalyzedFor
    id::Int
    target_hk::Int                   # Hydration key of the For container (parent element)
    items_type::Symbol               # :signal, :memo, or :static
    signal_id::UInt64                # Signal ID (if items_type == :signal), 0 otherwise
    memo_idx::Int                    # Memo index (if items_type == :memo), -1 otherwise
    render_fn::Function              # The render function (item[, index] -> VNode)
    key_fn::Union{Function, Nothing} # Optional key extraction function
end

AnalyzedFor(id, target_hk, items_type, signal_id, memo_idx, render_fn) = AnalyzedFor(
    id,
    target_hk,
    items_type,
    signal_id,
    memo_idx,
    render_fn,
    nothing,
)

"""
Represents a DOM binding where a memo value is displayed.
"""
struct AnalyzedMemoBinding
    memo_idx::Int                     # Index of the memo
    target_hk::Int                    # Hydration key of the element
    attribute::Union{Symbol, Nothing} # nothing for text content
end

"""
Represents a boolean signal-to-attribute binding (BindBool).
When the signal changes, the attribute is updated to off_value or on_value.
"""
struct AnalyzedBoolBinding
    signal_id::UInt64 # The signal that controls the attribute
    target_hk::Int    # Hydration key of the element
    attribute::Symbol # :data_state, :aria_pressed, :aria_checked, etc.
    off_value::String # Value when signal is 0/false
    on_value::String  # Value when signal is non-zero/true
end

"""
Represents a modal behavior binding (BindModal).
When the signal changes, modal lifecycle is managed: scroll lock, focus trap, dismiss.
"""
struct AnalyzedModalBinding
    signal_id::UInt64 # The signal that controls modal open/close
    target_hk::Int    # Hydration key of the element (island root)
    mode::Int32       # 0=dialog (Escape+outside), 1=alert_dialog (no dismiss)
end

"""
Result of analyzing a component.
"""
struct ComponentAnalysis
    signals::Vector{AnalyzedSignal}
    handlers::Vector{AnalyzedHandler}
    bindings::Vector{AnalyzedBinding}
    input_bindings::Vector{AnalyzedInputBinding}
    show_nodes::Vector{AnalyzedShow}
    theme_bindings::Vector{AnalyzedThemeBinding} # Theme (dark mode) bindings
    bool_bindings::Vector{AnalyzedBoolBinding} # Boolean attribute bindings (BindBool)
    modal_bindings::Vector{AnalyzedModalBinding} # Modal behavior bindings (BindModal)
    effects::Vector{AnalyzedEffect} # Reactive effects (create_effect)
    mount_effects::Vector{NamedTuple{(:id, :fn), Tuple{Int, Function}}} # on_mount callbacks
    memos::Vector{AnalyzedMemo} # Derived computations (create_memo)
    memo_bindings::Vector{AnalyzedMemoBinding} # DOM bindings for memo values
    for_nodes::Vector{AnalyzedFor} # For() list rendering nodes
    vnode::Any
    html::String
    # Maps for direct compilation
    getter_map::Dict{Any, UInt64}   # signal getter -> signal_id
    setter_map::Dict{Any, UInt64}   # signal setter -> signal_id
    memo_getter_map::Dict{Any, Int} # memo getter -> memo_idx
    cleanups::Vector{NamedTuple{(:id, :fn), Tuple{Int, Function}}} # on_cleanup callbacks
end

ComponentAnalysis(
    signals,
    handlers,
    bindings,
    input_bindings,
    show_nodes,
    theme_bindings,
    bool_bindings,
    modal_bindings,
    effects,
    mount_effects,
    memos,
    memo_bindings,
    for_nodes,
    vnode,
    html,
    getter_map,
    setter_map,
    memo_getter_map,
) = ComponentAnalysis(
    signals,
    handlers,
    bindings,
    input_bindings,
    show_nodes,
    theme_bindings,
    bool_bindings,
    modal_bindings,
    effects,
    mount_effects,
    memos,
    memo_bindings,
    for_nodes,
    vnode,
    html,
    getter_map,
    setter_map,
    memo_getter_map,
    NamedTuple{(:id, :fn), Tuple{Int, Function}}[],
)

ComponentAnalysis() = ComponentAnalysis(
    AnalyzedSignal[],
    AnalyzedHandler[],
    AnalyzedBinding[],
    AnalyzedInputBinding[],
    AnalyzedShow[],
    AnalyzedThemeBinding[],
    AnalyzedBoolBinding[],
    AnalyzedModalBinding[],
    AnalyzedEffect[],
    NamedTuple{(:id, :fn), Tuple{Int, Function}}[],
    AnalyzedMemo[],
    AnalyzedMemoBinding[],
    AnalyzedFor[],
    nothing,
    "",
    Dict{Any, UInt64}(),
    Dict{Any, UInt64}(),
    Dict{Any, Int}(),
    NamedTuple{(:id, :fn), Tuple{Int, Function}}[],
)

"""
    analyze_component(component_fn::Function) -> ComponentAnalysis

Analyze a component to extract its reactive structure.

This runs the component once to discover:
- What signals it creates
- What event handlers it defines
- How signals bind to the DOM
"""
function analyze_component(component_fn::Function; kwargs...)
    # Enable signal tracking mode
    enable_signal_analysis!()

    local vnode
    local raw_signals
    local getter_map
    local raw_effects
    local raw_mounts
    local raw_cleanups
    local raw_memos
    local memo_getter_map

    try
        # Run with the explicitly supplied specialization, or declared defaults.
        vnode = isempty(kwargs) ? Base.invokelatest(component_fn) : Base.invokelatest(component_fn; kwargs...)

        # Capture cleanup callbacks before disable_signal_analysis! clears the stack.
        raw_cleanups = _analysis_cleanups()

        # Get the signals, effects, mounts, and memos that were created
        raw_signals,
            getter_map,
            raw_effects,
            raw_mounts,
            raw_memos,
            memo_getter_map = disable_signal_analysis!()
    catch e
        disable_signal_analysis!()
        rethrow(e)
    end

    # Convert raw signals to AnalyzedSignal
    signals = AnalyzedSignal[]
    for s in raw_signals
        push!(
            signals,
            AnalyzedSignal(
                s.id,
                Symbol("signal_", s.id),
                s.initial,
                s.type,
                nothing, # local signal (not shared)
            ),
        )
    end

    # Convert raw effects to AnalyzedEffect
    effects = AnalyzedEffect[]
    for e in raw_effects
        push!(effects, AnalyzedEffect(e.id, e.fn, e.signal_deps, e.memo_deps))
    end

    # Convert raw memos to AnalyzedMemo
    memos = AnalyzedMemo[]
    for m in raw_memos
        push!(memos, AnalyzedMemo(m.idx, m.fn, m.dependencies, m.initial_value))
    end

    # Build setter map for input binding detection
    setter_map = Dict{Any, UInt64}()
    for s in raw_signals
        setter_map[s.setter] = s.id
    end

    # Pre-register MODULE-LEVEL setters that appear as direct `:on_input
    # => set_<name>` bindings in the VNode tree. This is the WRITE-side
    # analog of the existing READ-side shared-signal story: the
    # closure-capture pass at line 270+ recognises getters captured
    # from a module-scope `const _n_signal = create_signal(…)` and
    # emits cross-island imports. Setters work the same way in
    # principle — `window.__therapy.set("n", v)` is the broadcast
    # primitive, and the input_binding emitter at Compile.jl:1295
    # already fires it when `shared_name !== nothing`. What's missing
    # is that `setter_map` is only seeded from `raw_signals` (signals
    # created inside THIS island's analysis context), so a
    # module-level setter bound directly into `:on_input` falls off
    # the two-way-binding path and into the regular-handler branch,
    # which then can't push a `SignalSetter` into the Vector typed
    # `Function` — ProcessExited.
    #
    # The pre-walk below seeds setter_map with these. The signal
    # itself is added to `signals` with the correct field-name-derived
    # shared_name by the closure pass as long as the writing island
    # also captures the getter in SOME closure (a dummy
    # `create_effect(() -> n())` is the minimal shim the extractor
    # emits). The result matches the canonical islands-architecture
    # pattern every framework uses: shared module + pub/sub on the
    # reactive primitive + bundler/runtime deduplication (Astro /
    # nanostores / Solid / Svelte-5). Here `window.__therapy` is the
    # bundler-less dedup, keyed by shared_name.
    _preregister_module_setters!(vnode, setter_map)

    # Walk the VNode tree to find event handlers and signal bindings
    raw_handlers = Tuple{Int, Symbol, Int, Function}[] # (id, event, hk, handler)
    bindings = AnalyzedBinding[]
    memo_bindings = AnalyzedMemoBinding[]
    input_bindings = AnalyzedInputBinding[]
    show_nodes = AnalyzedShow[]
    theme_bindings = AnalyzedThemeBinding[]
    bool_bindings = AnalyzedBoolBinding[]
    modal_bindings = AnalyzedModalBinding[]
    for_nodes = AnalyzedFor[]
    hk_counter = Ref(0)
    handler_counter = Ref(0)
    for_counter = Ref(0)

    analyze_vnode!(
        vnode,
        raw_handlers,
        bindings,
        memo_bindings,
        input_bindings,
        show_nodes,
        theme_bindings,
        bool_bindings,
        modal_bindings,
        getter_map,
        setter_map,
        memo_getter_map,
        hk_counter,
        handler_counter,
        for_nodes,
        for_counter;
        memos = memos,
    )

    # ─── Detect external (module-level) signals captured by closures ───
    # Module-level signals are created OUTSIDE analysis mode (at file scope).
    # Scan closures to discover external (module-level) signals.
    # External signals compile to shared imports for cross-island sync.
    external_seen = Set{UInt64}()
    all_closures = Function[fn for (_, _, _, fn) in raw_handlers]
    append!(all_closures, [e.fn for e in effects])
    append!(all_closures, [m.fn for m in memos])

    for closure in all_closures
        ct = typeof(closure)
        for fname in fieldnames(ct)
            val = getfield(closure, fname)
            if val isa SignalGetter && !haskey(getter_map, val)
                sig_id = val.signal.id
                if !(sig_id in external_seen)
                    push!(external_seen, sig_id)
                    shared_name = string(fname)
                    # Read value NOW before any handler execution
                    push!(
                        signals,
                        AnalyzedSignal(
                            sig_id,
                            fname,
                            val.signal.value,
                            typeof(val.signal.value),
                            shared_name,
                        ),
                    )
                    getter_map[val] = sig_id
                end
            elseif val isa SignalSetter && !haskey(setter_map, val)
                sig_id = val.signal.id
                setter_map[val] = sig_id
            end
        end
    end

    # Process each handler: extract IR for direct WASM compilation
    handlers = AnalyzedHandler[]
    for (h_id, h_event, h_hk, h_fn) in raw_handlers
        handler_ir = extract_handler_ir(h_fn, getter_map, setter_map)
        push!(handlers, AnalyzedHandler(h_id, h_event, h_hk, h_fn, handler_ir))
    end

    # Generate HTML with hydration keys
    html = render_to_string(vnode)

    # Mount effects and cleanups
    mount_effects = raw_mounts
    cleanups = NamedTuple{(:id, :fn), Tuple{Int, Function}}[
        (id = Int(c.id), fn = c.fn)
        for c in raw_cleanups
    ]

    return ComponentAnalysis(
        signals,
        handlers,
        bindings,
        input_bindings,
        show_nodes,
        theme_bindings,
        bool_bindings,
        modal_bindings,
        effects,
        mount_effects,
        memos,
        memo_bindings,
        for_nodes,
        vnode,
        html,
        getter_map,
        setter_map,
        memo_getter_map,
        cleanups,
    )
end

"""
Recursively analyze a VNode tree.
"""
function analyze_vnode!(
    node::VNode,
    handlers,
    bindings,
    memo_bindings,
    input_bindings,
    show_nodes,
    theme_bindings,
    bool_bindings,
    modal_bindings,
    getter_map,
    setter_map,
    memo_getter_map,
    hk_counter,
    handler_counter,
    for_nodes,
    for_counter;
    memos = nothing,
)
    hk_counter[] += 1
    hk = hk_counter[]

    # Track if this is a form control element with a value binding.
    # Resolve :type BEFORE iterating unordered Dict node.props so :on_input/:on_change
    # always see the true input_type regardless of hash order.
    is_input = node.tag in (:input, :textarea, :select)
    value_signal_id = nothing
    raw_input_type = get(node.props, :type, nothing)
    input_type = if node.tag == :select
        :select
    elseif raw_input_type isa AbstractString
        Symbol(raw_input_type)
    else
        :text
    end

    # Check props for event handlers and signal bindings
    for (key, value) in node.props
        key_str = string(key)

        if startswith(key_str, "on_")
            # Event handler - store as tuple for later tracing
            # Check Function OR callable structs (SignalSetter, SignalGetter)
            if value isa Function || is_signal_setter(value) || is_signal_getter(value)
                # Check if this is a direct setter (for input binding)
                setter_signal_id = get(setter_map, value, nothing)
                if is_input && (key == :on_input || key == :on_change) && setter_signal_id !== nothing
                    # This is a two-way input binding with direct setter
                    value_signal_id = setter_signal_id
                    handler_counter[] += 1
                    push!(
                        input_bindings,
                        AnalyzedInputBinding(
                            setter_signal_id,
                            hk,
                            handler_counter[],
                            input_type,
                        ),
                    )
                else
                    # Regular event handler
                    handler_counter[] += 1
                    push!(handlers, (handler_counter[], key, hk, value))
                end
            end
        elseif value isa BindBool
            # Boolean signal-to-attribute binding
            signal_id = get(getter_map, value.getter, nothing)
            if signal_id !== nothing
                push!(
                    bool_bindings,
                    AnalyzedBoolBinding(
                        signal_id,
                        hk,
                        key,
                        value.off_value,
                        value.on_value,
                    ),
                )
            end
        elseif value isa BindModal
            # Modal behavior binding (scroll lock, focus trap, dismiss)
            signal_id = get(getter_map, value.getter, nothing)
            if signal_id !== nothing
                push!(modal_bindings, AnalyzedModalBinding(signal_id, hk, value.mode))
            end
        elseif key == :dark_mode && is_signal_getter(value)
            # Theme binding - signal controls dark/light mode
            signal_id = get(getter_map, value, nothing)
            if signal_id !== nothing
                # Only add if not already present
                if !any(tb -> tb.signal_id == signal_id, theme_bindings)
                    push!(theme_bindings, AnalyzedThemeBinding(signal_id))
                end
            end
        elseif value isa MemoAnalysisGetter
            memo_idx = get(memo_getter_map, value, nothing)
            if memo_idx !== nothing
                push!(memo_bindings, AnalyzedMemoBinding(memo_idx, hk, key))
            end
        elseif is_signal_getter(value)
            # Check if it's a signal getter (use local getter_map, not global)
            signal_id = get(getter_map, value, nothing)
            if signal_id !== nothing
                push!(bindings, AnalyzedBinding(signal_id, hk, key))
                # Track value binding for input elements
                if is_input && key == :value
                    value_signal_id = signal_id
                end
            elseif value isa Function && memos !== nothing && key !== :dangerously_set_inner_html
                # Reactive prop closure (e.g. `:class => () -> active() == "a" ? "..." : "..."`)
                primary_sig_id, dep_memos = _find_closure_signal_deps(
                    value,
                    getter_map,
                    memo_getter_map,
                )
                has_ext_sig = false
                if primary_sig_id === nothing && isempty(dep_memos)
                    for fname in fieldnames(typeof(value))
                        fv = getfield(value, fname)
                        if fv isa SignalGetter
                            has_ext_sig = true
                            break
                        end
                    end
                end
                if primary_sig_id !== nothing || !isempty(dep_memos) || has_ext_sig
                    new_idx = isempty(memos) ? 0 : maximum(m.idx for m in memos) + 1
                    init_val = try
                        Base.invokelatest(value)
                    catch
                        nothing
                    end
                    dep_sigs = primary_sig_id !== nothing ? UInt64[primary_sig_id] : UInt64[]
                    push!(memos, AnalyzedMemo(new_idx, value, dep_sigs, init_val))
                    push!(memo_bindings, AnalyzedMemoBinding(new_idx, hk, key))
                end
            end
        end
    end

    # Check children for signal bindings and nested nodes
    has_siblings = length(node.children) > 1
    for child in node.children
        if child isa VNode
            analyze_vnode!(
                child,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter;
                memos = memos,
            )
        elseif child isa ShowNode
            analyze_vnode!(
                child,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter;
                memos = memos,
            )
        elseif child isa Fragment
            analyze_vnode!(
                child,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter;
                memos = memos,
            )
        elseif child isa ForNode
            analyze_vnode!(
                child,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter,
                hk,
            )
        elseif child isa MemoAnalysisGetter
            # Memo bound to text content; matches SSR's dedicated <span> wrapper when siblings exist
            target_hk = if has_siblings
                hk_counter[] += 1
                hk_counter[]
            else
                hk
            end
            memo_idx = get(memo_getter_map, child, nothing)
            if memo_idx !== nothing
                push!(memo_bindings, AnalyzedMemoBinding(memo_idx, target_hk, nothing))
            end
        elseif is_signal_getter(child)
            # Signal bound to text content; matches SSR's dedicated <span> wrapper when siblings exist
            target_hk = if has_siblings && child isa SignalGetter
                hk_counter[] += 1
                hk_counter[]
            else
                hk
            end
            signal_id = get(getter_map, child, nothing)
            if signal_id !== nothing
                push!(bindings, AnalyzedBinding(signal_id, target_hk, nothing))
            end
        elseif child isa ComponentInstance
            rendered = render_component(child)
            if rendered isa VNode || rendered isa ShowNode || rendered isa Fragment
                analyze_vnode!(
                    rendered,
                    handlers,
                    bindings,
                    memo_bindings,
                    input_bindings,
                    show_nodes,
                    theme_bindings,
                    bool_bindings,
                    modal_bindings,
                    getter_map,
                    setter_map,
                    memo_getter_map,
                    hk_counter,
                    handler_counter,
                    for_nodes,
                    for_counter;
                    memos = memos,
                )
            end
        end
    end
end

function analyze_vnode!(
    node::ShowNode,
    handlers,
    bindings,
    memo_bindings,
    input_bindings,
    show_nodes,
    theme_bindings,
    bool_bindings,
    modal_bindings,
    getter_map,
    setter_map,
    memo_getter_map,
    hk_counter,
    handler_counter,
    for_nodes,
    for_counter;
    memos = nothing,
)
    # Show wrapper gets its own hydration key
    hk_counter[] += 1
    hk = hk_counter[]

    # Track hk range of content (for SolidJS-style DOM insertion/removal)
    content_hk_start = hk_counter[] + 1

    # Analyze the content inside the Show
    if node.content !== nothing
        if node.content isa VNode || node.content isa Fragment || node.content isa ShowNode
            analyze_vnode!(
                node.content,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter;
                memos = memos,
            )
        elseif node.content isa ForNode
            analyze_vnode!(
                node.content,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter,
                hk,
            )
        elseif node.content isa ComponentInstance
            rendered = render_component(node.content)
            if rendered isa VNode || rendered isa Fragment || rendered isa ShowNode
                analyze_vnode!(
                    rendered,
                    handlers,
                    bindings,
                    memo_bindings,
                    input_bindings,
                    show_nodes,
                    theme_bindings,
                    bool_bindings,
                    modal_bindings,
                    getter_map,
                    setter_map,
                    memo_getter_map,
                    hk_counter,
                    handler_counter,
                    for_nodes,
                    for_counter;
                    memos = memos,
                )
            end
        elseif node.content isa MemoAnalysisGetter
            memo_idx = get(memo_getter_map, node.content, nothing)
            if memo_idx !== nothing
                push!(memo_bindings, AnalyzedMemoBinding(memo_idx, hk, nothing))
            end
        elseif is_signal_getter(node.content)
            signal_id = get(getter_map, node.content, nothing)
            if signal_id !== nothing
                push!(bindings, AnalyzedBinding(signal_id, hk, nothing))
            end
        end
    end

    content_hk_end = hk_counter[]

    # Analyze fallback content (if provided)
    fallback_hk = 0
    if node.fallback !== nothing
        hk_counter[] += 1 # fallback wrapper span
        fallback_hk = hk_counter[]
        if node.fallback isa VNode || node.fallback isa Fragment || node.fallback isa ShowNode
            analyze_vnode!(
                node.fallback,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter;
                memos = memos,
            )
        elseif node.fallback isa ForNode
            analyze_vnode!(
                node.fallback,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter,
                fallback_hk,
            )
        elseif node.fallback isa ComponentInstance
            rendered = render_component(node.fallback)
            if rendered isa VNode || rendered isa Fragment || rendered isa ShowNode
                analyze_vnode!(
                    rendered,
                    handlers,
                    bindings,
                    memo_bindings,
                    input_bindings,
                    show_nodes,
                    theme_bindings,
                    bool_bindings,
                    modal_bindings,
                    getter_map,
                    setter_map,
                    memo_getter_map,
                    hk_counter,
                    handler_counter,
                    for_nodes,
                    for_counter;
                    memos = memos,
                )
            end
        elseif node.fallback isa MemoAnalysisGetter
            memo_idx = get(memo_getter_map, node.fallback, nothing)
            if memo_idx !== nothing
                push!(memo_bindings, AnalyzedMemoBinding(memo_idx, fallback_hk, nothing))
            end
        elseif is_signal_getter(node.fallback)
            signal_id = get(getter_map, node.fallback, nothing)
            if signal_id !== nothing
                push!(bindings, AnalyzedBinding(signal_id, fallback_hk, nothing))
            end
        end
    end

    # Check if the condition is a signal getter (simple case)
    signal_id = get(getter_map, node.condition, nothing)
    if signal_id !== nothing
        push!(
            show_nodes,
            AnalyzedShow(
                signal_id,
                hk,
                node.initial_visible,
                content_hk_start,
                content_hk_end,
                fallback_hk,
            ),
        )
    else
        # Closure condition (Leptos pattern): () -> visible_count() < total_count()
        # Extract signal dependencies from the closure for WASM compilation.
        # Walk ALL captured fields (including nested) to find signal/memo deps.
        if node.condition isa Function
            primary_sig_id, memo_deps = _find_closure_signal_deps(
                node.condition,
                getter_map,
                memo_getter_map,
            )
            # Create AnalyzedShow when we have a signal dep OR memo deps
            if primary_sig_id !== nothing || !isempty(memo_deps)
                # Use UInt64(0) as sentinel for "no direct signal dep" when only memo deps exist
                sig_id = primary_sig_id !== nothing ? primary_sig_id : UInt64(0)
                push!(
                    show_nodes,
                    AnalyzedShow(
                        sig_id,
                        hk,
                        node.initial_visible,
                        content_hk_start,
                        content_hk_end,
                        fallback_hk,
                        node.condition,
                        memo_deps,
                    ),
                )
            end
        end
    end
end

function analyze_vnode!(
    node::Fragment,
    handlers,
    bindings,
    memo_bindings,
    input_bindings,
    show_nodes,
    theme_bindings,
    bool_bindings,
    modal_bindings,
    getter_map,
    setter_map,
    memo_getter_map,
    hk_counter,
    handler_counter,
    for_nodes,
    for_counter;
    memos = nothing,
)
    for child in node.children
        if child isa VNode || child isa ShowNode || child isa Fragment
            analyze_vnode!(
                child,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter;
                memos = memos,
            )
        elseif child isa ForNode
            # ForNode in Fragment — no parent hk, use 0 as container
            analyze_vnode!(
                child,
                handlers,
                bindings,
                memo_bindings,
                input_bindings,
                show_nodes,
                theme_bindings,
                bool_bindings,
                modal_bindings,
                getter_map,
                setter_map,
                memo_getter_map,
                hk_counter,
                handler_counter,
                for_nodes,
                for_counter,
                0,
            )
        elseif child isa ComponentInstance
            rendered = render_component(child)
            if rendered isa VNode || rendered isa ShowNode || rendered isa Fragment
                analyze_vnode!(
                    rendered,
                    handlers,
                    bindings,
                    memo_bindings,
                    input_bindings,
                    show_nodes,
                    theme_bindings,
                    bool_bindings,
                    modal_bindings,
                    getter_map,
                    setter_map,
                    memo_getter_map,
                    hk_counter,
                    handler_counter,
                    for_nodes,
                    for_counter;
                    memos = memos,
                )
            end
        elseif child isa MemoAnalysisGetter
            hk_counter[] += 1
            memo_idx = get(memo_getter_map, child, nothing)
            if memo_idx !== nothing
                push!(memo_bindings, AnalyzedMemoBinding(memo_idx, hk_counter[], nothing))
            end
        elseif child isa SignalGetter
            hk_counter[] += 1
            signal_id = get(getter_map, child, nothing)
            if signal_id !== nothing
                push!(bindings, AnalyzedBinding(signal_id, hk_counter[], nothing))
            end
        end
    end
end

"""
Analyze a ForNode — detect items source and create AnalyzedFor.

ForNode items do NOT get hydration keys (data-hk) — they're managed by the
therapyFor runtime. The SSR renderer also skips hk for ForNode items.
This keeps analysis and SSR hk counters in sync regardless of item count.

All For nodes (static and dynamic) get an AnalyzedFor entry so the compiler
can generate render functions and updaters.
"""
function analyze_vnode!(
    node::ForNode,
    handlers,
    bindings,
    memo_bindings,
    input_bindings,
    show_nodes,
    theme_bindings,
    bool_bindings,
    modal_bindings,
    getter_map,
    setter_map,
    memo_getter_map,
    hk_counter,
    handler_counter,
    for_nodes,
    for_counter,
    parent_hk::Int,
)
    # Determine items source
    items_type = :static
    signal_id = UInt64(0)
    memo_idx = -1

    # Check if items is a signal getter
    sid = get(getter_map, node.items, nothing)
    if sid !== nothing
        items_type = :signal
        signal_id = sid
    end

    # Check if items is a memo getter
    if node.items isa MemoAnalysisGetter
        midx = get(memo_getter_map, node.items, nothing)
        if midx !== nothing
            items_type = :memo
            memo_idx = midx
        end
    end

    # Don't walk items — ForNode items don't have data-hk, so no hk advancement needed.
    # Event handlers inside For items use event delegation (not hk-based wiring).

    # Record AnalyzedFor for all For nodes (enables render function compilation)
    for_counter[] += 1
    push!(
        for_nodes,
        AnalyzedFor(
            for_counter[],
            parent_hk,
            items_type,
            signal_id,
            memo_idx,
            node.render,
            node.key,
        ),
    )
end

function analyze_vnode!(
    node,
    handlers,
    bindings,
    memo_bindings,
    input_bindings,
    show_nodes,
    theme_bindings,
    bool_bindings,
    modal_bindings,
    getter_map,
    setter_map,
    memo_getter_map,
    hk_counter,
    handler_counter,
    for_nodes,
    for_counter,
)
    # Primitive values, strings, etc. - nothing to analyze
end

"""
    _find_closure_signal_deps(fn, getter_map, memo_getter_map) -> (Union{UInt64, Nothing}, Vector{Int})

Walk ALL captured fields of a closure (including nested closures) to find
signal and memo dependencies. Returns a tuple of:
  - The first signal ID found (primary dependency for Show/For), or nothing
  - A vector of memo indices that the closure depends on

This handles closures that capture:
- Direct signal getters (SignalGetter or Function in getter_map)
- Memo getters (MemoAnalysisGetter in memo_getter_map)
- Nested closures that themselves capture signal getters
"""
function _find_closure_signal_deps(fn::Function, getter_map::Dict, memo_getter_map::Dict)
    closure_type = typeof(fn)
    isempty(fieldnames(closure_type)) && return (nothing, Int[])

    primary_sig_id = nothing
    memo_deps = Int[]

    for fname in fieldnames(closure_type)
        captured = getfield(fn, fname)

        # Direct signal getter
        gid = get(getter_map, captured, nothing)
        if gid !== nothing
            if primary_sig_id === nothing
                primary_sig_id = gid
            end
            continue
        end

        # Memo getter — collect memo index
        if captured isa MemoAnalysisGetter
            midx = get(memo_getter_map, captured, nothing)
            if midx !== nothing
                midx in memo_deps || push!(memo_deps, midx)
            end
            continue
        end
    end

    # Second pass: if no direct signal, try to find a signal through memo's closure fields
    if primary_sig_id === nothing
        for fname in fieldnames(closure_type)
            captured = getfield(fn, fname)
            if captured isa MemoAnalysisGetter
                # Walk the memo getter's closure to find signal deps
                inner_ct = typeof(captured)
                for inner_fname in fieldnames(inner_ct)
                    inner_val = getfield(captured, inner_fname)
                    gid = get(getter_map, inner_val, nothing)
                    if gid !== nothing
                        primary_sig_id = gid
                        break
                    end
                end
                primary_sig_id !== nothing && break
            end
        end
    end

    return (primary_sig_id, memo_deps)
end

# LEPTOS-1002: Deleted trace_handler(), get_signal_value_by_id(),
# disambiguate_operation(), disambiguate_operation_3().
# Handler compilation is now WASM-only via extract_handler_ir().

# ============================================================================
# Direct Compilation: Closure IR Extraction
# ============================================================================

"""
    extract_handler_ir(handler::Function, getter_map, setter_map) -> HandlerIR

Extract typed IR from an event handler closure for direct compilation.

Returns HandlerIR with:
- The closure's typed IR
- Mappings from captured fields to signal IDs

IR extraction is fail-closed: an unsupported handler raises the underlying
compiler error instead of selecting or implying an alternate analysis route.
"""
function extract_handler_ir(
    handler::Function,
    getter_map::Dict{Any, UInt64},
    setter_map::Dict{Any, UInt64},
)::HandlerIR
    # Get the typed IR for the closure (called with no arguments).
    typed_results = Base.code_typed(handler, ())
    isempty(typed_results) && error("handler $(typeof(handler)) has no typed IR")

    ir, return_type = typed_results[1]

    # Get the closure type to examine captured fields
    closure_type = typeof(handler)

    # Map captured signal functions to their field indices
    captured_getters = Dict{Int, UInt64}()
    captured_setters = Dict{Int, UInt64}()

    # Iterate through the closure's fields (captured variables)
    for (field_idx, field_name) in enumerate(fieldnames(closure_type))
        # Get the captured value
        captured_value = getfield(handler, field_name)

        # Check if it's a signal getter
        if haskey(getter_map, captured_value)
            captured_getters[field_idx] = getter_map[captured_value]
        end

        # Check if it's a signal setter
        if haskey(setter_map, captured_value)
            captured_setters[field_idx] = setter_map[captured_value]
        end
    end

    return HandlerIR(handler, ir, return_type, captured_getters, captured_setters)
end

"""
    get_signal_bindings_map(bindings::Vector{AnalyzedBinding}) -> Dict{UInt64, Vector{Int}}

Build a map from signal_id to list of hydration keys where that signal is displayed.
Used for auto-injecting DOM updates after signal changes.
"""
function get_signal_bindings_map(bindings::Vector{AnalyzedBinding})::Dict{
    UInt64,
    Vector{Int},
}
    result = Dict{UInt64, Vector{Int}}()
    for b in bindings
        if !haskey(result, b.signal_id)
            result[b.signal_id] = Int[]
        end
        push!(result[b.signal_id], b.target_hk)
    end
    return result
end

"""
    _preregister_module_setters!(node, setter_map)

Depth-first walk of the rendered VNode tree. For every `:on_input`
prop whose value is a `SignalSetter` NOT already in `setter_map` —
i.e. a module-scope `create_signal(...)` destructured into the
island — insert it so the subsequent `analyze_vnode!` picks it up
on the two-way-binding path. Without this, the handler-path in
`analyze_vnode!` would try to push the setter into a
`Vector{Tuple{…,Function}}` and the type system would reject it.

Only touches setter_map; the matching signal's shared_name / initial
value / type are filled in by the closure-capture pass — it resolves
the field name the setter was destructured into and uses that as
`shared_name`. The shared_name is what wires this island to every
reader on the same page via `window.__therapy.set(name,v)` /
`__therapy.reg(name, cb)` — the pub/sub kernel analogous to
nanostores' atom store in the JS islands world.
"""
function _preregister_module_setters!(node, setter_map::Dict{Any, UInt64})
    if node isa VNode
        for (key, val) in node.props
            if (key === :on_input || key === :on_change) && val isa SignalSetter && !haskey(setter_map, val)
                setter_map[val] = val.signal.id
            end
        end
        for child in node.children
            _preregister_module_setters!(child, setter_map)
        end
    elseif node isa ShowNode
        _preregister_module_setters!(node.content, setter_map)
        node.fallback === nothing || _preregister_module_setters!(node.fallback, setter_map)
    elseif node isa Fragment
        for child in node.children
            _preregister_module_setters!(child, setter_map)
        end
    end
    return nothing
end

# LEPTOS-1002: Deleted SemanticOp system (SemanticOpType, SemanticOp,
# extract_semantic_ops, semantic_ops_to_traced). Handler compilation is WASM-only.
