# test_keyed_for_fuzz.jl — Permanent Seeded Differential Fuzzer for Keyed For()
#
# Executes hundreds of randomized list mutations (create, replace, append,
# partial_update, multibyte UTF-8/Emoji update, swap, Fisher-Yates shuffle,
# reverse, clear, delegated select, delegated remove) on compiled WasmGC
# @island components in Node.js and compares EVERY step against an independent
# reference Julia list model.
#
# Invariants verified on EVERY operation:
#   1. Exact row count & ordering
#   2. Exact DOM text for every slot (including multibyte UTF-8 / Emoji / CJK)
#   3. Exact `tr.danger` / `tr.active` selection state via create_selector + BindClass
#   4. Strict keyed DOM node identity:
#      - 0 spuriously recreated <tr> nodes for surviving keys
#      - 0 recycled <tr> nodes for newly introduced disjoint keys
#   5. Direct `_ForItemRef` closure captures (`() -> remove(row.id)`) without manual `rid = row.id`
#   6. Generalized multi-slot structs (N text + class/attribute slots)

using Test
using Therapy

# ─── Island 1: Single-slot keyed list with direct row.id captures + UTF-8 ───

struct FuzzRow
    id::Int64
    label::String
end

const _FUZZ_WORDS = String[
    "alpha",
    "beta",
    "gamma",
    "delta",
    "café",
    "naïve",
    "über",
    "🚀 launch",
    "日本語",
    "✨ sparkle",
    "résumé 🎉",
    "αβγδ",
]

mutable struct _FuzzRngState
    rng::UInt64
    next_id::Int64
end

const _FUZZ_RNG = _FuzzRngState(UInt64(0x9e3779b97f4a7c15), Int64(1))

@inline function _fuzz_rand(max::Int)::Int
    x = _FUZZ_RNG.rng
    x = xor(x, x >> 12)
    x = xor(x, x << 25)
    x = xor(x, x >> 27)
    _FUZZ_RNG.rng = x
    r = (x * UInt64(0x2545F4914F6CDD1D)) >> 32
    return Int(r % UInt64(max)) + 1
end

function _fuzz_make_rows(count::Int)::Vector{FuzzRow}
    out = Vector{FuzzRow}(undef, count)
    nw = length(_FUZZ_WORDS)
    id = _FUZZ_RNG.next_id
    i = 1
    while i <= count
        w1 = _FUZZ_WORDS[_fuzz_rand(nw)]
        w2 = _FUZZ_WORDS[_fuzz_rand(nw)]
        out[i] = FuzzRow(id, w1 * " " * w2)
        id += Int64(1)
        i += 1
    end
    _FUZZ_RNG.next_id = id
    return out
end

