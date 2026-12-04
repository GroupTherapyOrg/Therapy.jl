# KeyedForRuntime.jl — Pure-Julia WasmGC Keyed For() Compiler & Reconciler
#
# Compiles keyed `For(items; key = fn) do item ... end` inside `@island` components to:
#   1. Static HTML `<template>` string with pre-created placeholder text nodes
#      (zero `innerHTML` per update, zero `createElement` per cell).
#   2. Deterministic DOM traversal paths (`firstChild`/`nextSibling`) to arbitrary N
#      dynamic text & attribute slots and delegated event targets (zero per-row listeners).
#   3. A 100% pure-Julia keyed reconciler compiled to WasmGC via `WasmTarget.jl`:
#      - Clear fast-path (1 DOM op)
#      - Common prefix & suffix skip with O(1) `!==` (`ref.eq`) / `!=` slot dirty checks
#      - Pure append fast-path (batched or per-row)
#      - Pure remove fast-path (O(delta) DOM ops)
#      - Endpoint cross-swap fast-path (2 `insertBefore` DOM ops)
#      - Replace-all fast-path (1 clear + batch/row create)
#      - General middle keyed reconciliation with open-addressed Int64→Int32 map + LIS
#   4. O(1) `create_selector` / `BindClass` effect updating only old & new selected rows
#      (supporting root or nested elements and preserving selection across re-renders).
#   5. Delegated `_kfh_*` handlers supporting both `rid = row.id` field captures AND
#      direct `_ForItemRef` captures (`() -> remove(row.id)` or `() -> select(row)`).

# ─── Field & Selector Markers for Template Analysis ───

struct _ForFieldRef
    field::Symbol
end

Base.getproperty(::_ForItemRef, f::Symbol) = _ForFieldRef(f)
Base.string(::_ForFieldRef) = ""
Base.show(io::IO, ::_ForFieldRef) = print(io, "")
Base.show(io::IO, ::MIME"text/plain", ::_ForFieldRef) = print(io, "")

struct _KeyedForSlot
    slot_idx::Int     # 0-based dynamic slot index (-1 for key-only static slots)
    field::Symbol     # struct field name (e.g. :id, :label, :score)
    kind::Symbol      # :key_i64, :str, :i64, :f64, :bool
    dom_path::String  # JS path from cloned root ("" for root element)
    target::Symbol    # :text, :class, or :attr
    attr_name::String # "" for :text, "class" for :class, attribute name for :attr
end

struct _KeyedForHandler
    handler_idx::Int               # 0-based index within this For node
    event::Symbol                  # :on_click, etc.
    dom_event::String              # "click", etc.
    dom_path::String               # JS path from cloned root to target element
    closure::Function              # original user closure
    key_field_indices::Vector{Int} # closure field indices capturing _ForFieldRef(key_field)
    field_captures::Vector{Tuple{
        Int,
        Symbol,
    }} # closure field indices capturing _ForFieldRef(other_field)
    item_capture_indices::Vector{
        Int,
    } # closure field indices capturing _ForItemRef() directly
end

struct _KeyedForSelector
    signal_id::UInt64
    on_class::String
    off_class::String
    dom_path::String # "" for root element, or child path for nested BindClass
end

struct KeyedForPlan
    for_id::Int
    target_hk::Int
    elem_type::DataType
    key_field::Symbol
    str_slot::Union{_KeyedForSlot, Nothing}
    key_slot::Union{_KeyedForSlot, Nothing}
    key_slots::Vector{_KeyedForSlot}
    dyn_slots::Vector{_KeyedForSlot}
    all_slots::Vector{_KeyedForSlot}
    selector::Union{_KeyedForSelector, Nothing}
    handlers::Vector{_KeyedForHandler}
    template_html::String
    root_tag::String
end

function _is_fast_single_str_plan(plan::KeyedForPlan)::Bool
    length(plan.key_slots) <= 1 || return false
    if !isempty(plan.key_slots) && plan.key_slots[1].target !== :text
        return false
    end
    if isempty(plan.dyn_slots)
        return true
    elseif length(plan.dyn_slots) == 1
        s = plan.dyn_slots[1]
        return s.target === :text && s.kind === :str
    end
    return false
end

function _kfor_field_kind(fname::Symbol, ft::Type, key_field::Symbol)::Symbol
    if fname === key_field && ft <: Integer
        return :key_i64
    elseif Nothing <: ft
        inner = Base.nonnothingtype(ft)
        if inner === Bool
            return :opt_bool
        else
            return :opt_str
        end
    elseif ft <: AbstractString
        return :str
    elseif ft === Bool
        return :bool
    elseif ft <: AbstractFloat
        return :f64
    elseif ft <: Integer
        return :i64
    else
        return :str
    end
end

function _kfor_slot_julia_type(kind::Symbol)::DataType
    (kind === :str || kind === :opt_str) && return String
    kind === :f64 && return Float64
    (kind === :bool || kind === :opt_bool) && return Bool
    return Int64
end

function _kfor_slot_extract_expr(slot::_KeyedForSlot)
    f = QuoteNode(slot.field)
    if slot.kind === :opt_str
        return :(
            let _v = getfield(item, $f)
                _v === nothing ? "" : String(_v)
            end
        )
    elseif slot.kind === :opt_bool
        return :(
            let _v = getfield(item, $f)
                _v === nothing ? false : Bool(_v)
            end
        )
    elseif slot.kind === :str
        return :(String(getfield(item, $f)))
    elseif slot.kind === :f64
        return :(Float64(getfield(item, $f)))
    elseif slot.kind === :bool
        return :(Bool(getfield(item, $f)))
    else
        return :(Int64(getfield(item, $f)))
    end
end

function _kfor_slot_setter_expr(fid::Int, dom_expr, slot::_KeyedForSlot, val_expr, str_fn)
    si = Int32(slot.slot_idx)
    if slot.kind === :str || slot.kind === :opt_str
        return :(
            _Therapy._wasm_kfor_set_slot_str(
                Int32($fid),
                $dom_expr,
                $si,
                $str_fn($val_expr),
            )
        )
    elseif slot.kind === :f64
        return :(
            _Therapy._wasm_kfor_set_slot_f64(
                Int32($fid),
                $dom_expr,
                $si,
                Float64($val_expr),
            )
        )
    elseif slot.kind === :bool || slot.kind === :opt_bool
        return :(
            _Therapy._wasm_kfor_set_slot_bool(
                Int32($fid),
                $dom_expr,
                $si,
                $val_expr ? Int32(1) : Int32(0),
            )
        )
    else
        return :(
            _Therapy._wasm_kfor_set_slot_i64(Int32($fid), $dom_expr, $si, Int64($val_expr))
        )
    end
end

# ─── Path & Template Walker ───

function _child_path_js(parent_path::String, child_idx::Int)::String
    if child_idx == 1
        return parent_path * ".firstChild"
    else
        return parent_path * ".firstChild" * repeat(".nextSibling", child_idx - 1)
    end
end

