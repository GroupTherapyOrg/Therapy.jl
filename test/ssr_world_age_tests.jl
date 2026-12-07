# SSR world-age safety tests (hot-reload closures evaluated in newer world ages)

using Test
using Therapy

# Helper module for Core.eval definitions so we don't pollute Main
module _SSRWorldAgeSandbox
    using Therapy
end

# Pre-compiled function that defines closures via Core.eval in a NEWER world age
# and immediately passes them into render_to_string without an outer invokelatest.
function _test_ssr_world_age_all_paths()
    # 1. Dynamic Function child
    fn_child = Core.eval(_SSRWorldAgeSandbox, :( () -> Span("from-newer-world-fn") ))
    html_fn = render_to_string(Div(fn_child))

    # 2. Dynamic SignalGetter (closure inside SignalGetter)
    sig_val, _ = create_signal("sig-initial")
    # Also test a MemoGetter backed by a Core.eval closure
    memo_fn = Core.eval(_SSRWorldAgeSandbox, :( () -> "memo-newer-world" ))
    memo_getter = create_memo(memo_fn)
    html_sig = render_to_string(Div(sig_val, " ", memo_getter))

    # 3. ForNode with Core.eval items getter and Core.eval render closure
    items_fn = Core.eval(_SSRWorldAgeSandbox, :( () -> ["alpha", "beta"] ))
    item_render = Core.eval(_SSRWorldAgeSandbox, :( item -> Li("item:" * item) ))
    html_for = render_to_string(Ul(For(item_render, items_fn)))

    # 4. SuspenseNode with Core.eval fallback closure
    susp_fb = Core.eval(_SSRWorldAgeSandbox, :( () -> P("loading-newer-world") ))
    susp_node = SuspenseNode(susp_fb, Div("ready"), Resource[], true)
    html_susp = render_to_string(susp_node)

    # 5. ErrorBoundaryNode with Core.eval 2-arg and 1-arg fallback closures
    eb_fb2 = Core.eval(_SSRWorldAgeSandbox, :( (err, _reset) -> P("eb2:" * string(err)) ))
    eb_node2 = ErrorBoundaryNode(Div("ok"), eb_fb2, ErrorException("boom2"), nothing)
    html_eb2 = render_to_string(eb_node2)

    eb_fb1 = Core.eval(_SSRWorldAgeSandbox, :( err -> P("eb1:" * string(err)) ))
    eb_node1 = ErrorBoundaryNode(Div("ok"), eb_fb1, ErrorException("boom1"), nothing)
    html_eb1 = render_to_string(eb_node1)

    # 6. IslandDef defined via Core.eval rendered directly by render_to_string
    island_sym = Symbol("WorldAgeIsland_", rand(UInt32))
    island_def = Core.eval(
        _SSRWorldAgeSandbox,
        quote
            @island function $island_sym()
                Div("island-newer-world")
            end
            $island_sym
        end,
    )
    html_island = try
        render_to_string(island_def)
    finally
        delete!(Therapy.ISLAND_REGISTRY, island_sym)
    end

    # 7. Show with Core.eval condition and render closures
    show_cond = Core.eval(_SSRWorldAgeSandbox, :( () -> true ))
    show_body = Core.eval(_SSRWorldAgeSandbox, :( () -> Em("shown-newer-world") ))
    html_show = render_to_string(Show(show_body, show_cond))

    # 8. OutletNode with Core.eval fallback and child closures
    outlet_fb = Core.eval(_SSRWorldAgeSandbox, :( () -> P("outlet-fb-newer-world") ))
    html_outlet_fb = render_to_string(Outlet(fallback = outlet_fb))

    outlet_child = Core.eval(_SSRWorldAgeSandbox, :( () -> P("outlet-child-newer-world") ))
    html_outlet_child = with_outlet_context(Dict{Symbol, String}()) do
        set_outlet_child!(outlet_child)
        render_to_string(Outlet())
    end

    # 9. Dynamic prop closures (class, boolean attribute, regular attribute)
    cls_fn = Core.eval(_SSRWorldAgeSandbox, :( () -> "cls-newer" ))
    dis_fn = Core.eval(_SSRWorldAgeSandbox, :( () -> true ))
    val_fn = Core.eval(_SSRWorldAgeSandbox, :( () -> "attr-newer" ))
    html_props = render_to_string(
        Button(:class => cls_fn, :disabled => dis_fn, :data_tag => val_fn, "Go"),
    )

    return (;
        html_fn,
        html_sig,
        html_for,
        html_susp,
        html_eb2,
        html_eb1,
        html_island,
        html_show,
        html_outlet_fb,
        html_outlet_child,
        html_props,
    )