@island function FuzzKeyedList()
    rows, set_rows = create_signal(FuzzRow[])
    selected, set_selected = create_signal(Int64(0))
    is_selected = create_selector(selected)
    seed_sig, set_seed = create_signal(Int64(1))

    reset_seed = () -> begin
        _FUZZ_RNG.rng = reinterpret(UInt64, seed_sig()) * UInt64(0x9e3779b97f4a7c15)
        if _FUZZ_RNG.rng == UInt64(0)
            _FUZZ_RNG.rng = UInt64(0x9e3779b97f4a7c15)
        end
        _FUZZ_RNG.next_id = Int64(1)
        set_rows(FuzzRow[])
        set_selected(Int64(0))
    end

    op_create = () -> begin
        n = _fuzz_rand(25) + 5
        set_rows(_fuzz_make_rows(n))
    end

    op_replace = () -> begin
        n = _fuzz_rand(20) + 3
        set_rows(_fuzz_make_rows(n))
    end

    op_append = () -> begin
        cur = rows()
        extra = _fuzz_make_rows(_fuzz_rand(10) + 1)
        n1 = length(cur)
        n2 = length(extra)
        out = Vector{FuzzRow}(undef, n1 + n2)
        i = 1
        while i <= n1
            out[i] = cur[i]
            i += 1
        end
        j = 1
        while j <= n2
            out[n1 + j] = extra[j]
            j += 1
        end
        set_rows(out)
    end

    op_partial_update = () -> begin
        cur = rows()
        n = length(cur)
        out = Vector{FuzzRow}(undef, n)
        i = 1
        while i <= n
            r = cur[i]
            if (i - 1) % 3 == 0
                out[i] = FuzzRow(r.id, r.label * " !!!")
            else
                out[i] = r
            end
            i += 1
        end
        set_rows(out)
    end

    op_utf8_update = () -> begin
        cur = rows()
        n = length(cur)
        nw = length(_FUZZ_WORDS)
        out = Vector{FuzzRow}(undef, n)
        i = 1
        while i <= n
            r = cur[i]
            if (i - 1) % 2 == 0
                out[i] = FuzzRow(r.id, _FUZZ_WORDS[_fuzz_rand(nw)] * " 🌊 東京")
            else
                out[i] = r
            end
            i += 1
        end
        set_rows(out)
    end

    op_swap = () -> begin
        cur = rows()
        n = length(cur)
        if n >= 2
            a = _fuzz_rand(n)
            b = _fuzz_rand(n)
            if a == b
                b = a == n ? 1 : a + 1
            end
            out = Vector{FuzzRow}(undef, n)
            i = 1
            while i <= n
                out[i] = cur[i]
                i += 1
            end
            tmp = out[a]
            out[a] = out[b]
            out[b] = tmp
            set_rows(out)
        end
    end

    op_shuffle = () -> begin
        cur = rows()
        n = length(cur)
        if n >= 2
            out = Vector{FuzzRow}(undef, n)
            i = 1
            while i <= n
                out[i] = cur[i]
                i += 1
            end
            i = n
            while i >= 2
                j = _fuzz_rand(i)
                tmp = out[i]
                out[i] = out[j]
                out[j] = tmp
                i -= 1
            end
            set_rows(out)
        end
    end

    op_reverse = () -> begin
        cur = rows()
        n = length(cur)
        out = Vector{FuzzRow}(undef, n)
        i = 1
        while i <= n
            out[i] = cur[n - i + 1]
            i += 1
        end
        set_rows(out)
    end

    op_clear = () -> begin
        set_rows(FuzzRow[])
        set_selected(Int64(0))
    end

    remove_row = (target_id::Int64) -> begin
        cur = rows()
        n = length(cur)
        pos = 0
        i = 1
        while i <= n
            if cur[i].id == target_id
                pos = i
                break
            end
            i += 1
        end
        if pos > 0
            out = Vector{FuzzRow}(undef, n - 1)
            i = 1
            while i < pos
                out[i] = cur[i]
                i += 1
            end
            i = pos + 1
            while i <= n
                out[i - 1] = cur[i]
                i += 1
            end
            set_rows(out)
            if selected() == target_id
                set_selected(Int64(0))
            end
        end
    end

    return Div(
        Input(
            :id => "seed-in",
            :type => "number",
            :value => seed_sig,
            :on_input => set_seed,
        ),
        Button(:id => "op-reset", :on_click => reset_seed, "reset"),
        Button(:id => "op-create", :on_click => op_create, "create"),
        Button(:id => "op-replace", :on_click => op_replace, "replace"),
        Button(:id => "op-append", :on_click => op_append, "append"),
        Button(:id => "op-partial", :on_click => op_partial_update, "partial"),
        Button(:id => "op-utf8", :on_click => op_utf8_update, "utf8"),
        Button(:id => "op-swap", :on_click => op_swap, "swap"),
        Button(:id => "op-shuffle", :on_click => op_shuffle, "shuffle"),
        Button(:id => "op-reverse", :on_click => op_reverse, "reverse"),
        Button(:id => "op-clear", :on_click => op_clear, "clear"),
        Table(Tbody(
            # Direct row.id capture (no `rid = row.id` binding needed in v0.4.0!)
            For(rows; key = r -> r.id) do row
                Tr(
                    :class => BindClass(is_selected, row.id, "danger", ""),
                    Td(row.id),
                    Td(A(:on_click => () -> set_selected(row.id), row.label)),
                    Td(A(:on_click => () -> remove_row(row.id), "x")),
                )
            end,
        )),
    )
end

# ─── Island 2: Multi-slot keyed struct (N dynamic text + class + attr slots) ───

struct MultiSlotRow
    id::Int64
    name::String
    score::Int64
    badge::String
    flag::Bool
end