function _walk_keyed_template!(
    node::VNode,
    path_js::String,
    html_parts::Vector{String},
    key_slots::Vector{_KeyedForSlot},
    dyn_slots::Vector{_KeyedForSlot},
    all_slots::Vector{_KeyedForSlot},
    handlers::Vector{_KeyedForHandler},
    selector_ref::Ref{Union{_KeyedForSelector, Nothing}},
    key_field::Symbol,
    elem_type::DataType,
    getter_map::Dict{Any, UInt64},
)
    tag = string(node.tag)
    push!(html_parts, "<", tag)

    # Sort props deterministically so template HTML is stable
    prop_keys = sort(collect(keys(node.props)); by = string)
    for key in prop_keys
        val = node.props[key]
        key_str = string(key)
        if startswith(key_str, "on_") && val isa Function
            # Inspect closure captures for _ForFieldRef and _ForItemRef
            ct = typeof(val)
            kf_idxs = Int[]
            field_caps = Tuple{Int, Symbol}[]
            item_idxs = Int[]
            for (fi, fn) in enumerate(fieldnames(ct))
                isdefined(val, fn) || continue
                fv = getfield(val, fn)
                if fv isa _ForFieldRef
                    fref_name = getfield(fv, :field)
                    if fref_name === key_field
                        push!(kf_idxs, fi)
                    else
                        push!(field_caps, (fi, fref_name))
                    end
                elseif fv isa _ForItemRef
                    push!(item_idxs, fi)
                end
            end
            push!(
                handlers,
                _KeyedForHandler(
                    length(handlers),
                    key,
                    event_name_to_dom(key),
                    path_js,
                    val,
                    kf_idxs,
                    field_caps,
                    item_idxs,
                ),
            )
            continue
        end
        key == :dark_mode && continue
        attr_name = replace(key_str, "_" => "-")

        if val isa BindClass && val.key isa _ForFieldRef
            sid = get(getter_map, val.selector.source, nothing)
            if sid !== nothing
                selector_ref[] = _KeyedForSelector(
                    sid,
                    val.on_class,
                    val.off_class,
                    path_js,
                )
            end
            if !isempty(val.off_class)
                push!(
                    html_parts,
                    " ",
                    attr_name,
                    "=\"",
                    _esc_html_attr(val.off_class),
                    "\"",
                )
            end
        elseif val isa _ForFieldRef
            fname = getfield(val, :field)
            hasfield(elem_type, fname) ||
                error(
                    "Keyed For() template references unknown field `.$fname` on element type `$elem_type`",
                )
            ft = fieldtype(elem_type, fname)
            kind = _kfor_field_kind(fname, ft, key_field)
            target = if attr_name == "class"
                :class
            elseif attr_name in ("checked", "disabled", "selected")
                :prop
            else
                :attr
            end
            if kind === :key_i64
                slot = _KeyedForSlot(-1, fname, kind, path_js, target, attr_name)
                push!(key_slots, slot)
                push!(all_slots, slot)
            else
                slot = _KeyedForSlot(
                    length(dyn_slots),
                    fname,
                    kind,
                    path_js,
                    target,
                    attr_name,
                )
                push!(dyn_slots, slot)
                push!(all_slots, slot)
            end
        elseif val isa String
            push!(html_parts, " ", attr_name, "=\"", _esc_html_attr(val), "\"")
        elseif val isa Number
            push!(html_parts, " ", attr_name, "=\"", string(val), "\"")
        elseif val isa Bool
            val && push!(html_parts, " ", attr_name)
        end
    end

    if node.tag in VOID_ELEMENTS
        push!(html_parts, " />")
        return
    end
    push!(html_parts, ">")

    dom_child_idx = 0
    prev_was_text = false
    for child in node.children
        child === nothing && continue
        if child isa VNode
            prev_was_text = false
            dom_child_idx += 1
            cpath = _child_path_js(path_js, dom_child_idx)
            _walk_keyed_template!(
                child,
                cpath,
                html_parts,
                key_slots,
                dyn_slots,
                all_slots,
                handlers,
                selector_ref,
                key_field,
                elem_type,
                getter_map,
            )
        elseif child isa _ForFieldRef
            if prev_was_text
                # Insert comment separator so HTML parser keeps adjacent Text nodes distinct
                push!(html_parts, "<!---->")
                dom_child_idx += 1
            end
            dom_child_idx += 1
            cpath = _child_path_js(path_js, dom_child_idx)
            fname = getfield(child, :field)
            hasfield(elem_type, fname) ||
                error(
                    "Keyed For() template references unknown field `.$fname` on element type `$elem_type`",
                )
            ft = fieldtype(elem_type, fname)
            kind = _kfor_field_kind(fname, ft, key_field)
            # Single space placeholder ensures cloned template ALREADY has a Text node
            push!(html_parts, " ")
            if kind === :key_i64
                slot = _KeyedForSlot(-1, fname, kind, cpath, :text, "")
                push!(key_slots, slot)
                push!(all_slots, slot)
            else
                slot = _KeyedForSlot(length(dyn_slots), fname, kind, cpath, :text, "")
                push!(dyn_slots, slot)
                push!(all_slots, slot)
            end
            prev_was_text = true
        elseif child isa AbstractString
            if prev_was_text
                push!(html_parts, "<!---->")
                dom_child_idx += 1
            end
            dom_child_idx += 1
            push!(html_parts, escape_html(child))
            prev_was_text = true
        elseif child isa Number
            if prev_was_text
                push!(html_parts, "<!---->")
                dom_child_idx += 1
            end
            dom_child_idx += 1
            push!(html_parts, string(child))
            prev_was_text = true
        end
    end

    push!(html_parts, "</", tag, ">")
end

"""
    _analyze_keyed_for(f::AnalyzedFor, elem_type::DataType, getter_map) -> Union{KeyedForPlan, Nothing}

Analyze a keyed `For(items; key = fn)` node whose elements are concrete structs `elem_type`.
Returns a `KeyedForPlan` describing the static `<template>`, dynamic text & attribute slots,
optional `BindClass` selector binding, and delegated item event handlers.
"""
function _analyze_keyed_for(
    f::AnalyzedFor,
    elem_type::DataType,
    getter_map::Dict{Any, UInt64},
)::Union{KeyedForPlan, Nothing}
    f.key_fn === nothing && return nothing
    isstructtype(elem_type) || return nothing

    # Detect key field by probing key_fn with _ForItemRef()
    marker = _ForItemRef()
    key_probe = try
        Base.invokelatest(f.key_fn, marker)
    catch
        return nothing
    end
    key_probe isa _ForFieldRef || return nothing
    key_field = getfield(key_probe, :field)
    hasfield(elem_type, key_field) || return nothing

    marker_vnode = if applicable(f.render_fn, marker, _FOR_INDEX_SENTINEL)
        Base.invokelatest(f.render_fn, marker, _FOR_INDEX_SENTINEL)
    elseif applicable(f.render_fn, marker)
        Base.invokelatest(f.render_fn, marker)
    else
        return nothing
    end
    marker_vnode isa VNode || return nothing

    html_parts = String[]
    key_slots = _KeyedForSlot[]
    dyn_slots = _KeyedForSlot[]
    all_slots = _KeyedForSlot[]
    handlers = _KeyedForHandler[]
    selector_ref = Ref{Union{_KeyedForSelector, Nothing}}(nothing)

    _walk_keyed_template!(
        marker_vnode,
        "",
        html_parts,
        key_slots,
        dyn_slots,
        all_slots,
        handlers,
        selector_ref,
        key_field,
        elem_type,
        getter_map,
    )

    key_slot = isempty(key_slots) ? nothing : key_slots[1]
    str_slot = nothing
    for s in dyn_slots
        if s.target === :text && s.kind === :str && str_slot === nothing
            str_slot = s
        end
    end

    return KeyedForPlan(
        f.id,
        f.target_hk,
        elem_type,
        key_field,
        str_slot,
        key_slot,
        key_slots,
        dyn_slots,
        all_slots,
        selector_ref[],
        handlers,
        join(html_parts),
        string(marker_vnode.tag),
    )
end

# ─── Pure-Julia Keyed Reconciler & Fast String Packing (WasmGC) ───

