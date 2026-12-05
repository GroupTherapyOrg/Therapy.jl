# Signal.jl - Core reactive primitive

# Global signal ID counter (thread-safe for concurrent SSR + background compilation)
const SIGNAL_ID_COUNTER = Threads.Atomic{UInt64}(0)

function next_signal_id()::UInt64
    return Threads.atomic_add!(SIGNAL_ID_COUNTER, UInt64(1)) + UInt64(1)
end

# Analysis mode globals are in Context.jl (must be available before Effect.jl/Memo.jl)

# LEPTOS-1002: Handler tracing system deleted. All handler compilation is WASM-only.
# Removed: HANDLER_TRACING_MODE, TRACED_OPERATIONS, SignalOperation enum,
# TracedOperation struct, enable/disable_handler_tracing!(), detect_operation(),
# record_traced_operation!()

# enable_signal_analysis!, disable_signal_analysis!, is_signal_analysis_mode,
# get_signal_id_for_getter are all defined in Context.jl

# ============================================================================
# Struct-based Signal Accessors
# ============================================================================
# These are callable structs that:
# 1. Work like functions (getter() and setter(val))
# 2. Have a :signal field for WasmTarget pattern matching
# 3. Are @noinline to prevent Julia from inlining their bodies
# This enables direct JS compilation without tracing.

"""
Signal getter struct - callable, has :signal field, doesn't inline.
"""
struct SignalGetter{T}
    signal::Signal{T}
end

"""
Read the signal value with effect tracking.
@noinline prevents Julia from inlining this, keeping IR clean for JS.
"""
@noinline function (g::SignalGetter{T})()::T where {T}
    # Track dependency if inside an effect
    effect = current_effect()
    if effect !== nothing
        push!(g.signal.subscribers, effect)
        push!(effect.dependencies, g.signal)
    end
    return g.signal.value
end

"""
Signal setter struct - callable, has :signal field, doesn't inline.
"""
struct SignalSetter{T}
    signal::Signal{T}
end

"""
Write the signal value with notification.
@noinline prevents Julia from inlining this, keeping IR clean for WASM.
"""
@noinline function (s::SignalSetter{T})(new_value)::T where {T}
    old_value = s.signal.value
    typed_new = convert(T, new_value)
    if !isequal(old_value, typed_new)
        s.signal.value = typed_new
        notify_subscribers!(s.signal)
    end
    return typed_new
end

function _create_typed_signal(::Type{T}, initial) where {T}
    typed_init = convert(T, initial)
    signal = Signal{T}(next_signal_id(), typed_init, Set{Any}())
    getter = SignalGetter{T}(signal)
    setter = SignalSetter{T}(signal)
    if is_signal_analysis_mode()
        state = _analysis_state()
        push!(
            state.signals,
            (id = signal.id, initial = typed_init, type = T, getter = getter, setter = setter),
        )
        state.getter_map[getter] = signal.id
    end
    return (getter, setter)
end

create_signal(::Type{T}, initial) where {T} = _create_typed_signal(T, initial)
create_signal(::Type{T}, initial::Function) where {T} = _create_typed_signal(T, initial)

"""
    create_signal(initial::T) -> (getter, setter)

Create a new reactive signal with an initial value.

Returns a tuple of (getter, setter) callable structs:
- `getter()`: Returns the current value and tracks dependencies
- `setter(value)`: Updates the value and notifies subscribers

# Examples
```julia
count, set_count = create_signal(0)
count()           # => 0
set_count(5)
count()           # => 5
```

Implementation note: The getter and setter are struct-based callables
(not closures) with @noinline methods. This produces clean IR that
WasmTarget can compile directly without tracing.
"""
function create_signal(initial::T) where {T}
    signal = Signal{T}(next_signal_id(), initial, Set{Any}())

    # Use struct-based accessors instead of closures
    # These produce clean IR for JS compilation
    getter = SignalGetter{T}(signal)
    setter = SignalSetter{T}(signal)

    # Record signal if in analysis mode
    if is_signal_analysis_mode()
        state = _analysis_state()
        push!(
            state.signals,
            (id = signal.id, initial = initial, type = T, getter = getter, setter = setter),
        )
        state.getter_map[getter] = signal.id
    end

    return (getter, setter)
end

"""
    create_signal(initial::T, transform::Function) -> (getter, setter)

Create a signal with a transform function applied on set.

# Examples
```julia
name, set_name = create_signal("", uppercase)
set_name("hello")
name()  # => "HELLO"
```
"""
function create_signal(initial::T, transform::Function) where {T}
    transformed = transform(initial)
    signal = Signal{typeof(transformed)}(next_signal_id(), transformed, Set{Any}())
    getter = SignalGetter(signal)
    setter = TransformSignalSetter(signal, transform)
    if is_signal_analysis_mode()
        state = _analysis_state()
        push!(
            state.signals,
            (
                id = signal.id,
                initial = transformed,
                type = typeof(transformed),
                getter = getter,
                setter = setter,
            ),
        )
        state.getter_map[getter] = signal.id
    end
    return (getter, setter)
