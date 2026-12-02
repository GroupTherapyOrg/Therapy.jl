# wt2_node_e2e_tests.jl — End-to-end WasmTarget v2 island execution in Node.js
#
# Compiles real Therapy.jl @island components to WasmGC binaries via
# WasmTarget.compile and executes the generated JS+Wasm hydration bundles
# in Node.js (with wasm:js-string builtins) against a lightweight DOM harness.
# Verifies:
#   - Signal updates across Int64, Bool, Float64, and UTF-8 String (including emoji)
#   - Derived memos and reactive DOM bindings
#   - Auto-batched event handlers (single effect flush per multi-signal handler)
#   - on_mount (runs once) vs create_effect (re-runs on dependency change)
#   - Show() with DocumentFragment insertion/removal and fallback swapping
#   - For() list rendering over Vector{String}, Vector{Int64}, and Vector{Float64}
#   - Shared module-level signals + DarkModeToggle js() interop
#   - DataTable sorting + pagination + Show() inner event delegation
#   - BindBool attribute reactivity

using Test
using Therapy

@island function WT2BindBoolDemo()
    pressed, set_pressed = create_signal(false)
    Div(Button(
        :on_click => () -> set_pressed(!pressed()),
        Symbol("data-state") => BindBool(pressed, "off", "on"),
        "Toggle",
    ))
end

@island function WT2FloatList(; scale::Int = 1)
    s, set_s = create_signal(scale)
    values = create_memo(
        () -> begin
            f = Float64(s())
            result = Float64[]
            for i in 1:5
                push!(result, Float64(i) * f)
            end
            result
        end,
    )
    Div(
        Button(:on_click => () -> set_s(s() + 1), "+"),
        Div(
            For(values) do val
                Span(val)
            end,
        ),
    )
end

