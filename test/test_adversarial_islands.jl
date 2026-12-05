# test_adversarial_islands.jl — Permanent Adversarial Island & v0.4.0 Release Suite
#
# Covers:
#   1. Multi-word effect bitset: Cap65Island (65 effects) & Cap130Island (130 effects)
#   2. Mixed signal/memo + sibling text binding preservation (`P("pi(", sig, ") = ", doubled)`)
#   3. Hydration strategies (`hydrate = :eager | :idle | :visible`)
#   4. Memo diamond caching (`_STATE.mdirty_m` evaluates shared memo exactly once per update)
#   5. External `.wasm` emission + `WebAssembly.instantiateStreaming` (no inline byte array)
#   6. First-class `<head>` kwargs (`favicon`, `head_extra`, `prism_languages`), CLI `--port`/`--host`
#      parsing, and pure-Julia `preview(app)` server serving `.wasm` with `application/wasm` MIME

using Test
using HTTP
using Sockets
using Therapy

# ─── 1. Cap65Island (65 effects) & Cap130Island (130 effects) ───

@island function Cap65Island(; initial::Int = 1)
    n, set_n = create_signal(initial)
    return Div(
        Button(:id => "inc65", :on_click => () -> set_n(n() + 1), "+"),
        Div([Span(:id => "s$i", n) for i in 1:65]...),
    )
end

@island function Cap130Island(; initial::Int = 2)
    n, set_n = create_signal(initial)
    return Div(
        Button(:id => "inc130", :on_click => () -> set_n(n() + 1), "+"),
        Div([Span(:id => "c$i", n) for i in 1:130]...),
    )
end

# ─── 2. Mixed Signal + Sibling Text Binding ───

@island function MixedSiblingTextIsland(; initial::Int = 10)
    limit, set_limit = create_signal(initial)
    doubled = create_memo(() -> limit() * 2)
    return Div(
        Button(:id => "bump-limit", :on_click => () -> set_limit(limit() + 1), "+1"),
        P(:id => "formula", "pi(", limit, ") = ", doubled),
    )
end

# ─── 3. Hydration Strategies (:eager, :idle, :visible) ───

@island hydrate = :eager function AdvEagerIsland()
    c, set_c = create_signal(0)
    return Div(Button(:on_click => () -> set_c(c() + 1), "+"), Span(c))
end

@island hydrate = :idle function AdvIdleIsland()
    c, set_c = create_signal(0)
    return Div(Button(:on_click => () -> set_c(c() + 1), "+"), Span(c))
end

@island hydrate = :visible function AdvVisibleIsland()
    c, set_c = create_signal(0)
    return Div(Button(:on_click => () -> set_c(c() + 1), "+"), Span(c))
end

# ─── 4. Diamond Memo Caching (evaluate shared memo at most once per update) ───

mutable struct _MemoEvalCounter
    calls::Int64
end

const _DIAMOND_COUNTER = _MemoEvalCounter(Int64(0))

@noinline function _tracked_heavy(x::Int64)::Int64
    _DIAMOND_COUNTER.calls += Int64(1)
    return x * Int64(3) + Int64(1)
end

@island function AdvDiamondMemoIsland(; initial::Int = 2)
    x, set_x = create_signal(initial)
    base = create_memo(() -> _tracked_heavy(x()))
    left = create_memo(() -> base() + Int64(10))
    right = create_memo(() -> base() * Int64(2))
    evals = create_memo(
        () -> begin
            _ = left() + right()
            _DIAMOND_COUNTER.calls
        end,
    )
    return Div(
        Button(:id => "step-x", :on_click => () -> set_x(x() + 1), "step"),
        Span(:id => "out-left", left),
        Span(:id => "out-right", right),
        Span(:id => "out-base", base),
        Span(:id => "out-evals", evals),
    )
end

function _adv_find_free_port()
    server = Sockets.listen(Sockets.localhost, 0)
    _, port = Sockets.getsockname(server)
    close(server)
    return Int(port)
end