@island function FuzzMultiSlotList()
    rows, set_rows = create_signal(MultiSlotRow[])
    selected, set_selected = create_signal(Int64(0))
    is_selected = create_selector(selected)

    seed_rows = () -> begin
        set_rows(MultiSlotRow[
            MultiSlotRow(Int64(1), "Alpha 🚀", Int64(10), "badge-a", true),
            MultiSlotRow(Int64(2), "Beta 日本語", Int64(20), "badge-b", false),
            MultiSlotRow(Int64(3), "Gamma café", Int64(30), "badge-c", true),
            MultiSlotRow(Int64(4), "Delta ✨", Int64(40), "badge-d", false),
        ])
    end

    bump_row = (target_id::Int64) -> begin
        cur = rows()
        n = length(cur)
        out = Vector{MultiSlotRow}(undef, n)
        i = 1
        while i <= n
            r = cur[i]
            if r.id == target_id
                out[i] = MultiSlotRow(
                    r.id,
                    r.name * "+",
                    r.score + Int64(5),
                    r.flag ? "badge-off" : "badge-on",
                    !r.flag,
                )
            else
                out[i] = r
            end
            i += 1
        end
        set_rows(out)
    end

    reverse_multi = () -> begin
        cur = rows()
        n = length(cur)
        out = Vector{MultiSlotRow}(undef, n)
        i = 1
        while i <= n
            out[i] = cur[n - i + 1]
            i += 1
        end
        set_rows(out)
    end

    return Div(
        Button(:id => "ms-seed", :on_click => seed_rows, "seed"),
        Button(:id => "ms-reverse", :on_click => reverse_multi, "reverse"),
        Table(Tbody(
            For(rows; key = r -> r.id) do row
                Tr(
                    :class => BindClass(is_selected, row.id, "active", ""),
                    Td(row.id),
                    Td(A(:on_click => () -> set_selected(row.id), row.name)),
                    Td(row.score),
                    Td(Span(:class => row.badge, :title => row.badge, row.badge)),
                    Td(row.flag),
                    Td(Button(:on_click => () -> bump_row(row.id), "+5")),
                )
            end,
        )),
    )
end

# ─── Independent Julia Reference Model for Differential Verification ───

mutable struct _RefModel
    rng::UInt64
    next_id::Int64
    rows::Vector{FuzzRow}
    selected::Int64
end

function _ref_rand!(m::_RefModel, max::Int)::Int
    x = m.rng
    x = xor(x, x >> 12)
    x = xor(x, x << 25)
    x = xor(x, x >> 27)
    m.rng = x
    r = (x * UInt64(0x2545F4914F6CDD1D)) >> 32
    return Int(r % UInt64(max)) + 1
end

function _ref_make_rows!(m::_RefModel, count::Int)::Vector{FuzzRow}
    out = Vector{FuzzRow}(undef, count)
    nw = length(_FUZZ_WORDS)
    for i in 1:count
        w1 = _FUZZ_WORDS[_ref_rand!(m, nw)]
        w2 = _FUZZ_WORDS[_ref_rand!(m, nw)]
        out[i] = FuzzRow(m.next_id, w1 * " " * w2)
        m.next_id += Int64(1)
    end
    return out
end