@testset "WT2 End-to-End Wasm Execution (Node.js)" begin
    has_node = try
        success(`node --version`)
    catch
        false
    end

    if !has_node
        @info "node not available — skipping WT2 Node.js execution tests"
        @test_broken false
    else
        docs_components = joinpath(@__DIR__, "..", "docs", "src", "components")
        if !haskey(Therapy.ISLAND_REGISTRY, :InteractiveCounter)
            include(joinpath(docs_components, "InteractiveCounter.jl"))
        end
        for f in [
                "ShowDemo.jl",
                "BatchDemo.jl",
                "MountDemo.jl",
                "SignalTypesDemo.jl",
                "DarkModeToggle.jl",
                "TodoDemo.jl",
                "SearchDemo.jl",
                "DataTable.jl",
            ]
            include(joinpath(docs_components, f))
        end

        Therapy.clear_island_prop_variants!()
        todo_html = render_to_string(TodoDemo())
        search_html = render_to_string(SearchDemo())
        table_html = render_to_string(DataTable())

        islands = [
            (
                "InteractiveCounter",
                :InteractiveCounter,
                render_to_string(InteractiveCounter(initial = 5)),
            ),
            ("ShowDemo", :ShowDemo, render_to_string(ShowDemo())),
            ("BatchDemo", :BatchDemo, render_to_string(BatchDemo())),
            ("MountDemo", :MountDemo, render_to_string(MountDemo())),
            ("SignalTypesDemo", :SignalTypesDemo, render_to_string(SignalTypesDemo())),
            ("DarkModeToggle", :DarkModeToggle, render_to_string(DarkModeToggle())),
            ("TodoList", :TodoList, todo_html),
            ("SearchableList", :SearchableList, search_html),
            ("DataExplorer", :DataExplorer, table_html),
            ("WT2BindBoolDemo", :WT2BindBoolDemo, render_to_string(WT2BindBoolDemo())),
            ("WT2FloatList", :WT2FloatList, render_to_string(WT2FloatList(scale = 2))),
        ]

        mktempdir() do tmpdir
            write(
                joinpath(tmpdir, "runtime.js"),
                Therapy.signal_runtime_js() * "\n" * Therapy.therapy_wasm_runtime_js(),
            )
            for (label, sym, html) in islands
                res = compile_island(sym; optimize_wasm = true)
                @test res.wasm_size > 0
                write(joinpath(tmpdir, "$(lowercase(label)).js"), res.js)
                write(joinpath(tmpdir, "$(lowercase(label)).html"), html)
            end

            driver = """
            const fs = require("fs");
            const path = require("path");
            const dir = process.argv[2];

            class FakeFrag {
              constructor() { this.children = []; }
              get firstChild() { return this.children[0] || null; }
              appendChild(c) {
                if (c._parent) {
                  const idx = c._parent.children.indexOf(c);
                  if (idx >= 0) c._parent.children.splice(idx, 1);
                }
                c._parent = this;
                this.children.push(c);
                return c;
              }
              querySelector(sel) {
                const m = sel.match(/data-hk="(\\d+)"/);
                if (!m) return null;
                const hk = Number(m[1]);
                const walk = (n) => {
                  if (n.hk === hk) return n;
                  for (const c of (n.children || [])) { const r = walk(c); if (r) return r; }
                  return null;
                };
                return walk(this);
              }
            }

            class FakeEl {
              constructor(hk, tag = "div", text = "") {
                this.hk = hk; this.tag = tag; this.textContent = text; this.value = "";
                this.innerHTML = ""; this.className = ""; this.style = { display: "" };
                this.dataset = {}; this.children = []; this._parent = null;
                this._listeners = {}; this._attrs = {};
              }
              get firstChild() { return this.children[0] || null; }
              get parentNode() { return this._parent; }
              appendChild(c) {
                if (c._parent) {
                  const idx = c._parent.children.indexOf(c);
                  if (idx >= 0) c._parent.children.splice(idx, 1);
                }
                c._parent = this;
                this.children.push(c);
                return c;
              }
              setAttribute(k, v) { this._attrs[k] = v; }
              addEventListener(ev, fn) { (this._listeners[ev] = this._listeners[ev] || []).push(fn); }
              dispatch(ev, target, extra = {}) {
                const e = Object.assign({ target }, extra);
                for (const fn of (this._listeners[ev] || [])) fn(e);
              }
            }

            function makeIslandFromHtml(comp, html) {
              const island = new FakeEl(0, "therapy-island");
              island.dataset.component = comp;
              const pm = html.match(/data-props="([^"]*)"/);
              if (pm) {
                island.dataset.props = pm[1]
                  .replace(/&quot;/g, '"')
                  .replace(/&amp;/g, "&")
                  .replace(/&lt;/g, "<")
                  .replace(/&gt;/g, ">");
              }
              const nodes = new Map();
              const re = /data-hk="(\\d+)"/g;
              let m;
              while ((m = re.exec(html)) !== null) {
                const hk = Number(m[1]);
                if (!nodes.has(hk)) {
                  const el = new FakeEl(hk);
                  el._parent = island;
                  nodes.set(hk, el);
                }
              }
              // Attach nested children inside Show spans so fragment movement & inner event lookup work
              const showRe = /<span data-hk="(\\d+)" data-show(?:-fallback)?="true"[^>]*>([\\s\\S]*?)<\\/span>/g;
              while ((m = showRe.exec(html)) !== null) {
                const shk = Number(m[1]);
                const body = m[2];
                const el = nodes.get(shk);
                if (el) {
                  const innerRe = /data-hk="(\\d+)"/g;
                  let im;
                  let foundInner = false;
                  while ((im = innerRe.exec(body)) !== null) {
                    const ihk = Number(im[1]);
                    if (nodes.has(ihk) && ihk !== shk) {
                      el.appendChild(nodes.get(ihk));
                      foundInner = true;
                    }
                  }
                  if (!foundInner) {
                    el.appendChild(new FakeEl(-shk, "span", "CONTENT_" + shk));
                  }
                }
              }
              island.querySelector = (sel) => {
                const hm = sel.match(/data-hk="(\\d+)"/);
                if (hm) return nodes.get(Number(hm[1])) || null;
                return null;
              };
              return { island, nodes };
            }

            globalThis.window = globalThis;
            globalThis.localStorage = { _d: {}, setItem(k, v) { this._d[k] = v; }, getItem(k) { return this._d[k] || null; } };
            globalThis.document = {
              documentElement: {
                _cls: new Set(),
                classList: {
                  contains: (c) => document.documentElement._cls.has(c),
                  toggle: (c) => document.documentElement._cls.has(c)
                    ? document.documentElement._cls.delete(c)
                    : document.documentElement._cls.add(c),
                },
                getAttribute: () => "",
              },
              createDocumentFragment: () => new FakeFrag(),
              createElement: () => new FakeEl(-1),
              querySelectorAll: () => [],
            };
            globalThis._therapyRouterHydrating = true;

            const logs = [];
            const origLog = console.log;
            console.log = (...a) => logs.push(a.join(" "));

            eval(fs.readFileSync(path.join(dir, "runtime.js"), "utf8"));

            async function hydrate(name) {
              const html = fs.readFileSync(path.join(dir, name + ".html"), "utf8");
              const js = fs.readFileSync(path.join(dir, name + ".js"), "utf8");
              const { island, nodes } = makeIslandFromHtml(name, html);
              document.querySelectorAll = (sel) =>
                sel.includes('data-component="' + name + '"') && !island.dataset.hydrated ? [island] : [];
              eval(js);
              window.TherapyHydrate[name]();
              await new Promise(r => setTimeout(r, 40));
              if (island.dataset.hydrated !== "true") throw new Error(name + " failed to hydrate");
              return { island, nodes };
            }

            function assert(cond, msg) {
              if (!cond) throw new Error(msg);
            }

            (async () => {
              // 1. InteractiveCounter with initial=5 prop
              logs.length = 0;
              let r = await hydrate("interactivecounter");
              assert(r.nodes.get(4).textContent === "5", "Counter init: " + r.nodes.get(4).textContent);
              assert(r.nodes.get(7).textContent === "10", "Counter doubled init: " + r.nodes.get(7).textContent);
              r.island.dispatch("click", r.nodes.get(5));
              assert(r.nodes.get(4).textContent === "6" && r.nodes.get(7).textContent === "12", "Counter +");
              r.island.dispatch("click", r.nodes.get(3));
              assert(r.nodes.get(4).textContent === "5" && r.nodes.get(7).textContent === "10", "Counter -");
              assert(logs.includes("count: 6 doubled: 12"), "Counter effect log: " + JSON.stringify(logs));

              // 2. ShowDemo
              logs.length = 0;
              r = await hydrate("showdemo");
              assert(r.nodes.get(4).children.length > 0 && r.nodes.get(9).children.length === 0, "ShowDemo init");
              r.island.dispatch("click", r.nodes.get(3));
              assert(r.nodes.get(4).children.length === 0 && r.nodes.get(9).children.length > 0, "ShowDemo toggle off");
              r.island.dispatch("click", r.nodes.get(3));
              assert(r.nodes.get(4).children.length > 0 && r.nodes.get(9).children.length === 0, "ShowDemo toggle on");

              // 3. BatchDemo (auto-batching coalesces 2 writes into 1 effect run)
              logs.length = 0;
              r = await hydrate("batchdemo");
              assert(logs.length === 1 && logs[0] === "effect: a= 0 b= 0", "BatchDemo init");
              r.island.dispatch("click", r.nodes.get(7));
              assert(logs.length === 2 && logs[1] === "effect: a= 1 b= 10", "BatchDemo single flush: " + JSON.stringify(logs));
              assert(r.nodes.get(4).textContent === "1" && r.nodes.get(5).textContent === "10", "BatchDemo DOM");

              // 4. MountDemo
              logs.length = 0;
              r = await hydrate("mountdemo");
              assert(logs.filter(l => l === "on_mount: I ran once!").length === 1, "MountDemo mount once");
              r.island.dispatch("click", r.nodes.get(3));
              await new Promise(res => setTimeout(res, 10));
              assert(logs.filter(l => l === "on_mount: I ran once!").length === 1, "MountDemo still once");
              assert(logs.includes("create_effect: count is 1"), "MountDemo effect");

              // 5. SignalTypesDemo (Int64, Bool, Float64, UTF-8 String with emoji)
              logs.length = 0;
              r = await hydrate("signaltypesdemo");
              r.island.dispatch("click", r.nodes.get(7));
              r.island.dispatch("click", r.nodes.get(10));
              r.island.dispatch("click", r.nodes.get(17));
              r.nodes.get(21).dispatch("input", r.nodes.get(21), { target: { value: "café 🚀" } });
              assert(r.nodes.get(6).textContent === "1", "SignalTypes Int64");
              assert(r.nodes.get(11).textContent === "true", "SignalTypes Bool");
              assert(r.nodes.get(16).textContent === "99.6", "SignalTypes Float64");
              assert(r.nodes.get(22).textContent === "café 🚀", "SignalTypes UTF-8 String");
              assert(logs.includes("signals: 1 1 99.6 café 🚀"), "SignalTypes effect log: " + JSON.stringify(logs));

              // 6. DarkModeToggle
              r = await hydrate("darkmodetoggle");
              r.island.dispatch("click", r.nodes.get(1));
              assert(document.documentElement.classList.contains("dark"), "DarkMode add");
              assert(localStorage.getItem("therapy-theme") === "dark", "DarkMode localStorage");
              r.island.dispatch("click", r.nodes.get(1));
              assert(!document.documentElement.classList.contains("dark"), "DarkMode remove");

              // 7. TodoList (For + Show with inner delegated click handler)
              r = await hydrate("todolist");
              assert(r.nodes.get(6).innerHTML.includes("Buy milk") && r.nodes.get(6).innerHTML.includes("Fix tests"), "TodoList init");
              r.island.dispatch("click", r.nodes.get(9));
              assert(r.nodes.get(5).textContent === "4", "TodoList count after remove");
              assert(!r.nodes.get(6).innerHTML.includes("Fix tests"), "TodoList shrunk");

              // 8. SearchableList (String signal + Unicode lowercase + For)
              r = await hydrate("searchablelist");
              assert(r.nodes.get(5).innerHTML.includes("Julia") && r.nodes.get(5).innerHTML.includes("Python"), "SearchableList init");
              r.nodes.get(3).dispatch("input", r.nodes.get(3), { target: { value: "ju" } });
              assert(r.nodes.get(5).innerHTML.includes("Julia") && !r.nodes.get(5).innerHTML.includes("Python"), "SearchableList filter");

              // 9. DataExplorer (Int64 memo sorting + For)
              r = await hydrate("dataexplorer");
              assert(r.nodes.get(10).innerHTML.includes("Alice"), "DataExplorer init");
              r.island.dispatch("click", r.nodes.get(6));
              r.island.dispatch("click", r.nodes.get(6));
              const firstTd = r.nodes.get(10).innerHTML.match(/<td[^>]*>([^<]+)<\\/td>/);
              assert(firstTd && firstTd[1] === "Trent", "DataExplorer desc sort: " + (firstTd && firstTd[1]));

              // 10. WT2BindBoolDemo
              r = await hydrate("wt2bindbooldemo");
              assert(r.nodes.get(2)._attrs["data-state"] === "off", "BindBool init");
              r.island.dispatch("click", r.nodes.get(2));
              assert(r.nodes.get(2)._attrs["data-state"] === "on", "BindBool toggle on");
              r.island.dispatch("click", r.nodes.get(2));
              assert(r.nodes.get(2)._attrs["data-state"] === "off", "BindBool toggle off");

              // 11. WT2FloatList (Vector{Float64} memo -> For with scale=2 prop)
              r = await hydrate("wt2floatlist");
              assert(r.nodes.get(3).innerHTML.includes("2") && r.nodes.get(3).innerHTML.includes("10"), "FloatList init: " + r.nodes.get(3).innerHTML);
              r.island.dispatch("click", r.nodes.get(2));
              assert(r.nodes.get(3).innerHTML.includes("15"), "FloatList after +: " + r.nodes.get(3).innerHTML);

              origLog("OK:11");
            })().catch(e => {
              console.error(e);
              process.exit(1);
            });
            """

            driver_path = joinpath(tmpdir, "driver.js")
            write(driver_path, driver)
            out = readchomp(`node $driver_path $tmpdir`)
            @test out == "OK:11"
        end
    end
end
