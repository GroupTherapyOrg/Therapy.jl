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

    # An island's effects belong to the browser. While the server builds the island's
    # first HTML they are created but not run.
    if _reactive_task_state().in_island_ssr
        return Effect(next_effect_id(), fn, Set{Any}(), false)
    end
    return _create_running_effect(fn)
end

"Create an effect and run it now, also on the server (resources load their data this way)."
function _create_running_effect(fn::Function)
    is_signal_analysis_mode() && return create_effect(fn)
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
        if current_error_boundary() !== nothing
            throw_to_boundary(e isa Exception ? e : ErrorException(string(e)))
        else
            rethrow(e)
        end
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