"""
Emit pure-Julia open-addressed `Int64 → Int32` map, fast ASCII `to_js_string`,
and LIS helper shared across all keyed `For` nodes in an island.
"""
function _emit_keyed_for_shared_helpers_expr()::Expr
    return quote
        # Key-to-Int64 projector: exact identity for Integer keys, deterministic 64-bit FNV-1a
        # over UTF-8 codeunits for String / Id{T} keys (enables String/ULID keyed For in WasmGC).
        @inline _kfor_key_i64(k::Integer)::Int64 = Int64(k)
        function _kfor_key_i64(s::String)::Int64
            h = UInt64(0xcbf29ce484222325)
            n = _WT.wasm_string_length(s)
            i = 0
            while i < n
                h = xor(h, UInt64(_WT.wasm_string_codeunit(s, i))) * UInt64(0x100000001b3)
                i += 1
            end
            # Mask to 48 bits so JS Number(kb) and create_batch 48-bit packing are 100% lossless
            return reinterpret(Int64, h & UInt64(0x0000ffffffffffff))
        end
        @inline _kfor_key_i64(x)::Int64 = _kfor_key_i64(String(x))

        mutable struct _KeyDomMap
            keys::Vector{Int64}
            vals::Vector{Int32}
            states::Vector{UInt8} # 0 = empty, 1 = occupied, 2 = tombstone
            count::Int
            used::Int
            mask::Int
        end

        function _kmap_new(cap::Int = 16)::_KeyDomMap
            p = 16
            while p < cap
                p <<= 1
            end
            ks = Vector{Int64}(undef, p)
            vs = Vector{Int32}(undef, p)
            st = Vector{UInt8}(undef, p)
            i = 1
            while i <= p
                st[i] = UInt8(0)
                i += 1
            end
            return _KeyDomMap(ks, vs, st, 0, 0, p - 1)
        end

        @inline function _kmap_hash(k::Int64)::Int
            u = reinterpret(UInt64, k)
            u = xor(u, u >> 33) * UInt64(0xff51afd7ed558ccd)
            u = xor(u, u >> 33)
            return Int(u & UInt64(0x7fffffff))
        end

        function _kmap_clear!(m::_KeyDomMap)::Nothing
            st = m.states
            n = length(st)
            if n > 256 && m.used == 0
                return nothing
            end
            i = 1
            while i <= n
                st[i] = UInt8(0)
                i += 1
            end
            m.count = 0
            m.used = 0
            return nothing
        end

        function _kmap_rehash!(m::_KeyDomMap, new_cap::Int)::Nothing
            p = 16
            while p < new_cap
                p <<= 1
            end
            nks = Vector{Int64}(undef, p)
            nvs = Vector{Int32}(undef, p)
            nst = Vector{UInt8}(undef, p)
            i = 1
            while i <= p
                nst[i] = UInt8(0)
                i += 1
            end
            nmask = p - 1
            oks = m.keys
            ovs = m.vals
            ost = m.states
            old_n = length(ost)
            cnt = 0
            i = 1
            while i <= old_n
                if ost[i] == UInt8(1)
                    k = oks[i]
                    v = ovs[i]
                    idx = (_kmap_hash(k) & nmask) + 1
                    while nst[idx] == UInt8(1)
                        idx = (idx & nmask) + 1
                    end
                    nks[idx] = k
                    nvs[idx] = v
                    nst[idx] = UInt8(1)
                    cnt += 1
                end
                i += 1
            end
            m.keys = nks
            m.vals = nvs
            m.states = nst
            m.count = cnt
            m.used = cnt
            m.mask = nmask
            return nothing
        end

        function _kmap_set!(m::_KeyDomMap, k::Int64, v::Int32)::Nothing
            if (m.used + 1) * 10 >= length(m.states) * 7
                _kmap_rehash!(
                    m,
                    m.count * 2 >= length(m.states) ?
                        length(m.states) * 2 :
                        length(m.states),
                )
            end
            mask = m.mask
            ks = m.keys
            vs = m.vals
            st = m.states
            idx = (_kmap_hash(k) & mask) + 1
            first_tomb = 0
            while true
                s = st[idx]
                if s == UInt8(0)
                    slot = first_tomb != 0 ? first_tomb : idx
                    if first_tomb == 0
                        m.used += 1
                    end
                    ks[slot] = k
                    vs[slot] = v
                    st[slot] = UInt8(1)
                    m.count += 1
                    return nothing
                elseif s == UInt8(1)
                    if ks[idx] == k
                        vs[idx] = v
                        return nothing
                    end
                else
                    if first_tomb == 0
                        first_tomb = idx
                    end
                end
                idx = (idx & mask) + 1
            end
        end

        @inline function _kmap_get(m::_KeyDomMap, k::Int64)::Int32
            m.count == 0 && return Int32(-1)
            mask = m.mask
            ks = m.keys
            vs = m.vals
            st = m.states
            idx = (_kmap_hash(k) & mask) + 1
            while true
                s = st[idx]
                if s == UInt8(0)
                    return Int32(-1)
                elseif s == UInt8(1) && ks[idx] == k
                    return vs[idx]
                end
                idx = (idx & mask) + 1
            end
        end

        function _kmap_delete!(m::_KeyDomMap, k::Int64)::Nothing
            m.count == 0 && return nothing
            mask = m.mask
            ks = m.keys
            st = m.states
            idx = (_kmap_hash(k) & mask) + 1
            while true
                s = st[idx]
                if s == UInt8(0)
                    return nothing
                elseif s == UInt8(1) && ks[idx] == k
                    st[idx] = UInt8(2)
                    m.count -= 1
                    return nothing
                end
                idx = (idx & mask) + 1
            end
        end

        # Fast ASCII-checked string conversion into WasmExternRef
        function _fast_to_js_string(s::String)::_WT.WasmExternRef
            n = _WT.wasm_string_length(s)
            n == 0 && return _WT.to_js_string(s)
            arr = _WT.wasm_array_new(_WT.WasmArray{_WT.WasmI16}, n)
            i = 0
            while i < n
                b = _WT.wasm_string_codeunit(s, i)
                if b >= UInt8(0x80)
                    return _WT.to_js_string(s)
                end
                _WT.wasm_array_write!(arr, i, UInt16(b))
                i += 1
            end
            return _WT.Runtime.JSStringImpl_from_char_code_array(arr, 0, n)
        end

        # Longest Increasing Subsequence mask on `arr[1:n]` (entries <= 0 are ignored).
        function _compute_lis_mask(arr::Vector{Int32}, n::Int)::Vector{UInt8}
            mask = Vector{UInt8}(undef, n)
            i = 1
            while i <= n
                mask[i] = UInt8(0)
                i += 1
            end
            n == 0 && return mask
            tails = Vector{Int32}(undef, n)
            prev = Vector{Int32}(undef, n)
            len = 0
            i = 1
            while i <= n
                v = arr[i]
                if v > Int32(0)
                    lo = 1
                    hi = len
                    while lo <= hi
                        mid = (lo + hi) >> 1
                        if arr[Int(tails[mid])] < v
                            lo = mid + 1
                        else
                            hi = mid - 1
                        end
                    end
                    prev[i] = lo > 1 ? tails[lo - 1] : Int32(0)
                    tails[lo] = Int32(i)
                    if lo > len
                        len = lo
                    end
                end
                i += 1
            end
            if len > 0
                cur = Int(tails[len])
                while cur > 0
                    mask[cur] = UInt8(1)
                    cur = Int(prev[cur])
                end
            end
            return mask
        end
    end
end

"""
Emit the per-For pure-Julia state struct and keyed reconciler for one `KeyedForPlan`.
Specializes the 0/1-text-slot case for zero-overhead batch creation, and uses the
general N-slot path for multi-field / multi-type / attribute-slot structs.
"""
function _emit_keyed_for_reconciler_expr(
    plan::KeyedForPlan,
    items_expr::Expr,
    batch_for::Bool,
)::Expr
    if _is_fast_single_str_plan(plan)
        return _emit_fast_keyed_for_reconciler_expr(plan, items_expr, batch_for)
    else
        return _emit_general_keyed_for_reconciler_expr(plan, items_expr, batch_for)
    end
end