@testset "Adversarial Islands & v0.4.0 Features" begin
    @testset "Hydration Strategy Options (:eager | :idle | :visible)" begin
        Therapy.clear_island_prop_variants!()

        eager_html = render_to_string(AdvEagerIsland())
        idle_html = render_to_string(AdvIdleIsland())
        vis_html = render_to_string(AdvVisibleIsland())

        @test occursin("data-hydrate=\"eager\"", eager_html)
        @test !occursin("data-hydrate=", idle_html)
        @test occursin("data-hydrate=\"visible\"", vis_html)

        eager_res = compile_island(:AdvEagerIsland; optimize_wasm = true)
        idle_res = compile_island(:AdvIdleIsland; optimize_wasm = true)
        vis_res = compile_island(:AdvVisibleIsland; optimize_wasm = true)

        # :eager runs hydrate_* directly without requestIdleCallback or IntersectionObserver
        @test !occursin("requestIdleCallback", eager_res.js)
        @test !occursin("IntersectionObserver", eager_res.js)
        # :idle uses requestIdleCallback
        @test occursin("requestIdleCallback", idle_res.js)
        # :visible uses window.TherapyObserve / IntersectionObserver
        @test occursin("TherapyObserve", vis_res.js)
        @test occursin("IntersectionObserver", vis_res.js)

        # WasmTarget v0.7 native opt_level forwarding (:O3)
        o3_res = compile_island(:AdvEagerIsland; optimize_wasm = true, opt_level = :O3)
        @test o3_res.wasm_size > 0
        @test o3_res.wasm_bytes[1:4] == UInt8[0x00, 0x61, 0x73, 0x6d]
    end

    @testset "External .wasm + WebAssembly.instantiateStreaming" begin
        mktempdir() do tmpdir
            wasm_file = joinpath(tmpdir, "adveagerisland.wasm")
            res = compile_island(
                :AdvEagerIsland;
                optimize_wasm = true,
                wasm_out_path = wasm_file,
                wasm_url = "/_therapy/islands/adveagerisland.wasm",
            )
            @test isfile(wasm_file)
            bytes = read(wasm_file)
            @test length(bytes) == res.wasm_size
            @test bytes[1:4] == UInt8[0x00, 0x61, 0x73, 0x6d] # \0asm magic
            @test res.wasm_bytes == bytes
            @test occursin("WebAssembly.compileStreaming", res.js)
            @test occursin("WebAssembly.compile(", res.js)
            @test occursin("WebAssembly.instantiate(", res.js)
            @test occursin("window.__therapyWasmMods", res.js)
            @test occursin("/_therapy/islands/adveagerisland.wasm", res.js)
            @test !occursin("new Uint8Array([0,97,115,109", res.js)
            @test length(res.js) < 4096
        end
    end

    @testset "Multi-Word Bitset (Cap65 & Cap130), Mixed Sibling Text, & Memo Diamond (Node.js)" begin
        has_node = try
            success(`node --version`)
        catch
            false
        end

        if !has_node
            @info "node not available — skipping adversarial Node.js execution tests"
            @test_broken false
        else
            Therapy.clear_island_prop_variants!()
            _DIAMOND_COUNTER.calls = Int64(0)

            cap65_html = render_to_string(Cap65Island(initial = 1))
            cap130_html = render_to_string(Cap130Island(initial = 2))
            mixed_html = render_to_string(MixedSiblingTextIsland(initial = 10))
            diamond_html = render_to_string(AdvDiamondMemoIsland(initial = 2))

            # Verify SSR wrapped non-sole reactive children in dedicated spans without clobbering sibling text
            @test occursin("pi(<span data-hk=", mixed_html)
            @test occursin(") = <span data-hk=", mixed_html)

            cap65_res = compile_island(:Cap65Island; optimize_wasm = true)
            cap130_res = compile_island(:Cap130Island; optimize_wasm = true)
            mixed_res = compile_island(:MixedSiblingTextIsland; optimize_wasm = true)
            diamond_res = compile_island(:AdvDiamondMemoIsland; optimize_wasm = true)

            @test cap65_res.wasm_size > 0
            @test cap130_res.wasm_size > 0
            @test mixed_res.wasm_size > 0
            @test diamond_res.wasm_size > 0

            mktempdir() do tmpdir
                write(
                    joinpath(tmpdir, "runtime.js"),
                    Therapy.signal_runtime_js() * "\n" * Therapy.therapy_wasm_runtime_js(),
                )
                for (nm, html, res) in [
                        ("cap65island", cap65_html, cap65_res),
                        ("cap130island", cap130_html, cap130_res),
                        ("mixedsiblingtextisland", mixed_html, mixed_res),
                        ("advdiamondmemoisland", diamond_html, diamond_res),
                    ]
                    write(joinpath(tmpdir, "$nm.html"), html)
                    write(joinpath(tmpdir, "$nm.js"), res.js)
                end

                driver = raw"""
const fs = require("fs");
const path = require("path");
const dir = process.argv[2];

class DomNode {
  constructor(nodeType) { this.nodeType = nodeType; this.parentNode = null; this.childNodes = []; }
  get firstChild() { return this.childNodes[0] || null; }
  appendChild(c) { c.parentNode = this; this.childNodes.push(c); return c; }
}
class DomText extends DomNode {
  constructor(d) { super(3); this.data = String(d); }
  get textContent() { return this.data; }
  set textContent(v) { this.data = String(v); }
}
class DomFrag extends DomNode {
  constructor() { super(11); }
  get firstElementChild() { return this.childNodes.find(n => n.nodeType === 1) || null; }
}
class DomEl extends DomNode {
  constructor(tag) {
    super(1);
    this.tagName = tag.toUpperCase();
    this.attrs = {};
    this.dataset = {};
    this.style = { display: "" };
    this._listeners = {};
    this.value = "";
  }
  get id() { return this.attrs["id"] || ""; }
  get textContent() {
    return this.childNodes.map(c => c.nodeType === 3 ? c.data : (c.nodeType === 1 ? c.textContent : "")).join("");
  }
  set textContent(v) {
    for (const c of this.childNodes) c.parentNode = null;
    this.childNodes = v === "" ? [] : [new DomText(v)];
  }
  setAttribute(k, v) {
    const sv = String(v);
    this.attrs[k] = sv;
    if (k.startsWith("data-")) {
      const camel = k.slice(5).replace(/-([a-z])/g, (_, ch) => ch.toUpperCase());
      this.dataset[camel] = sv;
    }
  }
  getAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; }
  matches(sel) {
    if (sel.startsWith("#")) return this.id === sel.slice(1);
    if (sel.startsWith("[") && sel.endsWith("]")) {
      const inner = sel.slice(1, -1);
      const eq = inner.indexOf("=");
      if (eq < 0) return this.getAttribute(inner) !== null;
      return this.getAttribute(inner.slice(0, eq)) === inner.slice(eq + 1).replace(/^"|"$/g, "");
    }
    return this.tagName === sel.toUpperCase();
  }
  querySelector(sel) {
    const walk = (n) => {
      for (const c of n.childNodes) {
        if (c.nodeType === 1) {
          if (c.matches(sel)) return c;
          const hit = walk(c);
          if (hit) return hit;
        }
      }
      return null;
    };
    return walk(this);
  }
  addEventListener(ev, fn) { (this._listeners[ev] = this._listeners[ev] || []).push(fn); }
  dispatch(ev, target) {
    const e = { target };
    let cur = target;
    while (cur && cur.nodeType === 1) {
      for (const fn of (cur._listeners[ev] || [])) fn(e);
      cur = cur.parentNode;
    }
  }
}

function decodeEntities(s) {
  return s.replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
}
function parseHtml(html) {
  const root = new DomFrag();
  const stack = [root];
  let i = 0;
  const n = html.length;
  while (i < n) {
    if (html[i] === "<") {
      const gt = html.indexOf(">", i + 1);
      if (gt < 0) break;
      const inside = html.slice(i + 1, gt);
      if (inside.startsWith("/")) { if (stack.length > 1) stack.pop(); }
      else {
        const selfClose = inside.endsWith("/");
        const body = selfClose ? inside.slice(0, -1).trim() : inside.trim();
        const sp = body.search(/\s/);
        const tag = (sp < 0 ? body : body.slice(0, sp)).toLowerCase();
        const attrStr = sp < 0 ? "" : body.slice(sp + 1);
        const el = new DomEl(tag);
        const re = /([a-zA-Z0-9_:-]+)(?:="([^"]*)")?/g;
        let m;
        while ((m = re.exec(attrStr)) !== null) el.setAttribute(m[1], m[2] !== undefined ? decodeEntities(m[2]) : "");
        stack[stack.length - 1].appendChild(el);
        if (!selfClose && tag !== "input" && tag !== "br") stack.push(el);
      }
      i = gt + 1;
    } else {
      const next = html.indexOf("<", i);
      const txt = next < 0 ? html.slice(i) : html.slice(i, next);
      if (txt.length > 0) stack[stack.length - 1].appendChild(new DomText(decodeEntities(txt)));
      i = next < 0 ? n : next;
    }
  }
  return root;
}

globalThis.window = globalThis;
globalThis.document = {
  createElement: (t) => new DomEl(t),
  createDocumentFragment: () => new DomFrag(),
  querySelectorAll: () => [],
};
globalThis._therapyRouterHydrating = true;
eval(fs.readFileSync(path.join(dir, "runtime.js"), "utf8"));

async function mount(name) {
  const html = fs.readFileSync(path.join(dir, name + ".html"), "utf8");
  const js = fs.readFileSync(path.join(dir, name + ".js"), "utf8");
  const island = parseHtml(html).firstElementChild;
  document.querySelectorAll = (sel) =>
    sel.includes('data-component="' + name + '"') && !island.dataset.hydrated ? [island] : [];
  eval(js);
  window.TherapyHydrate[name]();
  await new Promise(r => setTimeout(r, 40));
  if (island.dataset.hydrated !== "true") throw new Error(name + " failed to hydrate");
  return island;
}

function assert(cond, msg) { if (!cond) throw new Error(msg); }

(async () => {
  // 1. Cap65Island (65 effects across 2 bitset words)
  let isl = await mount("cap65island");
  assert(isl.querySelector("#s1").textContent === "1", "cap65 init s1");
  assert(isl.querySelector("#s64").textContent === "1", "cap65 init s64");
  assert(isl.querySelector("#s65").textContent === "1", "cap65 init s65");
  isl.dispatch("click", isl.querySelector("#inc65"));
  for (let i = 1; i <= 65; i++) {
    assert(isl.querySelector("#s" + i).textContent === "2", "cap65 after click s" + i);
  }

  // 2. Cap130Island (130 effects across 3 bitset words)
  isl = await mount("cap130island");
  assert(isl.querySelector("#c1").textContent === "2", "cap130 init c1");
  assert(isl.querySelector("#c65").textContent === "2", "cap130 init c65");
  assert(isl.querySelector("#c128").textContent === "2", "cap130 init c128");
  assert(isl.querySelector("#c130").textContent === "2", "cap130 init c130");
  isl.dispatch("click", isl.querySelector("#inc130"));
  for (let i = 1; i <= 130; i++) {
    assert(isl.querySelector("#c" + i).textContent === "3", "cap130 after click c" + i);
  }

  // 3. MixedSiblingTextIsland: P("pi(", limit, ") = ", doubled)
  isl = await mount("mixedsiblingtextisland");
  assert(isl.querySelector("#formula").textContent === "pi(10) = 20", "mixed init: " + isl.querySelector("#formula").textContent);
  isl.dispatch("click", isl.querySelector("#bump-limit"));
  assert(isl.querySelector("#formula").textContent === "pi(11) = 22", "mixed +1: " + isl.querySelector("#formula").textContent);
  isl.dispatch("click", isl.querySelector("#bump-limit"));
  assert(isl.querySelector("#formula").textContent === "pi(12) = 24", "mixed +2: " + isl.querySelector("#formula").textContent);

  // 4. AdvDiamondMemoIsland: shared memo `base` evaluates EXACTLY ONCE per update!
  isl = await mount("advdiamondmemoisland");
  // initial x=2 -> base=7, left=17, right=14
  assert(isl.querySelector("#out-base").textContent === "7", "diamond init base");
  assert(isl.querySelector("#out-left").textContent === "17", "diamond init left");
  assert(isl.querySelector("#out-right").textContent === "14", "diamond init right");
  const e0 = Number(isl.querySelector("#out-evals").textContent);

  isl.dispatch("click", isl.querySelector("#step-x"));
  // x=3 -> base=10, left=20, right=20, exactly +1 evaluation (NOT +3!)
  assert(isl.querySelector("#out-base").textContent === "10", "diamond step1 base");
  assert(isl.querySelector("#out-left").textContent === "20", "diamond step1 left");
  assert(isl.querySelector("#out-right").textContent === "20", "diamond step1 right");
  const e1 = Number(isl.querySelector("#out-evals").textContent);
  assert(e1 - e0 === 1, "diamond step1 eval delta expected 1, got " + (e1 - e0));

  isl.dispatch("click", isl.querySelector("#step-x"));
  // x=4 -> base=13, left=23, right=26, exactly +1 evaluation (NOT +3!)
  assert(isl.querySelector("#out-base").textContent === "13", "diamond step2 base");
  assert(isl.querySelector("#out-left").textContent === "23", "diamond step2 left");
  assert(isl.querySelector("#out-right").textContent === "26", "diamond step2 right");
  const e2 = Number(isl.querySelector("#out-evals").textContent);
  assert(e2 - e1 === 1, "diamond step2 eval delta expected 1, got " + (e2 - e1));

  console.log("OK:ADV");
})().catch(e => {
  console.error(e);
  process.exit(1);
});
"""
                driver_path = joinpath(tmpdir, "adv_driver.js")
                write(driver_path, driver)
                out = readchomp(`node $driver_path $tmpdir`)
                @test out == "OK:ADV"
            end
        end
    end

    @testset "CLI --port/--host, First-Class App <head> Kwargs, & Pure-Julia preview() Server" begin
        # CLI flag parsers
        @test Therapy._cli_parse_port(["preview", "--port", "4175"], 8080) == 4175
        @test Therapy._cli_parse_port(["dev", "--port=9090"], 8080) == 9090
        @test Therapy._cli_parse_port(["run", "-p", "3030"], 8080) == 3030
        @test Therapy._cli_parse_port(["preview"], 8080) == 8080
        @test Therapy._cli_parse_host(["preview", "--host", "0.0.0.0"], "127.0.0.1") ==
            "0.0.0.0"
        @test Therapy._cli_parse_host(["dev", "--host=localhost"], "127.0.0.1") ==
            "localhost"
        @test Therapy._cli_parse_host(["dev"], "127.0.0.1") == "127.0.0.1"

        # Build a miniature app with favicon, head_extra, prism_languages, base_path, and an @island
        mktempdir() do tmpdir
            routes_dir = joinpath(tmpdir, "routes")
            components_dir = joinpath(tmpdir, "components")
            dist_dir = joinpath(tmpdir, "dist")
            mkpath(routes_dir)
            mkpath(components_dir)

            write(
                joinpath(components_dir, "PreviewCounter.jl"),
                """
                @island hydrate = :eager function PreviewCounter()
                    c, set_c = create_signal(0)
                    return Div(Button(:on_click => () -> set_c(c() + 1), "+"), Span(c))
                end
                """,
            )

            write(
                joinpath(routes_dir, "index.jl"),
                """
                function IndexPage()
                    Div(H1("Preview Test"), PreviewCounter())
                end
                IndexPage
                """,
            )

            app = App(
                routes_dir = routes_dir,
                components_dir = components_dir,
                title = "Preview App",
                output_dir = dist_dir,
                base_path = "/my-app",
                favicon = "data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%3E%3C/svg%3E",
                head_extra = """<meta name="x-therapy-v040" content="verified">""",
                prism_languages = ["julia", "bash", "json"],
                tailwind = false,
            )

            build(app; optimize_wasm = true)

            index_html = read(joinpath(dist_dir, "index.html"), String)
            @test occursin("rel=\"icon\"", index_html)
            @test occursin("data:image/svg+xml", index_html)
            @test occursin("x-therapy-v040", index_html)
            @test occursin("prism-json.min.js", index_html)
            @test occursin("WebAssembly.compileStreaming", index_html)
            @test occursin("WebAssembly.compile(", index_html)
            @test occursin("WebAssembly.instantiate(", index_html)
            @test occursin("/my-app/_therapy/islands/previewcounter.wasm", index_html)

            wasm_path = joinpath(dist_dir, "_therapy", "islands", "previewcounter.wasm")
            @test isfile(wasm_path)
            @test read(wasm_path)[1:4] == UInt8[0x00, 0x61, 0x73, 0x6d]

            # Start pure-Julia preview() server and test HTTP 200 + application/wasm MIME
            port = _adv_find_free_port()
            server, _ = Therapy.preview(app; port = port, host = "127.0.0.1", async = true)
            try
                sleep(0.25)

                # Root redirects to base_path
                r_redir = HTTP.get(
                    "http://127.0.0.1:$port/";
                    redirect = false,
                    status_exception = false,
                )
                @test r_redir.status == 302
                @test HTTP.header(r_redir, "Location") == "/my-app/"

                # Base path index serves HTML with head_extra
                r_index = HTTP.get("http://127.0.0.1:$port/my-app/")
                @test r_index.status == 200
                @test occursin("text/html", HTTP.header(r_index, "Content-Type"))
                @test occursin("x-therapy-v040", String(r_index.body))

                # External .wasm serves HTTP 200 with application/wasm MIME
                r_wasm = HTTP.get(
                    "http://127.0.0.1:$port/my-app/_therapy/islands/previewcounter.wasm",
                )
                @test r_wasm.status == 200
                @test occursin("application/wasm", HTTP.header(r_wasm, "Content-Type"))
                @test r_wasm.body[1:4] == UInt8[0x00, 0x61, 0x73, 0x6d]
            finally
                close(server)
            end
        end
    end
end
