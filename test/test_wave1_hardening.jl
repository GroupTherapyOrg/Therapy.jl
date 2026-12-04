using Test
using Therapy

@island function Wave1ClassButton()
    active, set_active = create_signal("a")
    return Div(
        Button(
            :id => "btn-a",
            :class => () -> active() == "a" ? "btn-active" : "btn-idle",
            :on_click => () -> set_active("a"),
            "A",
        ),
        Button(
            :id => "btn-b",
            :class => () -> active() == "b" ? "btn-active" : "btn-idle",
            :on_click => () -> set_active("b"),
            "B",
        ),
    )
end

@island function Wave1ModalDialog()
    open_m, set_open_m = create_signal(false)
    return Div(
        Button(:id => "open-btn", :on_click => () -> set_open_m(true), "Open"),
        Dialog(
            :id => "dlg",
            :modal => BindModal(open_m),
            P("Hello modal"),
            Button(:id => "close-btn", :on_click => () -> set_open_m(false), "Close"),
        ),
    )
end

@island function Wave1ConditionalJs()
    val, set_val = create_signal("")
    err, set_err = create_signal("")
    return Div(
        Input(:id => "inp", :type => "text", :value => val, :on_input => set_val),
        Button(
            :id => "submit",
            :on_click => () -> begin
                v = val()
                if isempty(v)
                    set_err("empty")
                    return
                end
                set_err("")
                js("window.__wave1_called=(window.__wave1_called||0)+1;window.__wave1_val=\$1;", val())
            end,
            "Submit",
        ),
        Span(:id => "err", err),
    )
end

@island function Wave1TypedInputs()
    checked, set_checked = create_signal(false)
    slider, set_slider = create_signal(5.0)
    return Div(
        Input(:on_change => set_checked, :checked => checked, :type => "checkbox"),
        Input(:on_input => set_slider, :value => slider, :type => "range"),
    )
end

@testset "Wave 1 Adversarial Hardening Regressions" begin
    @testset "Reactive :class => () -> ... SSR + WasmGC" begin
        html = render_to_string(Wave1ClassButton())
        @test occursin("class=\"btn-active\"", html)
        @test occursin("class=\"btn-idle\"", html)
        @test !occursin("#_island_render", html)
        out = compile_island(:Wave1ClassButton; optimize_wasm = false)
        @test out.wasm_size > 0
        @test !isempty(out.js)
    end

    @testset "BindModal close + backdrop listeners" begin
        out = compile_island(:Wave1ModalDialog; optimize_wasm = false)
        @test occursin("addEventListener(\"close\"", out.js)
        @test occursin("ex._set_s0(0)", out.js)
        @test occursin("e.target===hk_", out.js)
    end

    @testset "Conditional js() guard in handler" begin
        out = compile_island(:Wave1ConditionalJs; optimize_wasm = false)
        @test out.wasm_size > 0
        @test occursin("window.__wave1_called", out.js)
    end

    @testset "Input type resolved before unordered props loop" begin
        analysis = Therapy.analyze_component(Therapy.ISLAND_REGISTRY[:Wave1TypedInputs].render_fn)
        types = Set(ib.input_type for ib in analysis.input_bindings)
        @test :checkbox in types
        @test :range in types
    end

    @testset "WasmRuntime exposes _io.setStr" begin
        rt = Therapy.therapy_wasm_runtime_js()
        @test occursin("setStr:function(v)", rt)
    end
end