function _emit_fast_keyed_for_reconciler_expr(
    plan::KeyedForPlan,
    items_expr::Expr,
    batch_for::Bool,
)::Expr
    fid = plan.for_id
    hk = plan.target_hk
    E = plan.elem_type
    kf = plan.key_field
    sf = plan.str_slot !== nothing ? plan.str_slot.field : nothing
    has_str = sf !== nothing
    has_sel = plan.selector !== nothing

    state_sym = Symbol("_KFOR_STATE_$(fid)")
    state_type = Symbol("_KForState_$(fid)")
    eff_sym = Symbol("_eff_for_$(fid)")
    create_range_sym = Symbol("_kfor_create_range_$(fid)")
    str_expr = has_str ? :(getfield(item, $(QuoteNode(sf)))) : :("")

    restore_sel_stmt = if has_sel
        quote
            if st.sel_has_prev
                sdom = _kmap_get(st.key_to_dom, st.sel_prev)
                if sdom >= Int32(0)
                    _Therapy._wasm_kfor_set_class(Int32($fid), sdom, Int32(1))
                end
            end
        end
    else
        :(nothing)
    end

    # Batch creation helper vs per-row creation helper
    create_body = if batch_for
        quote
            cnt = to_idx - from_idx + 1
            cnt <= 0 && return nothing
            total_u16 = 0
            all_ascii = true
            i = from_idx
            while i <= to_idx
                item = items[i]
                s = $str_expr
                sn = _WT.wasm_string_length(s)
                if sn > 65535
                    all_ascii = false
                    break
                end
                total_u16 += 6 + sn
                i += 1
            end
            if all_ascii && cnt >= 4
                buf = _WT.wasm_array_new(_WT.WasmArray{_WT.WasmI16}, total_u16)
                pos = 0
                ok = true
                i = from_idx
                while i <= to_idx
                    item = items[i]
                    k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                    if k < Int64(0) || k > Int64(0x0000ffffffffffff)
                        ok = false
                        st.next_dom -= Int32(i - from_idx)
                        rb = from_idx
                        while rb < i
                            _kmap_delete!(st.key_to_dom, out_keys[rb])
                            rb += 1
                        end
                        break
                    end
                    dom_id = st.next_dom
                    st.next_dom = dom_id + Int32(1)
                    s = $str_expr
                    sn = _WT.wasm_string_length(s)
                    du = reinterpret(UInt32, dom_id)
                    ku = reinterpret(UInt64, k)
                    _WT.wasm_array_write!(buf, pos, UInt16(du & UInt32(0xffff)))
                    _WT.wasm_array_write!(buf, pos + 1, UInt16((du >> 16) & UInt32(0xffff)))
                    _WT.wasm_array_write!(buf, pos + 2, UInt16(ku & UInt64(0xffff)))
                    _WT.wasm_array_write!(buf, pos + 3, UInt16((ku >> 16) & UInt64(0xffff)))
                    _WT.wasm_array_write!(buf, pos + 4, UInt16((ku >> 32) & UInt64(0xffff)))
                    _WT.wasm_array_write!(buf, pos + 5, UInt16(sn))
                    pos += 6
                    j = 0
                    while j < sn
                        b = _WT.wasm_string_codeunit(s, j)
                        if b >= UInt8(0x80)
                            ok = false
                            break
                        end
                        _WT.wasm_array_write!(buf, pos + j, UInt16(b))
                        j += 1
                    end
                    if !ok
                        # Roll back next_dom and key_to_dom entries written in this failed batch attempt
                        st.next_dom -= Int32(i - from_idx + 1)
                        rb = from_idx
                        while rb < i
                            _kmap_delete!(st.key_to_dom, out_keys[rb])
                            rb += 1
                        end
                        break
                    end
                    pos += sn
                    out_doms[i] = dom_id
                    out_keys[i] = k
                    out_strs[i] = s
                    _kmap_set!(st.key_to_dom, k, dom_id)
                    i += 1
                end
                if ok
                    packed = _WT.Runtime.JSStringImpl_from_char_code_array(buf, 0, pos)
                    _Therapy._wasm_kfor_create_batch(
                        Int32($fid),
                        Int32($hk),
                        Int32(cnt),
                        packed,
                        before_dom_id,
                    )
                    return nothing
                end
            end
            # Per-row fallback (small batch or non-ASCII UTF-8)
            i = from_idx
            while i <= to_idx
                item = items[i]
                k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                dom_id = st.next_dom
                st.next_dom = dom_id + Int32(1)
                s = $str_expr
                out_doms[i] = dom_id
                out_keys[i] = k
                out_strs[i] = s
                _kmap_set!(st.key_to_dom, k, dom_id)
                _Therapy._wasm_kfor_create_i64_str(
                    Int32($fid),
                    Int32($hk),
                    dom_id,
                    k,
                    _fast_to_js_string(s),
                    before_dom_id,
                )
                i += 1
            end
            return nothing
        end
    else
        quote
            i = from_idx
            while i <= to_idx
                item = items[i]
                k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                dom_id = st.next_dom
                st.next_dom = dom_id + Int32(1)
                s = $str_expr
                out_doms[i] = dom_id
                out_keys[i] = k
                out_strs[i] = s
                _kmap_set!(st.key_to_dom, k, dom_id)
                _Therapy._wasm_kfor_create_i64_str(
                    Int32($fid),
                    Int32($hk),
                    dom_id,
                    k,
                    _WT.to_js_string(s),
                    before_dom_id,
                )
                i += 1
            end
            return nothing
        end
    end

    str_update_fn = batch_for ? :_fast_to_js_string : :(_WT.to_js_string)

    return quote
        mutable struct $state_type
            keys::Vector{Int64}
            doms::Vector{Int32}
            strs::Vector{String}
            items::Vector{$E}
            key_to_dom::_KeyDomMap
            tmp_map::_KeyDomMap
            next_dom::Int32
            sel_prev::Int64
            sel_has_prev::Bool
            mounted::Bool
        end

        const $state_sym = $state_type(
            Int64[],
            Int32[],
            String[],
            $E[],
            _kmap_new(16),
            _kmap_new(16),
            Int32(0),
            Int64(0),
            false,
            false,
        )

        function $create_range_sym(
            st::$state_type,
            items::Vector{$E},
            from_idx::Int,
            to_idx::Int,
            out_keys::Vector{Int64},
            out_doms::Vector{Int32},
            out_strs::Vector{String},
            before_dom_id::Int32,
        )::Nothing
            $create_body
        end

        @noinline function $eff_sym()::Nothing
            items = $items_expr
            st = $state_sym
            st.items = items
            old_keys = st.keys
            old_doms = st.doms
            old_strs = st.strs
            old_len = length(old_keys)
            new_len = length(items)

            # Fast-path 0: Clear all rows (also clear SSR children on initial empty mount)
            if new_len == 0
                if old_len > 0 || !st.mounted
                    _Therapy._wasm_kfor_clear(Int32($fid), Int32($hk))
                    st.keys = Int64[]
                    st.doms = Int32[]
                    st.strs = String[]
                    _kmap_clear!(st.key_to_dom)
                    st.next_dom = Int32(0)
                    st.mounted = true
                end
                return nothing
            end

            # Fast-path 1: Mount from empty (clear any SSR-rendered children first to prevent doubling)
            if old_len == 0
                _Therapy._wasm_kfor_clear(Int32($fid), Int32($hk))
                st.mounted = true
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                nstrs = Vector{String}(undef, new_len)
                $create_range_sym(st, items, 1, new_len, nkeys, ndoms, nstrs, Int32(-1))
                st.keys = nkeys
                st.doms = ndoms
                st.strs = nstrs
                $restore_sel_stmt
                return nothing
            end

            # Keyed diff: common prefix / suffix + endpoint cross-swap loop
            start = 1
            old_end = old_len
            new_end = new_len

            while true
                # 1. Common prefix
                while start <= old_end && start <= new_end
                    item = items[start]
                    k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                    if old_keys[start] != k
                        break
                    end
                    s = $str_expr
                    if s !== old_strs[start]
                        old_strs[start] = s
                        _Therapy._wasm_kfor_set_slot_str(
                            Int32($fid),
                            old_doms[start],
                            Int32(0),
                            $str_update_fn(s),
                        )
                    end
                    start += 1
                end

                # 2. Common suffix
                while old_end >= start && new_end >= start
                    item = items[new_end]
                    k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                    if old_keys[old_end] != k
                        break
                    end
                    s = $str_expr
                    if s !== old_strs[old_end]
                        old_strs[old_end] = s
                        _Therapy._wasm_kfor_set_slot_str(
                            Int32($fid),
                            old_doms[old_end],
                            Int32(0),
                            $str_update_fn(s),
                        )
                    end
                    old_end -= 1
                    new_end -= 1
                end

                # 3. Exact match (in-place update only)
                if start > old_end && start > new_end
                    return nothing
                end

                # 4. Cross-swap endpoints
                if start < old_end && start < new_end
                    k_new_start = _kfor_key_i64(getfield(items[start], $(QuoteNode(kf))))
                    k_new_end = _kfor_key_i64(getfield(items[new_end], $(QuoteNode(kf))))
                    if old_keys[start] == k_new_end && old_keys[old_end] == k_new_start
                        dom_a = old_doms[start]
                        dom_b = old_doms[old_end]
                        after_a = old_doms[start + 1]
                        after_b = old_end < old_len ? old_doms[old_end + 1] : Int32(-1)
                        if start + 1 == old_end
                            _Therapy._wasm_kfor_move_before(
                                Int32($fid),
                                Int32($hk),
                                dom_b,
                                dom_a,
                            )
                        else
                            _Therapy._wasm_kfor_move_before(
                                Int32($fid),
                                Int32($hk),
                                dom_b,
                                after_a,
                            )
                            _Therapy._wasm_kfor_move_before(
                                Int32($fid),
                                Int32($hk),
                                dom_a,
                                after_b,
                            )
                        end
                        old_keys[start] = k_new_start
                        old_keys[old_end] = k_new_end
                        old_doms[start] = dom_b
                        old_doms[old_end] = dom_a
                        tmp_s = old_strs[start]
                        old_strs[start] = old_strs[old_end]
                        old_strs[old_end] = tmp_s
                        item = items[start]
                        s1 = $str_expr
                        if s1 !== old_strs[start]
                            old_strs[start] = s1
                            _Therapy._wasm_kfor_set_slot_str(
                                Int32($fid),
                                dom_b,
                                Int32(0),
                                $str_update_fn(s1),
                            )
                        end
                        item = items[new_end]
                        s2 = $str_expr
                        if s2 !== old_strs[old_end]
                            old_strs[old_end] = s2
                            _Therapy._wasm_kfor_set_slot_str(
                                Int32($fid),
                                dom_a,
                                Int32(0),
                                $str_update_fn(s2),
                            )
                        end
                        start += 1
                        old_end -= 1
                        new_end -= 1
                        continue
                    end
                end
                break
            end

            # 5. Pure insert / append fast-path
            if start > old_end && start <= new_end
                before_dom = old_end < old_len ? old_doms[old_end + 1] : Int32(-1)
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                nstrs = Vector{String}(undef, new_len)
                i = 1
                while i < start
                    nkeys[i] = old_keys[i]
                    ndoms[i] = old_doms[i]
                    nstrs[i] = old_strs[i]
                    i += 1
                end
                $create_range_sym(
                    st,
                    items,
                    start,
                    new_end,
                    nkeys,
                    ndoms,
                    nstrs,
                    before_dom,
                )
                tail_count = old_len - old_end
                j = 1
                while j <= tail_count
                    nkeys[new_end + j] = old_keys[old_end + j]
                    ndoms[new_end + j] = old_doms[old_end + j]
                    nstrs[new_end + j] = old_strs[old_end + j]
                    j += 1
                end
                st.keys = nkeys
                st.doms = ndoms
                st.strs = nstrs
                $restore_sel_stmt
                return nothing
            end

            # 6. Pure remove fast-path
            if start > new_end && start <= old_end
                i = start
                while i <= old_end
                    _Therapy._wasm_kfor_remove(Int32($fid), old_doms[i])
                    _kmap_delete!(st.key_to_dom, old_keys[i])
                    i += 1
                end
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                nstrs = Vector{String}(undef, new_len)
                i = 1
                while i < start
                    nkeys[i] = old_keys[i]
                    ndoms[i] = old_doms[i]
                    nstrs[i] = old_strs[i]
                    i += 1
                end
                tail_count = old_len - old_end
                j = 1
                while j <= tail_count
                    nkeys[start - 1 + j] = old_keys[old_end + j]
                    ndoms[start - 1 + j] = old_doms[old_end + j]
                    nstrs[start - 1 + j] = old_strs[old_end + j]
                    j += 1
                end
                st.keys = nkeys
                st.doms = ndoms
                st.strs = nstrs
                return nothing
            end

            # 7. General middle reconciliation
            mid_new_len = new_end - start + 1
            tmap = st.tmp_map
            _kmap_clear!(tmap)
            i = start
            while i <= old_end
                _kmap_set!(tmap, old_keys[i], Int32(i))
                i += 1
            end

            new_to_old = Vector{Int32}(undef, mid_new_len)
            old_used = Vector{UInt8}(undef, old_end - start + 1)
            i = 1
            while i <= length(old_used)
                old_used[i] = UInt8(0)
                i += 1
            end
            matched = 0
            i = 1
            while i <= mid_new_len
                k = _kfor_key_i64(getfield(items[start + i - 1], $(QuoteNode(kf))))
                oi = _kmap_get(tmap, k)
                if oi >= Int32(0)
                    new_to_old[i] = oi
                    old_used[Int(oi) - start + 1] = UInt8(1)
                    matched += 1
                else
                    new_to_old[i] = Int32(0)
                end
                i += 1
            end

            # 7a. Full replace-all fast-path
            if matched == 0 && start == 1 && old_end == old_len && new_end == new_len
                _Therapy._wasm_kfor_clear(Int32($fid), Int32($hk))
                _kmap_clear!(st.key_to_dom)
                st.next_dom = Int32(0)
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                nstrs = Vector{String}(undef, new_len)
                $create_range_sym(st, items, 1, new_len, nkeys, ndoms, nstrs, Int32(-1))
                st.keys = nkeys
                st.doms = ndoms
                st.strs = nstrs
                $restore_sel_stmt
                return nothing
            end

            # 7b. General keyed middle: remove unused old rows
            i = start
            while i <= old_end
                if old_used[i - start + 1] == UInt8(0)
                    _Therapy._wasm_kfor_remove(Int32($fid), old_doms[i])
                    _kmap_delete!(st.key_to_dom, old_keys[i])
                end
                i += 1
            end

            lis_mask = _compute_lis_mask(new_to_old, mid_new_len)

            nkeys = Vector{Int64}(undef, new_len)
            ndoms = Vector{Int32}(undef, new_len)
            nstrs = Vector{String}(undef, new_len)

            i = 1
            while i < start
                nkeys[i] = old_keys[i]
                ndoms[i] = old_doms[i]
                nstrs[i] = old_strs[i]
                i += 1
            end
            tail_count = old_len - old_end
            j = 1
            while j <= tail_count
                nkeys[new_end + j] = old_keys[old_end + j]
                ndoms[new_end + j] = old_doms[old_end + j]
                nstrs[new_end + j] = old_strs[old_end + j]
                j += 1
            end

            anchor_dom = old_end < old_len ? old_doms[old_end + 1] : Int32(-1)
            m = mid_new_len
            while m >= 1
                ni = start + m - 1
                item = items[ni]
                k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                s = $str_expr
                oi = Int(new_to_old[m])
                if oi == 0
                    dom_id = st.next_dom
                    st.next_dom = dom_id + Int32(1)
                    _kmap_set!(st.key_to_dom, k, dom_id)
                    _Therapy._wasm_kfor_create_i64_str(
                        Int32($fid),
                        Int32($hk),
                        dom_id,
                        k,
                        $str_update_fn(s),
                        anchor_dom,
                    )
                    nkeys[ni] = k
                    ndoms[ni] = dom_id
                    nstrs[ni] = s
                    anchor_dom = dom_id
                else
                    dom_id = old_doms[oi]
                    if s !== old_strs[oi]
                        _Therapy._wasm_kfor_set_slot_str(
                            Int32($fid),
                            dom_id,
                            Int32(0),
                            $str_update_fn(s),
                        )
                    end
                    if lis_mask[m] == UInt8(0)
                        _Therapy._wasm_kfor_move_before(
                            Int32($fid),
                            Int32($hk),
                            dom_id,
                            anchor_dom,
                        )
                    end
                    nkeys[ni] = k
                    ndoms[ni] = dom_id
                    nstrs[ni] = s
                    anchor_dom = dom_id
                end
                m -= 1
            end

            st.keys = nkeys
            st.doms = ndoms
            st.strs = nstrs
            $restore_sel_stmt
            return nothing
        end
    end
