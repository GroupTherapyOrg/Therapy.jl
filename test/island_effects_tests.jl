# Effects of an island run in the browser, not while the server builds its HTML.
@island function EffectCounterIsland()
    n, set_n = create_signal(Int64(1))
    create_effect(() -> (_ISLAND_EFFECT_RUNS[] += 1; n()))
    return Div(Span(n))
end
const _ISLAND_EFFECT_RUNS = Ref(0)

@testset "Island effects do not run on the server" begin
    _ISLAND_EFFECT_RUNS[] = 0
    html = render_to_string(EffectCounterIsland())
    @test _ISLAND_EFFECT_RUNS[] == 0
    @test occursin("<therapy-island", html)

    # Analysis still runs an effect once, to find the signals it reads.
    analysis = Therapy.analyze_component(Therapy.ISLAND_REGISTRY[:EffectCounterIsland].render_fn)
    @test _ISLAND_EFFECT_RUNS[] == 1
    @test length(only(analysis.effects).signal_deps) == 1

    # Outside an island nothing changes.
    runs = Ref(0)
    create_effect(() -> runs[] += 1)
    @test runs[] == 1
end

@testset "Islands start after the new page is painted" begin
    router = Therapy.render_to_string(Therapy.client_router_script())
    @test occursin("afterPaint(transition).then(runIslandHydration)", router)
end
