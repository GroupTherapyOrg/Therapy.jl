# benchmarks/ssr/build_therapy_ssr.jl
#
# Builds Therapy.jl SSR + Islands benchmark pages for:
#   - 1 interactive island (+ 40 static HTML sections)
#   - 3, 5, and 10 distinct @island components (measuring per-island .wasm scaling)
#   - 10 instances of a single @island component (measuring shared .wasm reuse)
#
# Usage (from Therapy.jl repo root):
#   julia --project=. benchmarks/ssr/build_therapy_ssr.jl [output_dir]

using Therapy

@island function IslandCounter()
    count, set_count = create_signal(0)
    return Div(
        :id => "island-counter",
        :style => "display:flex;gap:12px;align-items:center;",
        Button(:id => "dec", :type => "button", :on_click => () -> set_count(count() - 1), "-"),
        Span(:id => "count-val", count),
        Button(:id => "inc", :type => "button", :on_click => () -> set_count(count() + 1), "+"),
    )
end

# Define 10 distinct @island component types so each emits an independent .wasm
# binary (worst-case multi-island scaling without shared WasmGC runtime modules).
for idx in 1:10
    fn_name = Symbol("DistinctCounter", idx)
    div_id = idx == 1 ? "island-counter" : "island-counter-$idx"
    dec_id = idx == 1 ? "dec" : "dec-$idx"
    val_id = idx == 1 ? "count-val" : "count-val-$idx"
    inc_id = idx == 1 ? "inc" : "inc-$idx"
    step_val = idx
    @eval @island function $(fn_name)()
        count, set_count = create_signal(0)
        return Div(
            :id => $(div_id),
            :style => "display:flex;gap:12px;align-items:center;",
            Button(:id => $(dec_id), :type => "button", :on_click => () -> set_count(count() - $(step_val)), "-"),
            Span(:id => $(val_id), count),
            Button(:id => $(inc_id), :type => "button", :on_click => () -> set_count(count() + $(step_val)), "+"),
        )
    end
end

function build_static_sections_html()
    buf = IOBuffer()
    for i in 1:40
        println(buf, "    <article>")
        println(buf, "      <h2>Section $i: Architecture &amp; Reactivity Notes</h2>")
        println(buf, "      <p>Static server-rendered content block $i with zero client-side JavaScript overhead. Islands architecture hydrates only interactive subtrees while leaving static prose untouched.</p>")
        println(buf, "    </article>")
    end
    return String(take!(buf))
end

function build_single_island_page(out_dir::String)
    mkpath(out_dir)
    Therapy.clear_island_prop_variants!()
    island_html = render_to_string(IslandCounter())
    compiled = compile_island(
        :IslandCounter;
        optimize_wasm = true,
        wasm_out_path = joinpath(out_dir, "counter.wasm"),
        wasm_url = "counter.wasm",
        hydrate = :eager,
    )
    rt_js = Therapy.therapy_wasm_runtime_js()
    write(joinpath(out_dir, "runtime.js"), rt_js)
    write(joinpath(out_dir, "island.js"), compiled.js)
    sections_html = build_static_sections_html()
    html = """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>Therapy.jl SSR + 1 Island Benchmark</title>
</head>
<body>
  <header><h1>SSR + Islands Benchmark</h1></header>
  <main>
    <section id="interactive-zone">
$island_html
    </section>
$sections_html
  </main>
  <script src="runtime.js"></script>
  <script src="island.js"></script>
</body>
</html>
"""
    write(joinpath(out_dir, "index.html"), html)
    println("Built 1-island: html=$(length(html))B wasm=$(compiled.wasm_size)B js=$(length(compiled.js)+length(rt_js))B")
end

function build_distinct_multi_island_page(out_dir::String, n::Int)
    mkpath(out_dir)
    Therapy.clear_island_prop_variants!()
    islands_buf = IOBuffer()
    scripts_buf = IOBuffer()
    total_wasm = 0
    total_js = 0
    for idx in 1:n
        fn_sym = Symbol("DistinctCounter", idx)
        fn = getfield(@__MODULE__, fn_sym)
        println(islands_buf, render_to_string(fn()))
        wasm_file = "counter_$idx.wasm"
        js_file = "island_$idx.js"
        compiled = compile_island(
            fn_sym;
            optimize_wasm = true,
            wasm_out_path = joinpath(out_dir, wasm_file),
            wasm_url = wasm_file,
            hydrate = :eager,
        )
        write(joinpath(out_dir, js_file), compiled.js)
        println(scripts_buf, "  <script src=\"$js_file\"></script>")
        total_wasm += compiled.wasm_size
        total_js += length(compiled.js)
    end
    rt_js = Therapy.therapy_wasm_runtime_js()
    write(joinpath(out_dir, "runtime.js"), rt_js)
    sections_html = build_static_sections_html()
    html = """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>Therapy.jl SSR + $n Distinct Islands Benchmark</title>
</head>
<body>
  <header><h1>SSR + Islands Benchmark ($n distinct islands)</h1></header>
  <main>
    <section id="interactive-zone">
$(String(take!(islands_buf)))
    </section>
$sections_html
  </main>
  <script src="runtime.js"></script>
$(String(take!(scripts_buf)))
</body>
</html>
"""
    write(joinpath(out_dir, "index.html"), html)
    println("Built $n-distinct-islands: html=$(length(html))B wasm=$(total_wasm)B js=$(total_js+length(rt_js))B")
end

function build_reused_multi_island_page(out_dir::String, n::Int)
    mkpath(out_dir)
    Therapy.clear_island_prop_variants!()
    islands_buf = IOBuffer()
    for _ in 1:n
        println(islands_buf, render_to_string(IslandCounter()))
    end
    compiled = compile_island(
        :IslandCounter;
        optimize_wasm = true,
        wasm_out_path = joinpath(out_dir, "counter.wasm"),
        wasm_url = "counter.wasm",
        hydrate = :eager,
    )
    rt_js = Therapy.therapy_wasm_runtime_js()
    write(joinpath(out_dir, "runtime.js"), rt_js)
    write(joinpath(out_dir, "island.js"), compiled.js)
    sections_html = build_static_sections_html()
    html = """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>Therapy.jl SSR + $n Shared-Component Islands Benchmark</title>
</head>
<body>
  <header><h1>SSR + Islands Benchmark ($n shared instances)</h1></header>
  <main>
    <section id="interactive-zone">
$(String(take!(islands_buf)))
    </section>
$sections_html
  </main>
  <script src="runtime.js"></script>
  <script src="island.js"></script>
</body>
</html>
"""
    write(joinpath(out_dir, "index.html"), html)
    println("Built $n-shared-instances: html=$(length(html))B wasm=$(compiled.wasm_size)B js=$(length(compiled.js)+length(rt_js))B")
end

if abspath(PROGRAM_FILE) == @__FILE__
    out_root = isempty(ARGS) ? joinpath(@__DIR__, "dist", "therapy") : ARGS[1]
    build_single_island_page(joinpath(out_root, "n1"))
    for n in (3, 5, 10)
        build_distinct_multi_island_page(joinpath(out_root, "n$n"), n)
    end
    build_reused_multi_island_page(joinpath(out_root, "n10-shared"), 10)
end