end

"""
Generalized multi-slot pure-Julia WasmGC keyed reconciler supporting arbitrary N
dynamic struct fields across text nodes, classes, and attributes (`String`, `Int64`,
`Float64`, `Bool`).
"""
function _emit_general_keyed_for_reconciler_expr(
    plan::KeyedForPlan,
    items_expr::Expr,
    batch_for::Bool,
)::Expr
    fid = plan.for_id
    hk = plan.target_hk
    E = plan.elem_type
    kf = plan.key_field
    dsl = plan.dyn_slots
    has_sel = plan.selector !== nothing
    str_fn = batch_for ? :_fast_to_js_string : :(_WT.to_js_string)

    state_sym = Symbol("_KFOR_STATE_$(fid)")
    state_type = Symbol("_KForState_$(fid)")
    eff_sym = Symbol("_eff_for_$(fid)")

    slot_fields = Expr[]
    slot_inits = Any[]
    slot_old_binds = Expr[]
    slot_clear_stmts = Expr[]
    slot_alloc_stmts = Expr[]
    slot_assign_state_stmts = Expr[]
    slot_copy_prefix_stmts = Expr[]
    slot_copy_suffix_ins_stmts = Expr[]
    slot_copy_suffix_rem_stmts = Expr[]
    slot_swap_meta_stmts = Expr[]

    for (idx1, s) in enumerate(dsl)
        T = _kfor_slot_julia_type(s.kind)
        fsym = Symbol("slot_$(idx1)")
        osym = Symbol("old_slot_$(idx1)")
        nsym = Symbol("new_slot_$(idx1)")
        push!(slot_fields, :($fsym::Vector{$T}))
        push!(slot_inits, :($T[]))
        push!(slot_old_binds, :($osym = st.$fsym))
        push!(slot_clear_stmts, :(st.$fsym = $T[]))
        push!(slot_alloc_stmts, :($nsym = Vector{$T}(undef, new_len)))
        push!(slot_assign_state_stmts, :(st.$fsym = $nsym))
        push!(slot_copy_prefix_stmts, :($nsym[i] = $osym[i]))
        push!(slot_copy_suffix_ins_stmts, :($nsym[new_end + j] = $osym[old_end + j]))
        push!(slot_copy_suffix_rem_stmts, :($nsym[start - 1 + j] = $osym[old_end + j]))
        push!(
            slot_swap_meta_stmts,
            quote
                tmp_slot = $osym[start]
                $osym[start] = $osym[old_end]
                $osym[old_end] = tmp_slot
            end,
        )
    end

    function emit_update_slots(old_idx_expr, dom_expr)
        stmts = Expr[]
        for (idx1, s) in enumerate(dsl)
            osym = Symbol("old_slot_$(idx1)")
            vexpr = _kfor_slot_extract_expr(s)
            cmp = s.kind === :str ?
                :(v !== $osym[$old_idx_expr]) :
                :(v != $osym[$old_idx_expr])
            set_call = _kfor_slot_setter_expr(fid, dom_expr, s, :v, str_fn)
            push!(
                stmts,
                quote
                    let v = $vexpr
                        if $cmp
                            $osym[$old_idx_expr] = v
                            $set_call
                        end
                    end
                end,
            )
        end
        return Expr(:block, stmts...)
    end

    function emit_create_slots(out_idx_expr, dom_expr)
        stmts = Expr[]
        for (idx1, s) in enumerate(dsl)
            nsym = Symbol("new_slot_$(idx1)")
            vexpr = _kfor_slot_extract_expr(s)
            set_call = _kfor_slot_setter_expr(fid, dom_expr, s, :v, str_fn)
            push!(
                stmts,
                quote
                    let v = $vexpr
                        $nsym[$out_idx_expr] = v
                        $set_call
                    end
                end,
            )
        end
        return Expr(:block, stmts...)
    end

    function emit_reuse_slots(new_idx_expr, old_idx_expr, dom_expr)
        stmts = Expr[]
        for (idx1, s) in enumerate(dsl)
            osym = Symbol("old_slot_$(idx1)")
            nsym = Symbol("new_slot_$(idx1)")
            vexpr = _kfor_slot_extract_expr(s)
            cmp = s.kind === :str ?
                :(v !== $osym[$old_idx_expr]) :
                :(v != $osym[$old_idx_expr])
            set_call = _kfor_slot_setter_expr(fid, dom_expr, s, :v, str_fn)
            push!(
                stmts,
                quote
                    let v = $vexpr
                        if $cmp
                            $set_call
                        end
                        $nsym[$new_idx_expr] = v
                    end
                end,
            )
        end
        return Expr(:block, stmts...)
    end

    restore_sel_stmt = if has_sel
        quote
            if st.sel_has_prev
                sdom = _kmap_get(st.key_to_dom, st.sel_prev)
                if sdom >= Int32(0)
                    _Therapy._wasm_kfor_set_class(Int32($fid), sdom, Int32(1))
                end
            end
        end
    else
        :(nothing)
    end

    state_struct = Expr(
        :struct,
        true,
        state_type,
        Expr(
            :block,
            :(keys::Vector{Int64}),
            :(doms::Vector{Int32}),
            :(items::Vector{$E}),
            :(key_to_dom::_KeyDomMap),
            :(tmp_map::_KeyDomMap),
            :(next_dom::Int32),
            :(sel_prev::Int64),
            :(sel_has_prev::Bool),
            :(mounted::Bool),
            slot_fields...,
        ),
    )

    state_ctor = Expr(
        :call,
        state_type,
        :(Int64[]),
        :(Int32[]),
        :($E[]),
        :(_kmap_new(16)),
        :(_kmap_new(16)),
        :(Int32(0)),
        :(Int64(0)),
        false,
        false,
        slot_inits...,
    )

    return quote
        $state_struct
        const $state_sym = $state_ctor

        @noinline function $eff_sym()::Nothing
            items = $items_expr
            st = $state_sym
            st.items = items
            old_keys = st.keys
            old_doms = st.doms
            $(slot_old_binds...)
            old_len = length(old_keys)
            new_len = length(items)

            # Fast-path 0: Clear all rows (also clear SSR children on initial empty mount)
            if new_len == 0
                if old_len > 0 || !st.mounted
                    _Therapy._wasm_kfor_clear(Int32($fid), Int32($hk))
                    st.keys = Int64[]
                    st.doms = Int32[]
                    $(slot_clear_stmts...)
                    _kmap_clear!(st.key_to_dom)
                    st.next_dom = Int32(0)
                    st.mounted = true
                end
                return nothing
            end

            # Fast-path 1: Mount from empty (clear any SSR-rendered children first to prevent doubling)
            if old_len == 0
                _Therapy._wasm_kfor_clear(Int32($fid), Int32($hk))
                st.mounted = true
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                $(slot_alloc_stmts...)
                i = 1
                while i <= new_len
                    item = items[i]
                    k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                    if k < Int64(0) || k > Int64(0x0000ffffffffffff)
                        ok = false
                        st.next_dom -= Int32(i - from_idx)
                        rb = from_idx
                        while rb < i
                            _kmap_delete!(st.key_to_dom, out_keys[rb])
                            rb += 1
                        end
                        break
                    end
                    dom_id = st.next_dom
                    st.next_dom = dom_id + Int32(1)
                    nkeys[i] = k
                    ndoms[i] = dom_id
                    _kmap_set!(st.key_to_dom, k, dom_id)
                    _Therapy._wasm_kfor_create_row(
                        Int32($fid),
                        Int32($hk),
                        dom_id,
                        k,
                        Int32(-1),
                    )
                    $(emit_create_slots(:i, :dom_id))
                    i += 1
                end
                st.keys = nkeys
                st.doms = ndoms
                $(slot_assign_state_stmts...)
                $restore_sel_stmt
                return nothing
            end

            # Keyed diff: prefix / suffix / cross-swap
            start = 1
            old_end = old_len
            new_end = new_len

            while true
                while start <= old_end && start <= new_end
                    item = items[start]
                    k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                    old_keys[start] != k && break
                    $(emit_update_slots(:start, :(old_doms[start])))
                    start += 1
                end

                while old_end >= start && new_end >= start
                    item = items[new_end]
                    k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                    old_keys[old_end] != k && break
                    $(emit_update_slots(:old_end, :(old_doms[old_end])))
                    old_end -= 1
                    new_end -= 1
                end

                if start > old_end && start > new_end
                    return nothing
                end

                if start < old_end && start < new_end
                    k_new_start = _kfor_key_i64(getfield(items[start], $(QuoteNode(kf))))
                    k_new_end = _kfor_key_i64(getfield(items[new_end], $(QuoteNode(kf))))
                    if old_keys[start] == k_new_end && old_keys[old_end] == k_new_start
                        dom_a = old_doms[start]
                        dom_b = old_doms[old_end]
                        after_a = old_doms[start + 1]
                        after_b = old_end < old_len ? old_doms[old_end + 1] : Int32(-1)
                        if start + 1 == old_end
                            _Therapy._wasm_kfor_move_before(
                                Int32($fid),
                                Int32($hk),
                                dom_b,
                                dom_a,
                            )
                        else
                            _Therapy._wasm_kfor_move_before(
                                Int32($fid),
                                Int32($hk),
                                dom_b,
                                after_a,
                            )
                            _Therapy._wasm_kfor_move_before(
                                Int32($fid),
                                Int32($hk),
                                dom_a,
                                after_b,
                            )
                        end
                        old_keys[start] = k_new_start
                        old_keys[old_end] = k_new_end
                        old_doms[start] = dom_b
                        old_doms[old_end] = dom_a
                        $(slot_swap_meta_stmts...)
                        item = items[start]
                        $(emit_update_slots(:start, :dom_b))
                        item = items[new_end]
                        $(emit_update_slots(:old_end, :dom_a))
                        start += 1
                        old_end -= 1
                        new_end -= 1
                        continue
                    end
                end
                break
            end

            # Pure insert / append fast-path
            if start > old_end && start <= new_end
                before_dom = old_end < old_len ? old_doms[old_end + 1] : Int32(-1)
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                $(slot_alloc_stmts...)
                i = 1
                while i < start
                    nkeys[i] = old_keys[i]
                    ndoms[i] = old_doms[i]
                    $(slot_copy_prefix_stmts...)
                    i += 1
                end
                i = start
                while i <= new_end
                    item = items[i]
                    k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                    if k < Int64(0) || k > Int64(0x0000ffffffffffff)
                        ok = false
                        st.next_dom -= Int32(i - from_idx)
                        rb = from_idx
                        while rb < i
                            _kmap_delete!(st.key_to_dom, out_keys[rb])
                            rb += 1
                        end
                        break
                    end
                    dom_id = st.next_dom
                    st.next_dom = dom_id + Int32(1)
                    nkeys[i] = k
                    ndoms[i] = dom_id
                    _kmap_set!(st.key_to_dom, k, dom_id)
                    _Therapy._wasm_kfor_create_row(
                        Int32($fid),
                        Int32($hk),
                        dom_id,
                        k,
                        before_dom,
                    )
                    $(emit_create_slots(:i, :dom_id))
                    i += 1
                end
                tail_count = old_len - old_end
                j = 1
                while j <= tail_count
                    nkeys[new_end + j] = old_keys[old_end + j]
                    ndoms[new_end + j] = old_doms[old_end + j]
                    $(slot_copy_suffix_ins_stmts...)
                    j += 1
                end
                st.keys = nkeys
                st.doms = ndoms
                $(slot_assign_state_stmts...)
                $restore_sel_stmt
                return nothing
            end

            # Pure remove fast-path
            if start > new_end && start <= old_end
                i = start
                while i <= old_end
                    _Therapy._wasm_kfor_remove(Int32($fid), old_doms[i])
                    _kmap_delete!(st.key_to_dom, old_keys[i])
                    i += 1
                end
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                $(slot_alloc_stmts...)
                i = 1
                while i < start
                    nkeys[i] = old_keys[i]
                    ndoms[i] = old_doms[i]
                    $(slot_copy_prefix_stmts...)
                    i += 1
                end
                tail_count = old_len - old_end
                j = 1
                while j <= tail_count
                    nkeys[start - 1 + j] = old_keys[old_end + j]
                    ndoms[start - 1 + j] = old_doms[old_end + j]
                    $(slot_copy_suffix_rem_stmts...)
                    j += 1
                end
                st.keys = nkeys
                st.doms = ndoms
                $(slot_assign_state_stmts...)
                return nothing
            end

            # General middle reconciliation
            mid_new_len = new_end - start + 1
            tmap = st.tmp_map
            _kmap_clear!(tmap)
            i = start
            while i <= old_end
                _kmap_set!(tmap, old_keys[i], Int32(i))
                i += 1
            end

            new_to_old = Vector{Int32}(undef, mid_new_len)
            old_used = Vector{UInt8}(undef, old_end - start + 1)
            i = 1
            while i <= length(old_used)
                old_used[i] = UInt8(0)
                i += 1
            end
            matched = 0
            i = 1
            while i <= mid_new_len
                k = _kfor_key_i64(getfield(items[start + i - 1], $(QuoteNode(kf))))
                oi = _kmap_get(tmap, k)
                if oi >= Int32(0)
                    new_to_old[i] = oi
                    old_used[Int(oi) - start + 1] = UInt8(1)
                    matched += 1
                else
                    new_to_old[i] = Int32(0)
                end
                i += 1
            end

            if matched == 0 && start == 1 && old_end == old_len && new_end == new_len
                _Therapy._wasm_kfor_clear(Int32($fid), Int32($hk))
                _kmap_clear!(st.key_to_dom)
                st.next_dom = Int32(0)
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                $(slot_alloc_stmts...)
                i = 1
                while i <= new_len
                    item = items[i]
                    k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                    if k < Int64(0) || k > Int64(0x0000ffffffffffff)
                        ok = false
                        st.next_dom -= Int32(i - from_idx)
                        rb = from_idx
                        while rb < i
                            _kmap_delete!(st.key_to_dom, out_keys[rb])
                            rb += 1
                        end
                        break
                    end
                    dom_id = st.next_dom
                    st.next_dom = dom_id + Int32(1)
                    nkeys[i] = k
                    ndoms[i] = dom_id
                    _kmap_set!(st.key_to_dom, k, dom_id)
                    _Therapy._wasm_kfor_create_row(
                        Int32($fid),
                        Int32($hk),
                        dom_id,
                        k,
                        Int32(-1),
                    )
                    $(emit_create_slots(:i, :dom_id))
                    i += 1
                end
                st.keys = nkeys
                st.doms = ndoms
                $(slot_assign_state_stmts...)
                $restore_sel_stmt
                return nothing
            end

            i = start
            while i <= old_end
                if old_used[i - start + 1] == UInt8(0)
                    _Therapy._wasm_kfor_remove(Int32($fid), old_doms[i])
                    _kmap_delete!(st.key_to_dom, old_keys[i])
                end
                i += 1
            end

            lis_mask = _compute_lis_mask(new_to_old, mid_new_len)
            nkeys = Vector{Int64}(undef, new_len)
            ndoms = Vector{Int32}(undef, new_len)
            $(slot_alloc_stmts...)

            i = 1
            while i < start
                nkeys[i] = old_keys[i]
                ndoms[i] = old_doms[i]
                $(slot_copy_prefix_stmts...)
                i += 1
            end
            tail_count = old_len - old_end
            j = 1
            while j <= tail_count
                nkeys[new_end + j] = old_keys[old_end + j]
                ndoms[new_end + j] = old_doms[old_end + j]
                $(slot_copy_suffix_ins_stmts...)
                j += 1
            end

            anchor_dom = old_end < old_len ? old_doms[old_end + 1] : Int32(-1)
            m = mid_new_len
            while m >= 1
                ni = start + m - 1
                item = items[ni]
                k = _kfor_key_i64(getfield(item, $(QuoteNode(kf))))
                oi = Int(new_to_old[m])
                if oi == 0
                    dom_id = st.next_dom
                    st.next_dom = dom_id + Int32(1)
                    _kmap_set!(st.key_to_dom, k, dom_id)
                    _Therapy._wasm_kfor_create_row(
                        Int32($fid),
                        Int32($hk),
                        dom_id,
                        k,
                        anchor_dom,
                    )
                    $(emit_create_slots(:ni, :dom_id))
                    nkeys[ni] = k
                    ndoms[ni] = dom_id
                    anchor_dom = dom_id
                else
                    dom_id = old_doms[oi]
                    $(emit_reuse_slots(:ni, :oi, :dom_id))
                    if lis_mask[m] == UInt8(0)
                        _Therapy._wasm_kfor_move_before(
                            Int32($fid),
                            Int32($hk),
                            dom_id,
                            anchor_dom,
                        )
                    end
                    nkeys[ni] = k
                    ndoms[ni] = dom_id
                    anchor_dom = dom_id
                end
                m -= 1
            end

            st.keys = nkeys
            st.doms = ndoms
            $(slot_assign_state_stmts...)
            $restore_sel_stmt
            return nothing
        end
    end