end

"""A typed signal setter that applies a transform before notification."""
struct TransformSignalSetter{T, F}
    signal::Signal{T}
    transform::F
end

@noinline function (s::TransformSignalSetter{T})(new_value)::T where {T}
    transformed = convert(T, s.transform(new_value))
    if !isequal(s.signal.value, transformed)
        s.signal.value = transformed
        notify_subscribers!(s.signal)
    end
    return transformed
end

"""
Notify all subscribers that the signal's value has changed.

Uses implicit batching to ensure effects are deduplicated when a signal
change affects both a memo and a direct effect subscriber. This matches
Leptos's glitch-free reactive propagation model.
"""
function notify_subscribers!(signal::Signal)
    was_batching = is_batching()
    if !was_batching
        start_batch!()
    end
    try
        for subscriber in collect(signal.subscribers)
            if subscriber isa MemoSubscriber
                mark_memo_dirty!(subscriber.memo)
            elseif subscriber isa Effect
                queue_update!(subscriber)
            end
            # TrackingContext and other types are ignored (they're for dependency tracking only)
        end
    finally
        if !was_batching
            end_batch!()
        end
    end
end

"""
Compilable marker handle returned for `batch` during `@island` analysis so
explicit `batch(() -> ...)` calls rebind to the island's Wasm `_batch_start` /
`_batch_end` runtime while falling back to `Therapy.batch` in Julia SSR.
"""
struct _WasmBatchHandle end
(::_WasmBatchHandle)(fn::Function) = batch(fn)

@inline _active_batch_fn() = is_signal_analysis_mode() ? _WasmBatchHandle() : batch

"""
    batch(fn::Function)

Batch multiple signal updates together.
Effects will only run once after all updates complete.

# Examples
```julia
count, set_count = create_signal(0)
name, set_name = create_signal("")

batch() do
    set_count(1)
    set_count(2)
    set_name("hello")
end
# Effects depending on count or name run once here
```
"""
function batch(fn::Function)
    start_batch!()
    try
        fn()
    finally
        end_batch!()
    end
end

# ============================================================================
# Compilable Signal Accessors
# ============================================================================
# These are simple read/write functions that compile to clean IR.
# Used by the JS compiler to generate efficient code without
# runtime overhead (no tracing, no notifications - those happen
# in the JS DOM update injection phase).

"""
    _signal_read(signal::Signal{T}) -> T

Simple signal read that compiles to clean IR.
Just returns the signal's value without any runtime tracking.
"""
@inline function _signal_read(signal::Signal{T})::T where {T}
    return signal.value
end

"""
    _signal_write(signal::Signal{T}, value::T) -> T

Simple signal write that compiles to clean IR.
Just sets the signal's value without any runtime tracking or notification.
Returns the written value.
"""
@inline function _signal_write(signal::Signal{T}, value::T)::T where {T}
    signal.value = value
    return value
end

"""
A compilable wrapper that holds a reference to the underlying Signal.
Used to create handlers that compile to efficient JS code.
"""
struct CompilableSignal{T}
    signal::Signal{T}
end

# Make CompilableSignal callable like a getter
@inline function (cs::CompilableSignal{T})()::T where {T}
    return _signal_read(cs.signal)
end

"""
A compilable setter wrapper.
"""
struct CompilableSetter{T}
    signal::Signal{T}
end

# Make CompilableSetter callable like a setter
@inline function (cs::CompilableSetter{T})(value::T)::T where {T}
    return _signal_write(cs.signal, value)
end

"""
    create_compilable_signal(initial::T) -> (CompilableSignal{T}, CompilableSetter{T}, Signal{T})

Create a signal with compilable accessors for JS compilation.

Returns:
- getter: CompilableSignal that can be called to read the value
- setter: CompilableSetter that can be called to write the value
- signal: The underlying Signal object (for analysis)

The getter and setter are designed to compile to clean IR without
runtime overhead (tracing, notifications, etc.).

# Example
```julia
count, set_count, signal = create_compilable_signal(0)
count()         # => 0
set_count(5)    # => 5
count()         # => 5
```
"""
function create_compilable_signal(initial::T) where {T}
    signal = Signal{T}(next_signal_id(), initial, Set{Any}())
    getter = CompilableSignal{T}(signal)
    setter = CompilableSetter{T}(signal)
    return (getter, setter, signal)
end

# ============================================================================
# BindBool — Boolean signal-to-attribute binding
# ============================================================================

