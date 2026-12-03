# Effect.jl - Side effects that re-run when dependencies change

# Global effect ID counter (thread-safe for concurrent SSR + background compilation)
const EFFECT_ID_COUNTER = Threads.Atomic{UInt64}(0)

function next_effect_id()::UInt64
    return Threads.atomic_add!(EFFECT_ID_COUNTER, UInt64(1)) + UInt64(1)
end

"""
    create_effect(fn::Function) -> Effect

Create a reactive effect that runs immediately and re-runs whenever
any signal it reads changes.

# Examples
```julia
count, set_count = create_signal(0)

# This runs immediately and again whenever count() changes
create_effect() do
    println("Count is: ", count())
end

set_count(5)  # Prints: "Count is: 5"
```
"""
function create_effect(fn::Function)
    # During @island analysis: record the effect and discover its signal dependencies
    if is_signal_analysis_mode()
        state = _analysis_state()
        eid = state.effect_counter
        state.effect_counter += 1

        # Run fn once with a TrackingContext to discover which signals it reads
        tracking_deps = Set{Any}()
        tracking_ctx = TrackingContext(tracking_deps)
        empty!(state.effect_memo_deps)
        push_effect_context!(tracking_ctx)
        try
            fn()
        finally
            pop_effect_context!()
        end

        # Map tracked Signal objects to signal IDs
        signal_dep_ids = UInt64[]
        for dep in tracking_deps
            if dep isa Signal
                push!(signal_dep_ids, dep.id)
            end
        end

        # Also track memo dependencies (MemoAnalysisGetter calls set this)
        memo_dep_idxs = copy(state.effect_memo_deps)
        empty!(state.effect_memo_deps)

        push!(
            state.effects,
            (id = eid, fn = fn, signal_deps = signal_dep_ids, memo_deps = memo_dep_idxs),
        )
        return nothing
    end

    # Normal runtime path
    effect = Effect(next_effect_id(), fn, Set{Any}(), false)
    run_effect!(effect)
    return effect
end

"""
Run an effect, tracking its dependencies.
"""
function run_effect!(effect::Effect)
    if effect.disposed
        return
    end

    # Clear old dependencies
    cleanup_effect!(effect)

    # Push onto effect stack so signals can register as dependencies
    push_effect_context!(effect)

    try
        effect.fn()
    catch e
        # Effects may fail during SSR (e.g., Makie display without backend, no DOM).
        # This is OK — effects are for client-side hydration/WASM, not server rendering.
        @debug "Effect $(effect.id) failed during SSR" exception = e
    finally
        pop_effect_context!()
    end
end

"""
Clean up an effect's dependencies.
"""
function cleanup_effect!(effect::Effect)
    # Remove this effect from all signals it was subscribed to
    for signal in effect.dependencies
        delete!(signal.subscribers, effect)
    end
    empty!(effect.dependencies)
end

"""
    dispose!(effect::Effect)

Stop an effect from running again and clean up its dependencies.

# Examples
```julia
count, set_count = create_signal(0)

effect = create_effect() do
    println("Count: ", count())
end

dispose!(effect)
set_count(5)  # No output - effect is disposed
```
"""
function dispose!(effect::Effect)
    effect.disposed = true
    cleanup_effect!(effect)
end