end

"""
Generate the JS host import implementation for `"kfor"` plus delegated item event listeners.
"""
function _emit_keyed_for_js(plans::Vector{KeyedForPlan})::Tuple{
    Vector{String},
    Vector{String},
}
    init_parts = String[]
    post_hydrate_parts = String[]

    push!(
        init_parts,
        "      var _kf_r = {}, _kf_s = {}, _kf_tpl = {}, _kf_cls = {}, _kf_sel = {};",
    )
    for p in plans
        fid = p.for_id
        tpl_js = _esc_js_str(p.template_html)
        on_cls = p.selector !== nothing ? _esc_js_str(p.selector.on_class) : ""
        off_cls = p.selector !== nothing ? _esc_js_str(p.selector.off_class) : ""
        sel_path = p.selector !== nothing ? p.selector.dom_path : ""
        push!(
            init_parts,
            "      var _t$(fid)=document.createElement('template');_t$(fid).innerHTML='$(tpl_js)';",
        )
        push!(init_parts, "      _kf_tpl[$(fid)]=_t$(fid).content.firstChild;")
        push!(init_parts, "      _kf_r[$(fid)]=[];_kf_s[$(fid)]=[];_kf_sel[$(fid)]=[];")
        push!(init_parts, "      _kf_cls[$(fid)]=['$(off_cls)','$(on_cls)'];")

        set_sel_stmt = p.selector === nothing ?
            "" :
            isempty(sel_path) ?
                "_kf_sel[$(fid)][d]=tr;" :
                "_kf_sel[$(fid)][d]=tr$(sel_path);"

        if _is_fast_single_str_plan(p)
            key_path = p.key_slot !== nothing ? p.key_slot.dom_path : ""
            str_path = p.str_slot !== nothing ? p.str_slot.dom_path : ""
            set_key_stmt = isempty(key_path) ? "" : "tr$(key_path).nodeValue=k;"
            set_str_stmt = isempty(str_path) ?
                "" :
                "var s0=tr$(str_path);s0.nodeValue=v;slots[d]=s0;"
            push!(
                init_parts,
                "      function _kf_mk_$(fid)(d,k,v){var tr=_kf_tpl[$(fid)].cloneNode(true);tr._k=k;_kf_r[$(fid)][d]=tr;$(set_sel_stmt)var slots=_kf_s[$(fid)];$(set_key_stmt)$(set_str_stmt)return tr;}",
            )
            push!(
                init_parts,
                "      function _kf_upd_$(fid)(d,si,v){var s=_kf_s[$(fid)][d];if(s)s.nodeValue=v;}",
            )
        else
            # General multi-slot row factory + per-slot updater
            key_stmts = String[]
            for ks in p.key_slots
                el_expr = "tr" * ks.dom_path
                if ks.target === :text
                    push!(key_stmts, "$(el_expr).nodeValue=String(k);")
                elseif ks.target === :class
                    push!(key_stmts, "$(el_expr).className=String(k);")
                else
                    push!(
                        key_stmts,
                        "$(el_expr).setAttribute('$(_esc_js_str(ks.attr_name))',String(k));",
                    )
                end
            end
            slot_refs = ["tr" * ds.dom_path for ds in p.dyn_slots]
            push!(
                init_parts,
                "      function _kf_mkrow_$(fid)(d,k){var tr=_kf_tpl[$(fid)].cloneNode(true);tr._k=k;_kf_r[$(fid)][d]=tr;$(set_sel_stmt)$(join(key_stmts))_kf_s[$(fid)][d]=[$(join(slot_refs, ","))];return tr;}",
            )
            upd_cases = String[]
            for ds in p.dyn_slots
                si = ds.slot_idx
                if ds.target === :text
                    push!(upd_cases, "if(si===$(si))s[$(si)].nodeValue=v;")
                elseif ds.target === :class
                    push!(upd_cases, "if(si===$(si))s[$(si)].className=v;")
                elseif ds.target === :prop
                    aname = _esc_js_str(ds.attr_name)
                    push!(upd_cases, "if(si===$(si))s[$(si)]['$(aname)']=(v===true||v==='true');")
                else
                    aname = _esc_js_str(ds.attr_name)
                    push!(upd_cases, "if(si===$(si))s[$(si)].setAttribute('$(aname)',v);")
                end
            end
            push!(
                init_parts,
                "      function _kf_upd_$(fid)(d,si,v){var s=_kf_s[$(fid)][d];if(!s)return;$(join(upd_cases, "else "))}",
            )
        end
    end

    fast_plans = [p for p in plans if _is_fast_single_str_plan(p)]
    gen_plans = [p for p in plans if !_is_fast_single_str_plan(p)]

    mk_cases = join(
        ["if(f===$(p.for_id))tr=_kf_mk_$(p.for_id)(d,k,v);" for p in fast_plans],
        "else ",
    )
    mkrow_cases = join(
        ["if(f===$(p.for_id))tr=_kf_mkrow_$(p.for_id)(d,k);" for p in gen_plans],
        "else ",
    )
    upd_dispatch = join(
        ["if(f===$(p.for_id))_kf_upd_$(p.for_id)(d,si,v);" for p in plans],
        "else ",
    )

    batch_cases = String[]
    for p in fast_plans
        fid = p.for_id
        key_path = p.key_slot !== nothing ? p.key_slot.dom_path : ""
        str_path = p.str_slot !== nothing ? p.str_slot.dom_path : ""
        sel_path = p.selector !== nothing ? p.selector.dom_path : ""
        set_key_stmt = isempty(key_path) ? "" : "tr$(key_path).nodeValue=k;"
        set_str_stmt = isempty(str_path) ?
            "" :
            "var s0=tr$(str_path);s0.nodeValue=v;slots[d]=s0;"
        set_sel_stmt = p.selector === nothing ?
            "" :
            isempty(sel_path) ? "sels[d]=tr;" : "sels[d]=tr$(sel_path);"
        push!(
            batch_cases,
            """if(f===$(fid)){var tpl=_kf_tpl[$(fid)],rows=_kf_r[$(fid)],slots=_kf_s[$(fid)],sels=_kf_sel[$(fid)],pos=0;var ref=bd>=0?rows[bd]:null;for(var i=0;i<cnt;i++){var d=(packed.charCodeAt(pos)|(packed.charCodeAt(pos+1)<<16))|0;var k=packed.charCodeAt(pos+2)+packed.charCodeAt(pos+3)*65536+packed.charCodeAt(pos+4)*4294967296;var sl=packed.charCodeAt(pos+5);pos+=6;var v=packed.slice(pos,pos+sl);pos+=sl;var tr=tpl.cloneNode(true);tr._k=k;rows[d]=tr;$(set_sel_stmt)$(set_key_stmt)$(set_str_stmt)if(ref)tb.insertBefore(tr,ref);else tb.appendChild(tr);}}""",
        )
    end

    push!(
        init_parts,
        """      _io.kfor={
        clear:function(f,hk){var n=_io._n[hk];if(n)n.textContent='';_kf_r[f]=[];_kf_s[f]=[];_kf_sel[f]=[];},
        create_i64_str:function(f,hk,d,kb,v,bd){var k=Number(kb),tr;$(mk_cases)var n=_io._n[hk];if(n&&tr){if(bd>=0)n.insertBefore(tr,_kf_r[f][bd]);else n.appendChild(tr);}},
        create_batch:function(f,hk,cnt,packed,bd){var tb=_io._n[hk];if(!tb)return;$(join(batch_cases, "else "))},
        create_row:function(f,hk,d,kb,bd){var k=Number(kb),tr;$(mkrow_cases)var n=_io._n[hk];if(n&&tr){if(bd>=0)n.insertBefore(tr,_kf_r[f][bd]);else n.appendChild(tr);}},
        move_before:function(f,hk,d,bd){var n=_io._n[hk],r=_kf_r[f];if(n&&r[d])n.insertBefore(r[d],bd>=0?r[bd]:null);},
        remove:function(f,d){var r=_kf_r[f];if(r[d]){r[d].remove();r[d]=null;_kf_s[f][d]=null;_kf_sel[f][d]=null;}},
        set_slot_str:function(f,d,si,v){$(upd_dispatch)},
        set_slot_i64:function(f,d,si,vb){var v=String(Number(vb));$(upd_dispatch)},
        set_slot_f64:function(f,d,si,vn){var v=String(vn);$(upd_dispatch)},
        set_slot_bool:function(f,d,si,vb){var v=vb?'true':'false';$(upd_dispatch)},
        set_class:function(f,d,on){var el=_kf_sel[f][d]||_kf_r[f][d];if(el)el.className=_kf_cls[f][on?1:0];}
      };""",
    )

    # Delegated event listeners on each keyed For container (1 listener per event type)
    for p in plans
        isempty(p.handlers) && continue
        fid = p.for_id
        hk = p.target_hk
        by_ev = Dict{String, Vector{_KeyedForHandler}}()
        for h in p.handlers
            push!(get!(by_ev, h.dom_event, _KeyedForHandler[]), h)
        end
        root_tag_upper = uppercase(p.root_tag)
        for (dom_ev, hs) in sort(collect(by_ev))
            checks = String[]
            for h in hs
                target_expr = "row" * h.dom_path
                push!(
                    checks,
                    "if($(target_expr)&&($(target_expr)===t||$(target_expr).contains(t))){try{ex._kfh_$(fid)_$(h.handler_idx)(BigInt(row._k));_io.present();}catch(err){_repErr(err);}return;}",
                )
            end
            push!(
                post_hydrate_parts,
                "        if(hk_$(hk))hk_$(hk).addEventListener('$(dom_ev)',function(e){var t=e.target,row=t;while(row&&row!==hk_$(hk)&&row.tagName!=='$(root_tag_upper)'){row=row.parentNode;}if(!row||row===hk_$(hk)||row._k===undefined)return;$(join(checks, ""))},_ac?{signal:_ac.signal}:false);",
            )
        end
    end

    return (init_parts, post_hydrate_parts)
end