function _generate_fuzz_trace(seed::Int64, n_steps::Int)
    # Deterministic operation schedule generator (independent PRNG stream)
    sched = UInt64(seed) * UInt64(0xd1b54a32d192ed03) + UInt64(1)
    next_sched = () -> begin
        sched = xor(sched, sched >> 12)
        sched = xor(sched, sched << 25)
        sched = xor(sched, sched >> 27)
        return (sched * UInt64(0x2545F4914F6CDD1D)) >> 32
    end

    init_rng = reinterpret(UInt64, seed) * UInt64(0x9e3779b97f4a7c15)
    init_rng == 0 && (init_rng = UInt64(0x9e3779b97f4a7c15))
    m = _RefModel(init_rng, Int64(1), FuzzRow[], Int64(0))

    ops = String[
        "create",
        "replace",
        "append",
        "partial",
        "utf8",
        "swap",
        "shuffle",
        "reverse",
        "clear",
        "select",
        "remove",
    ]
    trace = Vector{Dict{String, Any}}()

    for step in 1:n_steps
        op = if step == 1 || (isempty(m.rows) && (next_sched() % 3 != 0))
            "create"
        else
            ops[Int(next_sched() % length(ops)) + 1]
        end

        pos_0based = -1
        if op == "create"
            n = _ref_rand!(m, 25) + 5
            m.rows = _ref_make_rows!(m, n)
        elseif op == "replace"
            n = _ref_rand!(m, 20) + 3
            m.rows = _ref_make_rows!(m, n)
        elseif op == "append"
            extra = _ref_make_rows!(m, _ref_rand!(m, 10) + 1)
            append!(m.rows, extra)
        elseif op == "partial"
            for i in 1:length(m.rows)
                if (i - 1) % 3 == 0
                    m.rows[i] = FuzzRow(m.rows[i].id, m.rows[i].label * " !!!")
                end
            end
        elseif op == "utf8"
            nw = length(_FUZZ_WORDS)
            for i in 1:length(m.rows)
                if (i - 1) % 2 == 0
                    m.rows[i] = FuzzRow(
                        m.rows[i].id,
                        _FUZZ_WORDS[_ref_rand!(m, nw)] * " 🌊 東京",
                    )
                end
            end
        elseif op == "swap"
            n = length(m.rows)
            if n >= 2
                a = _ref_rand!(m, n)
                b = _ref_rand!(m, n)
                if a == b
                    b = a == n ? 1 : a + 1
                end
                m.rows[a], m.rows[b] = m.rows[b], m.rows[a]
            end
        elseif op == "shuffle"
            n = length(m.rows)
            for i in n:-1:2
                j = _ref_rand!(m, i)
                m.rows[i], m.rows[j] = m.rows[j], m.rows[i]
            end
        elseif op == "reverse"
            reverse!(m.rows)
        elseif op == "clear"
            empty!(m.rows)
            m.selected = Int64(0)
        elseif op == "select"
            if !isempty(m.rows)
                pos_0based = Int(next_sched() % length(m.rows))
                m.selected = m.rows[pos_0based + 1].id
            end
        elseif op == "remove"
            if !isempty(m.rows)
                pos_0based = Int(next_sched() % length(m.rows))
                rid = m.rows[pos_0based + 1].id
                deleteat!(m.rows, pos_0based + 1)
                if m.selected == rid
                    m.selected = Int64(0)
                end
            end
        end

        push!(
            trace,
            Dict{String, Any}(
                "step" => step,
                "op" => op,
                "pos" => pos_0based,
                "selected" => m.selected,
                "rows" => [
                    Dict{String, Any}("id" => r.id, "label" => r.label)
                    for r in m.rows
                ],
            ),
        )
    end
    return trace
end

