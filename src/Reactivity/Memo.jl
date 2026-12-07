# Memo.jl - Cached computed values

# Global memo ID counter (thread-safe for concurrent SSR + background compilation)
const MEMO_ID_COUNTER = Threads.Atomic{UInt64}(0)

function next_memo_id()::UInt64
    return Threads.atomic_add!(MEMO_ID_COUNTER, UInt64(1)) + UInt64(1)
end

# ─── Analysis-mode memo getter ───

"""
Callable getter returned by create_memo during @island analysis mode.
Parametric to preserve return type for compilation (avoids Any erasure).
Used in VNode tree for DOM bindings and in handler/effect closures.
"""
struct MemoAnalysisGetter{T}
    memo_idx::Int
    cached_value::T
end

@noinline function (g::MemoAnalysisGetter{T})()::T where {T}
    # During analysis, record this memo as a dependency (read by create_effect)
    if is_signal_analysis_mode()
        push!(_analysis_state().effect_memo_deps, g.memo_idx)
    end
    return g.cached_value
end

"""
Callable getter returned by create_memo during normal runtime / SSR execution.
Struct-based (matching SignalGetter and MemoAnalysisGetter) so SSR can reliably
distinguish reactive memo children from plain functions.
"""
struct MemoGetter
    memo::Memo
end

function (g::MemoGetter)()
    memo = g.memo
    if !memo.disposed
        # Track if we're inside an effect
        effect = current_effect()
        if effect !== nothing
            push!(memo.subscribers, effect)
            push!(effect.dependencies, memo)
        end

        # Recompute if dirty
        if memo.dirty
            recompute_memo!(memo)
        end
    end

    return memo.value
end

"""
    create_memo(fn::Function) -> getter

Create a memoized computation that automatically tracks dependencies
and caches its result.

Returns a callable getter that returns the cached value.
The value is only recomputed when dependencies change.

# Examples
```julia
count, set_count = create_signal(0)

# Doubled is a cached computation
doubled = create_memo(() -> count() * 2)

doubled()  # => 0
set_count(5)
doubled()  # => 10 (recomputed because count changed)
doubled()  # => 10 (cached, no recomputation)
```
"""
function create_memo(fn::Function)
    # During @island analysis: record the memo and return a trackable getter
    if is_signal_analysis_mode()
        state = _analysis_state()
        idx = state.memo_counter
        state.memo_counter += 1

        # Run fn once with tracking to discover signal & upstream memo dependencies
        tracking_deps = Set{Any}()
        tracking_ctx = TrackingContext(tracking_deps)
        saved_effect_memos = copy(state.effect_memo_deps)
        empty!(state.effect_memo_deps)
        push_effect_context!(tracking_ctx)
        local initial_value
        local memo_deps_captured::Vector{Int}
        try
            initial_value = Base.invokelatest(fn)
            memo_deps_captured = copy(state.effect_memo_deps)
        finally
            pop_effect_context!()
            empty!(state.effect_memo_deps)
            append!(state.effect_memo_deps, saved_effect_memos)
        end

        # Map tracked Signal objects (and upstream MemoAnalysisGetter dependencies) to signal IDs
        dep_ids = UInt64[]
        for dep in tracking_deps
            if dep isa Signal && !(dep.id in dep_ids)
                push!(dep_ids, dep.id)
            end
        end
        for midx in memo_deps_captured
            for m in state.memos
                if m.idx == midx
                    for sid in m.dependencies
                        sid in dep_ids || push!(dep_ids, sid)
                    end
                    break
                end
            end
        end

        getter = MemoAnalysisGetter(idx, initial_value)
        push!(
            state.memos,
            (
                idx = idx,
                fn = fn,
                dependencies = dep_ids,
                initial_value = initial_value,
                getter = getter,
            ),
        )
        state.memo_getter_map[getter] = idx

        return getter
    end

    # Normal runtime path: compute initial value while tracking dependencies
    dependencies = Set{Any}()
    initial_value = compute_with_tracking(fn, dependencies)

    memo = Memo(
        next_memo_id(),
        fn,
        initial_value,
        false, # Not dirty initially
        dependencies,
        Set{Any}(),
    )

    # Subscribe to all dependencies to mark dirty on change
    for signal in dependencies
        push!(signal.subscribers, MemoSubscriber(memo))
    end

    return MemoGetter(memo)
end

"""
Compute a function while tracking its dependencies.
"""
function compute_with_tracking(fn::Function, dependencies::Set{Any})
    # Create a temporary effect-like context just for tracking
    tracking_context = TrackingContext(dependencies)
    push_effect_context!(tracking_context)
    try
        return Base.invokelatest(fn)
    finally
        pop_effect_context!()
    end
end

function _has_effect_subscriber(memo::Memo, visited::Set{UInt64} = Set{UInt64}())::Bool
    memo.id in visited && return false
    push!(visited, memo.id)
    for sub in memo.subscribers
        if sub isa Effect
            !sub.disposed && return true
        elseif sub isa MemoSubscriber && !sub.memo.disposed
            _has_effect_subscriber(sub.memo, visited) && return true
        end
    end
    return false
end

"""
Recompute a memo's value and update dependencies.
Returns whether the value changed (using `isequal`).
"""
function recompute_memo!(memo::Memo)
    memo.disposed && return false

    # Clear old subscriptions
    for signal in memo.dependencies
        delete!(signal.subscribers, MemoSubscriber(memo))
    end
    empty!(memo.dependencies)

    # Recompute with tracking
    old_value = memo.value
    memo.value = compute_with_tracking(memo.fn, memo.dependencies)
    memo.dirty = false

    # Subscribe to new dependencies
    for signal in memo.dependencies
        push!(signal.subscribers, MemoSubscriber(memo))
    end

    value_changed = !isequal(old_value, memo.value)
    if value_changed && is_batching()
        for subscriber in collect(memo.subscribers)
            if subscriber isa Effect
                queue_update!(subscriber)
            end
        end
    end
    return value_changed
end

"""
Mark a memo as dirty (called when a dependency changes).

Propagates dirty flags lazily through memo-of-memo chains without premature eager
recomputation, preventing diamond glitches and deferring evaluation until read or
batch end (`end_batch!`).
"""
function mark_memo_dirty!(memo::Memo)
    memo.disposed && return
    was_batching = is_batching()
    if !was_batching
        start_batch!()
    end
    try
        if !memo.dirty
            memo.dirty = true
            queue_dirty_memo!(memo)
            for subscriber in collect(memo.subscribers)
                if subscriber isa MemoSubscriber
                    mark_memo_dirty!(subscriber.memo)
                end
            end
        end
    finally
        if !was_batching
            end_batch!()
        end
    end
end

"""
    dispose!(memo::Memo)
    dispose!(getter::MemoGetter)

Stop a memo from tracking dependencies and clean up all subscriptions.
"""
function dispose!(memo::Memo)
    memo.disposed = true
    memo.dirty = false
    for dep in memo.dependencies
        delete!(dep.subscribers, MemoSubscriber(memo))
    end
    empty!(memo.dependencies)
    empty!(memo.subscribers)
    return nothing
end

dispose!(getter::MemoGetter) = dispose!(getter.memo)

# Extend notify_subscribers! to handle MemoSubscriber
function notify_memo_subscriber!(subscriber::MemoSubscriber)
    mark_memo_dirty!(subscriber.memo)
end