"""
    BindBool(getter, off_value, on_value)

A boolean signal binding that maps signal values to string attribute values.
When the signal is 0/false, renders as `off_value`; when non-zero/true, renders as `on_value`.

Used in @island components to bind signals to HTML attributes like data-state and aria-pressed.
The JS compiler detects BindBool props and auto-injects DOM updates when the signal changes.

# Examples
```julia
is_pressed, set_pressed = create_signal(Int32(0))
Button(
    Symbol("data-state") => BindBool(is_pressed, "off", "on"),
    :aria_pressed => BindBool(is_pressed, "false", "true"),
    :on_click => () -> set_pressed(Int32(1) - is_pressed())
)
```
"""
struct BindBool
    getter::Any       # Signal getter (SignalGetter or Function)
    off_value::String # Value when signal is 0/false
    on_value::String  # Value when signal is non-zero/true
end

# For SSR: convert to string based on current signal value
function Base.string(b::BindBool)
    val = b.getter()
    return (val isa Number && val > 0) || val === true ? b.on_value : b.off_value
end

Base.print(io::IO, b::BindBool) = print(io, string(b))

# ============================================================================
# BindModal — Modal behavior binding (scroll lock, focus trap, dismiss)
# ============================================================================

"""
    BindModal(getter, mode)

A modal behavior binding that manages scroll lock, focus trap, dismiss handlers,
and show/hide with animation when a signal changes.

When the signal transitions to 1 (open): lock scroll, install focus guards,
focus first tabbable element, install Escape/click-outside dismiss handlers.
When the signal transitions to 0 (close): unlock scroll, uninstall focus guards,
hide elements after close animation, return focus to trigger.

`mode` controls dismiss behavior:
- `Int32(0)` = dialog: Escape key and click-outside dismiss
- `Int32(1)` = alert_dialog: no Escape, no click-outside dismiss

Used in @island components for Dialog, AlertDialog, Sheet, Drawer, etc.

# Examples
```julia
is_open, set_open = create_signal(Int32(0))
Div(
    Symbol("data-modal") => BindModal(is_open, Int32(0)),  # dialog mode
    # ... dialog content ...
)
```
"""
struct BindModal
    getter::Any # Signal getter (SignalGetter or Function)
    mode::Int32 # 0=dialog (Escape+outside dismiss), 1=alert_dialog (no dismiss)
end
BindModal(getter) = BindModal(getter, Int32(0))

# For SSR: renders as empty string (marker prop, no visible value)
Base.string(b::BindModal) = ""
Base.print(io::IO, b::BindModal) = print(io, "")

# ============================================================================
# ShowDescendants — Signal-driven show/hide binding for descendants
# ============================================================================

"""
    ShowDescendants(getter)

A signal-driven binding that toggles `display` and `data-state` on descendant
elements when the signal value changes.

When signal transitions to 1 (open): sets `data-state="open"` and removes
`display:none` on all descendants with `[data-state]`.
When signal transitions to 0 (close): sets `data-state="closed"` and restores
`display:none` after CSS close animation (300ms timeout or animationend).

Replaces BindModal for visual toggle. Behavioral logic (scroll lock, focus
management, Escape dismiss) is handled inline in trigger @island bodies.

# Examples
```julia
is_open, set_open = create_signal(Int32(0))
Div(Symbol("data-show") => ShowDescendants(is_open),
    children...)
```
"""
struct ShowDescendants
    getter::Any # Signal getter (SignalGetter or Function)
end

# For SSR: renders as empty string (marker prop, no visible value)
Base.string(b::ShowDescendants) = ""
Base.print(io::IO, b::ShowDescendants) = print(io, "")

# ============================================================================
# create_selector / BindClass — O(1) Keyed Selection (SolidJS / Leptos parity)
# ============================================================================

"""
    SignalSelector{G}

O(1) keyed selection primitive created by `create_selector(source_getter)`.
Calling `is_selected(key)` checks `source_getter() == key` during SSR and
enables O(1) two-row DOM class updates inside keyed `For()` islands compiled
to WasmGC.
"""
struct SignalSelector{G}
    source::G
end

create_selector(source) = SignalSelector(source)
(sel::SignalSelector)(key) = sel.source() == key

"""
    BindClass(selector::SignalSelector, key, on_class::String, off_class::String = "")

Reactive class binding driven by a `SignalSelector` inside keyed `For()` items.
During SSR renders `on_class` or `off_class`; in WasmGC compiles to an O(1)
selector effect touching only the previously and newly selected rows.
"""
struct BindClass
    selector::SignalSelector
    key::Any
    on_class::String
    off_class::String
end

BindClass(selector::SignalSelector, key, on_class::String) = BindClass(
    selector,
    key,
    on_class,
    "",
)

function Base.string(b::BindClass)::String
    return b.selector(b.key) ? b.on_class : b.off_class
end

Base.print(io::IO, b::BindClass) = print(io, string(b))