@testset "Keyed For() Differential Fuzzer (Node.js DOM Identity & Multi-Slot)" begin
    has_node = try
        success(`node --version`)
    catch
        false
    end

    if !has_node
        @info "node not available — skipping keyed For() differential fuzzer"
        @test_broken false
    else
        Therapy.clear_island_prop_variants!()
        fuzz_html = render_to_string(FuzzKeyedList())
        multi_html = render_to_string(FuzzMultiSlotList())

        # Compile BOTH general per-row (`batch_for=false`) and batched (`batch_for=true`) variants!
        fuzz_res_batched = compile_island(
            :FuzzKeyedList;
            optimize_wasm = true,
            batch_for = true,
        )
        fuzz_res_perrow = compile_island(
            :FuzzKeyedList;
            optimize_wasm = true,
            batch_for = false,
        )
        multi_res = compile_island(:FuzzMultiSlotList; optimize_wasm = true)

        @test fuzz_res_batched.wasm_size > 0
        @test fuzz_res_perrow.wasm_size > 0
        @test multi_res.wasm_size > 0

        # Build 3 deterministic seeds x 80 steps = 240 randomized differential steps per variant!
        traces = Dict{String, Any}("seeds" => [
            Dict("seed" => s, "steps" => _generate_fuzz_trace(Int64(s), 80))
            for s in (1, 42, 1337)
        ])

        mktempdir() do tmpdir
            write(
                joinpath(tmpdir, "runtime.js"),
                Therapy.signal_runtime_js() * "\n" * Therapy.therapy_wasm_runtime_js(),
            )
            write(joinpath(tmpdir, "fuzz_batched.js"), fuzz_res_batched.js)
            write(joinpath(tmpdir, "fuzz_perrow.js"), fuzz_res_perrow.js)
            write(joinpath(tmpdir, "fuzz.html"), fuzz_html)
            write(joinpath(tmpdir, "multi.js"), multi_res.js)
            write(joinpath(tmpdir, "multi.html"), multi_html)
            write(joinpath(tmpdir, "traces.json"), Therapy.JSON.json(traces))

            driver = raw"""
const fs = require("fs");
const path = require("path");
const dir = process.argv[2];

// Faithful lightweight DOM implementing HTML template parsing, cloneNode(true),
// firstChild/nextSibling, insertBefore, appendChild, remove, Text.data, className,
// setAttribute, dataset, and closest() for delegated keyed-for events.

let _nextNodeUid = 1;

class DomNode {
  constructor(nodeType) {
    this._uid = _nextNodeUid++;
    this.nodeType = nodeType;
    this.parentNode = null;
    this.childNodes = [];
  }
  get firstChild() { return this.childNodes[0] || null; }
  get lastChild() { return this.childNodes[this.childNodes.length - 1] || null; }
  get nextSibling() {
    if (!this.parentNode) return null;
    const arr = this.parentNode.childNodes;
    const i = arr.indexOf(this);
    return i >= 0 && i + 1 < arr.length ? arr[i + 1] : null;
  }
  get previousSibling() {
    if (!this.parentNode) return null;
    const arr = this.parentNode.childNodes;
    const i = arr.indexOf(this);
    return i > 0 ? arr[i - 1] : null;
  }
  remove() {
    if (!this.parentNode) return;
    const arr = this.parentNode.childNodes;
    const i = arr.indexOf(this);
    if (i >= 0) arr.splice(i, 1);
    this.parentNode = null;
  }
  appendChild(node) {
    return this.insertBefore(node, null);
  }
  insertBefore(node, ref) {
    if (node.nodeType === 11) {
      // DocumentFragment: move all children
      const kids = node.childNodes.slice();
      for (const k of kids) this.insertBefore(k, ref);
      return node;
    }
    if (node.parentNode) node.remove();
    node.parentNode = this;
    if (ref === null || ref === undefined) {
      this.childNodes.push(node);
    } else {
      const idx = this.childNodes.indexOf(ref);
      if (idx < 0) this.childNodes.push(node);
      else this.childNodes.splice(idx, 0, node);
    }
    return node;
  }
  replaceChildren() {
    for (const c of this.childNodes) c.parentNode = null;
    this.childNodes = [];
  }
  contains(other) {
    let cur = other;
    while (cur) {
      if (cur === this) return true;
      cur = cur.parentNode;
    }
    return false;
  }
}

class DomText extends DomNode {
  constructor(data) {
    super(3);
    this.data = String(data);
  }
  get nodeValue() { return this.data; }
  set nodeValue(v) { this.data = String(v); }
  get textContent() { return this.data; }
  set textContent(v) { this.data = String(v); }
  cloneNode() { return new DomText(this.data); }
}

class DomComment extends DomNode {
  constructor(data) {
    super(8);
    this.data = String(data);
  }
  cloneNode() { return new DomComment(this.data); }
}

class DomFragment extends DomNode {
  constructor() { super(11); }
  get firstElementChild() {
    return this.childNodes.find(n => n.nodeType === 1) || null;
  }
}

class DomElement extends DomNode {
  constructor(tag) {
    super(1);
    this.tagName = tag.toUpperCase();
    this.attrs = {};
    this.dataset = {};
    this.style = { display: "" };
    this._listeners = {};
    this.value = "";
    this.content = tag.toLowerCase() === "template" ? new DomFragment() : null;
  }
  get children() {
    return this.childNodes.filter(n => n.nodeType === 1);
  }
  get firstElementChild() {
    return this.childNodes.find(n => n.nodeType === 1) || null;
  }
  get className() { return this.attrs["class"] || ""; }
  set className(v) { this.attrs["class"] = String(v); }
  get id() { return this.attrs["id"] || ""; }
  set id(v) { this.attrs["id"] = String(v); }
  get textContent() {
    return this.childNodes.map(c => c.nodeType === 3 ? c.data : (c.nodeType === 1 ? c.textContent : "")).join("");
  }
  set textContent(v) {
    for (const c of this.childNodes) c.parentNode = null;
    this.childNodes = v === "" ? [] : [new DomText(v)];
  }
  set innerHTML(html) {
    const parsed = parseHtmlFragment(String(html));
    if (this.tagName === "TEMPLATE") {
      this.content = parsed;
    } else {
      for (const c of this.childNodes) c.parentNode = null;
      this.childNodes = [];
      for (const k of parsed.childNodes.slice()) this.appendChild(k);
    }
  }
  setAttribute(k, v) {
    const sv = String(v);
    this.attrs[k] = sv;
    if (k.startsWith("data-")) {
      const camel = k.slice(5).replace(/-([a-z])/g, (_, ch) => ch.toUpperCase());
      this.dataset[camel] = sv;
    }
  }
  getAttribute(k) {
    return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null;
  }
  removeAttribute(k) {
    delete this.attrs[k];
    if (k.startsWith("data-")) {
      const camel = k.slice(5).replace(/-([a-z])/g, (_, ch) => ch.toUpperCase());
      delete this.dataset[camel];
    }
  }
  cloneNode(deep) {
    const copy = new DomElement(this.tagName);
    for (const [k, v] of Object.entries(this.attrs)) copy.setAttribute(k, v);
    if (deep) {
      for (const c of this.childNodes) copy.appendChild(c.cloneNode(true));
    }
    return copy;
  }
  matches(sel) {
    if (sel.startsWith("[") && sel.endsWith("]")) {
      const inner = sel.slice(1, -1);
      const eq = inner.indexOf("=");
      if (eq < 0) return this.getAttribute(inner) !== null;
      const k = inner.slice(0, eq);
      const v = inner.slice(eq + 1).replace(/^"|"$/g, "");
      return this.getAttribute(k) === v;
    }
    if (sel.startsWith("#")) return this.id === sel.slice(1);
    return this.tagName === sel.toUpperCase();
  }
  closest(sel) {
    let cur = this;
    while (cur && cur.nodeType === 1) {
      if (cur.matches(sel)) return cur;
      cur = cur.parentNode;
    }
    return null;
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
  addEventListener(ev, fn) {
    (this._listeners[ev] = this._listeners[ev] || []).push(fn);
  }
  dispatch(ev, target, extra = {}) {
    const e = Object.assign({ target }, extra);
    // Bubble from target up to root
    let cur = target;
    while (cur && cur.nodeType === 1) {
      for (const fn of (cur._listeners[ev] || [])) fn(e);
      cur = cur.parentNode;
    }
  }
}

const VOID_TAGS = new Set(["input", "br", "hr", "img", "meta", "link"]);

function decodeEntities(s) {
  return s
    .replace(/&quot;/g, '"')
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&amp;/g, "&");
}

function parseHtmlFragment(html) {
  const root = new DomFragment();
  const stack = [root];
  let i = 0;
  const n = html.length;
  while (i < n) {
    if (html.startsWith("<!--", i)) {
      const end = html.indexOf("-->", i + 4);
      const data = end < 0 ? html.slice(i + 4) : html.slice(i + 4, end);
      stack[stack.length - 1].appendChild(new DomComment(data));
      i = end < 0 ? n : end + 3;
    } else if (html[i] === "<") {
      const gt = html.indexOf(">", i + 1);
      if (gt < 0) break;
      const inside = html.slice(i + 1, gt);
      if (inside.startsWith("/")) {
        if (stack.length > 1) stack.pop();
      } else {
        const selfClose = inside.endsWith("/");
        const body = selfClose ? inside.slice(0, -1).trim() : inside.trim();
        const sp = body.search(/\s/);
        const tag = (sp < 0 ? body : body.slice(0, sp)).toLowerCase();
        const attrStr = sp < 0 ? "" : body.slice(sp + 1);
        const el = new DomElement(tag);
        const attrRe = /([a-zA-Z0-9_:-]+)(?:="([^"]*)")?/g;
        let m;
        while ((m = attrRe.exec(attrStr)) !== null) {
          el.setAttribute(m[1], m[2] !== undefined ? decodeEntities(m[2]) : "");
        }
        stack[stack.length - 1].appendChild(el);
        if (!selfClose && !VOID_TAGS.has(tag)) {
          stack.push(el);
        }
      }
      i = gt + 1;
    } else {
      const next = html.indexOf("<", i);
      const txt = next < 0 ? html.slice(i) : html.slice(i, next);
      if (txt.length > 0) {
        stack[stack.length - 1].appendChild(new DomText(decodeEntities(txt)));
      }
      i = next < 0 ? n : next;
    }
  }
  return root;
}

globalThis.window = globalThis;
globalThis.document = {
  createElement: (tag) => new DomElement(tag),
  createDocumentFragment: () => new DomFragment(),
  querySelectorAll: () => [],
};
globalThis._therapyRouterHydrating = true;

eval(fs.readFileSync(path.join(dir, "runtime.js"), "utf8"));

async function mountIsland(name, htmlFile, jsFile) {
  const html = fs.readFileSync(path.join(dir, htmlFile), "utf8");
  const js = fs.readFileSync(path.join(dir, jsFile), "utf8");
  const frag = parseHtmlFragment(html);
  const island = frag.firstElementChild;
  if (!island || island.tagName !== "THERAPY-ISLAND") {
    throw new Error("Expected <therapy-island> root for " + name);
  }
  document.querySelectorAll = (sel) =>
    sel.includes('data-component="' + name + '"') && !island.dataset.hydrated ? [island] : [];
  eval(js);
  window.TherapyHydrate[name]();
  await new Promise(r => setTimeout(r, 40));
  if (island.dataset.hydrated !== "true") {
    throw new Error(name + " failed to hydrate");
  }
  return island;
}

function assert(cond, msg) {
  if (!cond) throw new Error(msg);
}

async function runSingleSlotFuzz(label, jsFile, traces) {
  const island = await mountIsland("fuzzkeyedlist", "fuzz.html", jsFile);
  const tbody = island.querySelector("tbody");
  const seedIn = island.querySelector("#seed-in");
  const btn = (id) => island.querySelector("#" + id);

  let totalSteps = 0;
  let totalSurvivingChecked = 0;
  let totalNewChecked = 0;

  for (const seedObj of traces.seeds) {
    seedIn.value = String(seedObj.seed);
    island.dispatch("input", seedIn, { target: seedIn });
    island.dispatch("click", btn("op-reset"));

    let prevDomByKey = new Map();

    for (const step of seedObj.steps) {
      if (step.op === "select") {
        if (step.pos >= 0) {
          const tr = tbody.children[step.pos];
          const aSel = tr.children[1].children[0];
          island.dispatch("click", aSel);
        }
      } else if (step.op === "remove") {
        if (step.pos >= 0) {
          const tr = tbody.children[step.pos];
          const aRem = tr.children[2].children[0];
          island.dispatch("click", aRem);
        }
      } else {
        island.dispatch("click", btn("op-" + step.op));
      }

      // Differential verification against reference Julia model
      const trs = tbody.children;
      assert(
        trs.length === step.rows.length,
        `${label} seed=${seedObj.seed} step=${step.step} (${step.op}): row count mismatch got=${trs.length} expected=${step.rows.length}`
      );

      const nextDomByKey = new Map();
      let dangerCount = 0;
      for (let i = 0; i < step.rows.length; i++) {
        const tr = trs[i];
        const exp = step.rows[i];
        const gotId = tr.children[0].textContent;
        const gotLabel = tr.children[1].children[0].textContent;
        assert(
          gotId === String(exp.id),
          `${label} seed=${seedObj.seed} step=${step.step} (${step.op}) row ${i}: id got=${gotId} exp=${exp.id}`
        );
        assert(
          gotLabel === exp.label,
          `${label} seed=${seedObj.seed} step=${step.step} (${step.op}) row ${i}: label got=${JSON.stringify(gotLabel)} exp=${JSON.stringify(exp.label)}`
        );

        const expSelected = exp.id === step.selected;
        const gotSelected = tr.className === "danger";
        if (gotSelected) dangerCount++;
        assert(
          gotSelected === expSelected,
          `${label} seed=${seedObj.seed} step=${step.step} (${step.op}) row ${i} (id=${exp.id}): danger got=${gotSelected} exp=${expSelected} (selected=${step.selected})`
        );

        // Strict keyed DOM identity check!
        if (prevDomByKey.has(exp.id)) {
          const prevTr = prevDomByKey.get(exp.id);
          assert(
            tr === prevTr,
            `${label} seed=${seedObj.seed} step=${step.step} (${step.op}) id=${exp.id}: SPURIOUS RECREATION (uid ${prevTr._uid} -> ${tr._uid})`
          );
          totalSurvivingChecked++;
        } else {
          // Newly introduced key must NEVER recycle a previous <tr> object
          for (const oldTr of prevDomByKey.values()) {
            assert(
              tr !== oldTr,
              `${label} seed=${seedObj.seed} step=${step.step} (${step.op}) id=${exp.id}: ILLEGAL NON-KEYED RECYCLING (reused uid ${tr._uid})`
            );
          }
          totalNewChecked++;
        }
        nextDomByKey.set(exp.id, tr);
      }

      const expHasSelected = step.selected !== 0 && step.rows.some(r => r.id === step.selected);
      assert(
        dangerCount === (expHasSelected ? 1 : 0),
        `${label} seed=${seedObj.seed} step=${step.step}: dangerCount=${dangerCount} expected=${expHasSelected ? 1 : 0}`
      );

      prevDomByKey = nextDomByKey;
      totalSteps++;
    }
  }

  return { totalSteps, totalSurvivingChecked, totalNewChecked };
}

async function runMultiSlotChecks() {
  const island = await mountIsland("fuzzmultislotlist", "multi.html", "multi.js");
  const tbody = island.querySelector("tbody");
  const seedBtn = island.querySelector("#ms-seed");
  const revBtn = island.querySelector("#ms-reverse");

  island.dispatch("click", seedBtn);
  assert(tbody.children.length === 4, "multi seed length");

  const trRefs = new Map();
  for (let i = 0; i < 4; i++) {
    const tr = tbody.children[i];
    trRefs.set(Number(tr.children[0].textContent), tr);
  }

  // Verify initial multi-slot values (id, name, score, class+title+text badge, bool flag)
  const r0 = tbody.children[0];
  assert(r0.children[0].textContent === "1", "ms r0 id");
  assert(r0.children[1].children[0].textContent === "Alpha 🚀", "ms r0 name");
  assert(r0.children[2].textContent === "10", "ms r0 score");
  const span0 = r0.children[3].children[0];
  assert(span0.className === "badge-a", "ms r0 badge class: " + span0.className);
  assert(span0.getAttribute("title") === "badge-a", "ms r0 badge title: " + span0.getAttribute("title"));
  assert(span0.textContent === "badge-a", "ms r0 badge text: " + span0.textContent);
  assert(r0.children[4].textContent === "true", "ms r0 flag: " + r0.children[4].textContent);

  // Select row 2 via delegated click on row.id
  island.dispatch("click", tbody.children[1].children[1].children[0]);
  assert(tbody.children[1].className === "active", "ms select row 2");
  assert(tbody.children[0].className === "", "ms row 1 unselected");

  // Bump row 1 via delegated button click -> updates name, score, badge class+title+text, bool flag IN PLACE
  island.dispatch("click", tbody.children[0].children[5].children[0]);
  assert(tbody.children[0] === trRefs.get(1), "ms bump preserves <tr> identity");
  assert(tbody.children[0].children[1].children[0].textContent === "Alpha 🚀+", "ms bumped name");
  assert(tbody.children[0].children[2].textContent === "15", "ms bumped score");
  assert(tbody.children[0].children[3].children[0].className === "badge-off", "ms bumped class");
  assert(tbody.children[0].children[3].children[0].getAttribute("title") === "badge-off", "ms bumped title");
  assert(tbody.children[0].children[3].children[0].textContent === "badge-off", "ms bumped badge text");
  assert(tbody.children[0].children[4].textContent === "false", "ms bumped flag");

  // Reverse list -> strict identity preserved for all 4 rows AND selection stays on row 2!
  island.dispatch("click", revBtn);
  const expectedOrder = [4, 3, 2, 1];
  for (let i = 0; i < 4; i++) {
    const tr = tbody.children[i];
    const id = expectedOrder[i];
    assert(tr === trRefs.get(id), "ms reverse preserves <tr> identity for id=" + id);
    assert(tr.children[0].textContent === String(id), "ms reverse order id=" + id);
    assert(tr.className === (id === 2 ? "active" : ""), "ms reverse preserves selection on id=2");
  }
}

(async () => {
  const traces = JSON.parse(fs.readFileSync(path.join(dir, "traces.json"), "utf8"));
  const r1 = await runSingleSlotFuzz("batched", "fuzz_batched.js", traces);
  const r2 = await runSingleSlotFuzz("per-row", "fuzz_perrow.js", traces);
  await runMultiSlotChecks();
  console.log(JSON.stringify({ ok: true, batched: r1, perrow: r2 }));
})().catch(e => {
  console.error(e);
  process.exit(1);
});
"""
            driver_path = joinpath(tmpdir, "fuzz_driver.js")
            write(driver_path, driver)
            out = readchomp(`node $driver_path $tmpdir`)
            parsed = Therapy.JSON.parse(out)
            @test parsed["ok"] == true
            @test parsed["batched"]["totalSteps"] == 240
            @test parsed["perrow"]["totalSteps"] == 240
            @test parsed["batched"]["totalSurvivingChecked"] > 1000
            @test parsed["perrow"]["totalSurvivingChecked"] > 1000
        end
    end
end