end

@testset "SSR World-Age Safety" begin
    res = _test_ssr_world_age_all_paths()

    @test occursin("<span>from-newer-world-fn</span>", res.html_fn)
    @test occursin("sig-initial", res.html_sig)
    @test occursin("memo-newer-world", res.html_sig)
    @test occursin("<li>item:alpha</li>", res.html_for)
    @test occursin("<li>item:beta</li>", res.html_for)
    @test occursin("<p>loading-newer-world</p>", res.html_susp)
    @test occursin("eb2:ErrorException(&quot;boom2&quot;)", res.html_eb2) || occursin("eb2:", res.html_eb2)
    @test occursin("boom2", res.html_eb2)
    @test occursin("eb1:", res.html_eb1)
    @test occursin("boom1", res.html_eb1)
    @test occursin("island-newer-world", res.html_island)
    @test occursin("<therapy-island", res.html_island)
    @test occursin("<em>shown-newer-world</em>", res.html_show)
    @test occursin("<p>outlet-fb-newer-world</p>", res.html_outlet_fb)
    @test occursin("<p>outlet-child-newer-world</p>", res.html_outlet_child)
    @test occursin("class=\"cls-newer\"", res.html_props)
    @test occursin("disabled", res.html_props)
    @test occursin("data-tag=\"attr-newer\"", res.html_props)

    @testset "Narrow catch: ForNode and ErrorBoundaryNode propagate user errors" begin
        # ForNode must propagate BoundsError and KeyError instead of masking them
        arr = [10, 20]
        @test_throws BoundsError render_to_string(
            Ul(For((item, _idx) -> Li(string(arr[item])), () -> [99])),
        )
        @test_throws BoundsError render_to_string(
            Ul(For(item -> Li(string(arr[item])), () -> [99])),
        )
        d = Dict("a" => 1)
        @test_throws KeyError render_to_string(
            Ul(For(k -> Li(string(d[k])), () -> ["missing"])),
        )

        # Internal MethodError inside a 2-arg render function must NOT be masked as an arity fallback
        _strict_helper(x::Int, y::Int) = x + y
        @test_throws MethodError render_to_string(
            Ul(For((item, idx) -> Li(string(_strict_helper(item, "bad"))), () -> [1])),
        )

        # Normal 1-arg and 2-arg ForNode renders still work
        @test occursin("<li>10</li><li>20</li>", render_to_string(Ul(For(x -> Li(string(x)), [10, 20]))))
        @test occursin("<li>1:10</li><li>2:20</li>", render_to_string(Ul(For((x, i) -> Li("$i:$x"), [10, 20]))))

        # ErrorBoundaryNode must propagate BoundsError / KeyError from user fallback
        eb_bounds = ErrorBoundaryNode(
            Div("ok"),
            (_err, _reset) -> Div(string(arr[99])),
            ErrorException("orig"),
            nothing,
        )
        @test_throws BoundsError render_to_string(eb_bounds)

        eb_key = ErrorBoundaryNode(
            Div("ok"),
            _err -> Div(string(d["missing"])),
            ErrorException("orig"),
            nothing,
        )
        @test_throws KeyError render_to_string(eb_key)
    end
end
