# KeyedForRuntime.jl — Pure-Julia WasmGC Keyed For() Compiler & Reconciler
#
# Compiles keyed `For(items; key = fn) do item ... end` inside `@island` components to:
#   1. Static HTML `<template>` string with pre-created placeholder text nodes
#      (zero `innerHTML` per update, zero `createElement` per cell).
#   2. Deterministic DOM traversal paths (`firstChild`/`nextSibling`) to dynamic slots
#      and delegated event targets (zero extra DOM attributes, zero per-row listeners).
#   3. A 100% pure-Julia keyed reconciler compiled to WasmGC via `WasmTarget.jl`:
#      - Clear fast-path (1 DOM op)
#      - Common prefix & suffix skip with O(1) `!==` (`ref.eq`) text-slot dirty checks
#      - Pure append fast-path (batched or per-row)
#      - Pure remove fast-path (O(delta) DOM ops)
#      - Endpoint cross-swap fast-path (2 `insertBefore` DOM ops)
#      - Replace-all fast-path (1 clear + batch create)
#      - General middle keyed reconciliation with open-addressed Int64→Int32 map + LIS
#   4. O(1) `create_selector` / `BindClass` effect updating only old & new selected rows.
#   5. Optional `WasmArray{WasmI16}` → `wasm:js-string.fromCharCodeArray` batch packing
#      to amortize Wasm→JS crossings across contiguous new-row runs.

# ─── Field & Selector Markers for Template Analysis ───

struct _ForFieldRef
    field::Symbol
end

Base.getproperty(::_ForItemRef, f::Symbol) = _ForFieldRef(f)
Base.string(::_ForFieldRef) = ""
Base.show(io::IO, ::_ForFieldRef) = print(io, "")
Base.show(io::IO, ::MIME"text/plain", ::_ForFieldRef) = print(io, "")

struct _KeyedForSlot
    slot_idx::Int          # 0-based slot index
    field::Symbol          # struct field name (e.g. :id, :label)
    kind::Symbol           # :key_i64 or :str
    dom_path::String       # JS path from cloned root (e.g. ".firstChild.nextSibling.firstChild.firstChild")
end

struct _KeyedForHandler
    handler_idx::Int       # 0-based index within this For node
    event::Symbol          # :on_click, etc.
    dom_event::String      # "click", etc.
    dom_path::String       # JS path from cloned root to the target element (e.g. ".firstChild.nextSibling.firstChild")
    closure::Function      # original user closure capturing _ForFieldRef(:id) or similar
    key_field_indices::Vector{Int} # closure field indices whose captured value was _ForFieldRef
end

struct _KeyedForSelector
    signal_id::UInt64
    on_class::String
    off_class::String
end

struct KeyedForPlan
    for_id::Int
    target_hk::Int
    elem_type::DataType
    key_field::Symbol
    str_slot::Union{_KeyedForSlot, Nothing}
    key_slot::Union{_KeyedForSlot, Nothing}
    all_slots::Vector{_KeyedForSlot}
    selector::Union{_KeyedForSelector, Nothing}
    handlers::Vector{_KeyedForHandler}
    template_html::String
    root_tag::String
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
    slots::Vector{_KeyedForSlot},
    handlers::Vector{_KeyedForHandler},
    selector_ref::Ref{Union{_KeyedForSelector, Nothing}},
    is_root::Bool,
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
            # Inspect closure captures for _ForFieldRef
            ct = typeof(val)
            kf_idxs = Int[]
            for (fi, fn) in enumerate(fieldnames(ct))
                if isdefined(val, fn) && getfield(val, fn) isa _ForFieldRef
                    push!(kf_idxs, fi)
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
                ),
            )
            continue
        end
        key == :dark_mode && continue
        attr_name = replace(key_str, "_" => "-")

        if val isa BindClass && is_root && val.key isa _ForFieldRef
            sid = get(getter_map, val.selector.source, nothing)
            if sid !== nothing
                selector_ref[] = _KeyedForSelector(sid, val.on_class, val.off_class)
            end
            if !isempty(val.off_class)
                push!(html_parts, " ", attr_name, "=\"", _esc_html_attr(val.off_class), "\"")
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
    for child in node.children
        child === nothing && continue
        dom_child_idx += 1
        cpath = _child_path_js(path_js, dom_child_idx)
        if child isa VNode
            _walk_keyed_template!(
                child,
                cpath,
                html_parts,
                slots,
                handlers,
                selector_ref,
                false,
                key_field,
                elem_type,
                getter_map,
            )
        elseif child isa _ForFieldRef
            fname = getfield(child, :field)
            ft = fieldtype(elem_type, fname)
            kind = fname === key_field && ft <: Integer ? :key_i64 :
                   ft <: AbstractString ? :str : :i64
            # Put a single space placeholder so the cloned template ALREADY has a Text node
            # and runtime updates only touch `textNode.nodeValue = v` (zero Text node alloc!).
            push!(html_parts, " ")
            push!(slots, _KeyedForSlot(length(slots), fname, kind, cpath))
        elseif child isa AbstractString
            push!(html_parts, escape_html(child))
        elseif child isa Number
            push!(html_parts, string(child))
        end
    end

    push!(html_parts, "</", tag, ">")
end

"""
    _analyze_keyed_for(f::AnalyzedFor, elem_type::DataType, getter_map) -> Union{KeyedForPlan, Nothing}

Analyze a keyed `For(items; key = fn)` node whose elements are concrete structs `elem_type`.
Returns a `KeyedForPlan` describing the static `<template>`, dynamic text slots,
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
    slots = _KeyedForSlot[]
    handlers = _KeyedForHandler[]
    selector_ref = Ref{Union{_KeyedForSelector, Nothing}}(nothing)

    _walk_keyed_template!(
        marker_vnode,
        "",
        html_parts,
        slots,
        handlers,
        selector_ref,
        true,
        key_field,
        elem_type,
        getter_map,
    )

    key_slot = nothing
    str_slot = nothing
    for s in slots
        if s.kind == :key_i64 && key_slot === nothing
            key_slot = s
        elseif s.kind == :str && str_slot === nothing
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
        slots,
        selector_ref[],
        handlers,
        join(html_parts),
        string(marker_vnode.tag),
    )
end

# ─── Pure-Julia Keyed Reconciler & Fast String Packing (WasmGC) ───

"""
Emit pure-Julia open-addressed `Int64 → Int32` map, fast ASCII `to_js_string`,
and `WasmArray{WasmI16}` batch packer shared across all keyed `For` nodes in an island.
"""
function _emit_keyed_for_shared_helpers_expr()::Expr
    return quote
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
                _kmap_rehash!(m, m.count * 2 >= length(m.states) ? length(m.states) * 2 : length(m.states))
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
        # Avoids UTF-8 multi-byte branch chain on pure ASCII strings (99%+ of DOM text).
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
        # Returns Vector{UInt8} of length `n` with 1 at LIS positions.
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
Emit the per-For pure-Julia state struct, batch packer, keyed reconciler, and
optional O(1) selector effect for one `KeyedForPlan`.
"""
function _emit_keyed_for_reconciler_expr(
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

    state_sym = Symbol("_KFOR_STATE_$(fid)")
    state_type = Symbol("_KForState_$(fid)")
    eff_sym = Symbol("_eff_for_$(fid)")
    create_range_sym = Symbol("_kfor_create_range_$(fid)")
    pack_batch_sym = Symbol("_kfor_pack_batch_$(fid)")
    str_expr = has_str ? :(getfield(item, $(QuoteNode(sf)))) : :("")

    # Batch creation helper vs per-row creation helper
    create_body = if batch_for
        quote
            cnt = to_idx - from_idx + 1
            cnt <= 0 && return nothing
            # Check total UTF-16 code units and ASCII purity in one pass
            # Frame per row: [dom_lo, dom_hi, key_lo, key_mid, key_hi, slen, chars...]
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
                    k = Int64(getfield(item, $(QuoteNode(kf))))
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
                        # Roll back next_dom and fall through to per-row UTF-8 path
                        st.next_dom -= Int32(i - from_idx + 1)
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
                k = Int64(getfield(item, $(QuoteNode(kf))))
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
                k = Int64(getfield(item, $(QuoteNode(kf))))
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
            key_to_dom::_KeyDomMap
            tmp_map::_KeyDomMap
            next_dom::Int32
            sel_prev::Int64
        end

        const $state_sym = $state_type(
            Int64[],
            Int32[],
            String[],
            _kmap_new(16),
            _kmap_new(16),
            Int32(0),
            Int64(0),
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
            old_keys = st.keys
            old_doms = st.doms
            old_strs = st.strs
            old_len = length(old_keys)
            new_len = length(items)

            # Fast-path 0: Clear all rows
            if new_len == 0
                if old_len > 0
                    _Therapy._wasm_kfor_clear(Int32($fid), Int32($hk))
                    st.keys = Int64[]
                    st.doms = Int32[]
                    st.strs = String[]
                    _kmap_clear!(st.key_to_dom)
                    st.next_dom = Int32(0)
                end
                return nothing
            end

            # Fast-path 1: Mount from empty
            if old_len == 0
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                nstrs = Vector{String}(undef, new_len)
                $create_range_sym(st, items, 1, new_len, nkeys, ndoms, nstrs, Int32(-1))
                st.keys = nkeys
                st.doms = ndoms
                st.strs = nstrs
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
                    k = Int64(getfield(item, $(QuoteNode(kf))))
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
                    k = Int64(getfield(item, $(QuoteNode(kf))))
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

                # 3. Exact match (in-place update only, e.g. partial update every 10th)
                if start > old_end && start > new_end
                    return nothing
                end

                # 4. Cross-swap endpoints (e.g. swap rows 2 & 999 in O(1) = 2 insertBefore!)
                if start < old_end && start < new_end
                    k_new_start = Int64(getfield(items[start], $(QuoteNode(kf))))
                    k_new_end = Int64(getfield(items[new_end], $(QuoteNode(kf))))
                    if old_keys[start] == k_new_end && old_keys[old_end] == k_new_start
                        dom_a = old_doms[start]
                        dom_b = old_doms[old_end]
                        after_a = old_doms[start + 1]
                        after_b = old_end < old_len ? old_doms[old_end + 1] : Int32(-1)
                        # Move dom_b before after_a (taking dom_a's slot), and dom_a before after_b
                        if start + 1 == old_end
                            _Therapy._wasm_kfor_move_before(Int32($fid), Int32($hk), dom_b, dom_a)
                        else
                            _Therapy._wasm_kfor_move_before(Int32($fid), Int32($hk), dom_b, after_a)
                            _Therapy._wasm_kfor_move_before(Int32($fid), Int32($hk), dom_a, after_b)
                        end
                        # Swap metadata in place
                        old_keys[start] = k_new_start
                        old_keys[old_end] = k_new_end
                        old_doms[start] = dom_b
                        old_doms[old_end] = dom_a
                        tmp_s = old_strs[start]
                        old_strs[start] = old_strs[old_end]
                        old_strs[old_end] = tmp_s
                        # Check string updates on swapped endpoints
                        item = items[start]
                        s1 = $str_expr
                        if s1 !== old_strs[start]
                            old_strs[start] = s1
                            _Therapy._wasm_kfor_set_slot_str(Int32($fid), dom_b, Int32(0), $str_update_fn(s1))
                        end
                        item = items[new_end]
                        s2 = $str_expr
                        if s2 !== old_strs[old_end]
                            old_strs[old_end] = s2
                            _Therapy._wasm_kfor_set_slot_str(Int32($fid), dom_a, Int32(0), $str_update_fn(s2))
                        end
                        start += 1
                        old_end -= 1
                        new_end -= 1
                        continue
                    end
                end
                break
            end

            # 5. Pure insert / append fast-path (e.g. append 1k rows)
            if start > old_end && start <= new_end
                before_dom = old_end < old_len ? old_doms[old_end + 1] : Int32(-1)
                nkeys = Vector{Int64}(undef, new_len)
                ndoms = Vector{Int32}(undef, new_len)
                nstrs = Vector{String}(undef, new_len)
                # Copy prefix
                i = 1
                while i < start
                    nkeys[i] = old_keys[i]
                    ndoms[i] = old_doms[i]
                    nstrs[i] = old_strs[i]
                    i += 1
                end
                # Create inserted/appended range
                $create_range_sym(st, items, start, new_end, nkeys, ndoms, nstrs, before_dom)
                # Copy suffix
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
                return nothing
            end

            # 6. Pure remove fast-path (e.g. remove single row in 1 DOM op!)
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

            # 7. General middle reconciliation (replace-all fast-path + LIS general case)
            mid_new_len = new_end - start + 1
            tmap = st.tmp_map
            _kmap_clear!(tmap)
            i = start
            while i <= old_end
                _kmap_set!(tmap, old_keys[i], Int32(i))
                i += 1
            end

            # Map each new middle item to its old index (0 = brand new)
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
                k = Int64(getfield(items[start + i - 1], $(QuoteNode(kf))))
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

            # 7a. Full replace-all fast-path (zero overlapping keys, full span)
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

            # Compute LIS on reused old indices so stationary DOM nodes never move
            lis_mask = _compute_lis_mask(new_to_old, mid_new_len)

            nkeys = Vector{Int64}(undef, new_len)
            ndoms = Vector{Int32}(undef, new_len)
            nstrs = Vector{String}(undef, new_len)

            # Copy prefix & suffix metadata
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

            # Walk backwards from new_end down to start to place/create nodes before anchor
            anchor_dom = old_end < old_len ? old_doms[old_end + 1] : Int32(-1)
            m = mid_new_len
            while m >= 1
                ni = start + m - 1
                item = items[ni]
                k = Int64(getfield(item, $(QuoteNode(kf))))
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
                        _Therapy._wasm_kfor_set_slot_str(Int32($fid), dom_id, Int32(0), $str_update_fn(s))
                    end
                    if lis_mask[m] == UInt8(0)
                        _Therapy._wasm_kfor_move_before(Int32($fid), Int32($hk), dom_id, anchor_dom)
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
            return nothing
        end
    end
end

"""
Generate the JS host import implementation for `"kfor"` plus delegated item event listeners.
"""
function _emit_keyed_for_js(plans::Vector{KeyedForPlan})::Tuple{Vector{String}, Vector{String}}
    init_parts = String[]
    post_hydrate_parts = String[]

    push!(init_parts, "      var _kf_r = {}, _kf_s = {}, _kf_tpl = {}, _kf_cls = {};")
    for p in plans
        fid = p.for_id
        tpl_js = _esc_js_str(p.template_html)
        on_cls = p.selector !== nothing ? _esc_js_str(p.selector.on_class) : ""
        off_cls = p.selector !== nothing ? _esc_js_str(p.selector.off_class) : ""
        push!(init_parts, "      var _t$(fid)=document.createElement('template');_t$(fid).innerHTML='$(tpl_js)';")
        push!(init_parts, "      _kf_tpl[$(fid)]=_t$(fid).content.firstChild;")
        push!(init_parts, "      _kf_r[$(fid)]=[];_kf_s[$(fid)]=[];")
        push!(init_parts, "      _kf_cls[$(fid)]=['$(off_cls)','$(on_cls)'];")

        # Generate fast monomorphic row-instantiator closure for this specific template
        key_path = p.key_slot !== nothing ? p.key_slot.dom_path : ""
        str_path = p.str_slot !== nothing ? p.str_slot.dom_path : ""
        set_key_stmt = isempty(key_path) ? "" : "tr$(key_path).nodeValue=k;"
        set_str_stmt = isempty(str_path) ? "" : "var s0=tr$(str_path);s0.nodeValue=v;slots[d]=s0;"
        push!(
            init_parts,
            "      function _kf_mk_$(fid)(d,k,v){var tr=_kf_tpl[$(fid)].cloneNode(true);tr._k=k;_kf_r[$(fid)][d]=tr;var slots=_kf_s[$(fid)];$(set_key_stmt)$(set_str_stmt)return tr;}",
        )
    end

    # Dispatch helpers for create_i64_str & create_batch
    mk_cases = join(["if(f===$(p.for_id))tr=_kf_mk_$(p.for_id)(d,k,v);" for p in plans], "else ")
    batch_cases = String[]
    for p in plans
        fid = p.for_id
        key_path = p.key_slot !== nothing ? p.key_slot.dom_path : ""
        str_path = p.str_slot !== nothing ? p.str_slot.dom_path : ""
        set_key_stmt = isempty(key_path) ? "" : "tr$(key_path).nodeValue=k;"
        set_str_stmt = isempty(str_path) ? "" : "var s0=tr$(str_path);s0.nodeValue=v;slots[d]=s0;"
        push!(
            batch_cases,
            """if(f===$(fid)){var tpl=_kf_tpl[$(fid)],rows=_kf_r[$(fid)],slots=_kf_s[$(fid)],pos=0;var ref=bd>=0?rows[bd]:null;for(var i=0;i<cnt;i++){var d=(packed.charCodeAt(pos)|(packed.charCodeAt(pos+1)<<16))|0;var k=packed.charCodeAt(pos+2)+packed.charCodeAt(pos+3)*65536+packed.charCodeAt(pos+4)*4294967296;var sl=packed.charCodeAt(pos+5);pos+=6;var v=packed.slice(pos,pos+sl);pos+=sl;var tr=tpl.cloneNode(true);tr._k=k;rows[d]=tr;$(set_key_stmt)$(set_str_stmt)if(ref)tb.insertBefore(tr,ref);else tb.appendChild(tr);}}""",
        )
    end

    push!(
        init_parts,
        """      _io.kfor={
        clear:function(f,hk){var n=_io._n[hk];if(n)n.textContent='';_kf_r[f]=[];_kf_s[f]=[];},
        create_i64_str:function(f,hk,d,kb,v,bd){var k=Number(kb),tr;$(mk_cases)var n=_io._n[hk];if(n){if(bd>=0)n.insertBefore(tr,_kf_r[f][bd]);else n.appendChild(tr);}},
        create_batch:function(f,hk,cnt,packed,bd){var tb=_io._n[hk];if(!tb)return;$(join(batch_cases, "else "))},
        move_before:function(f,hk,d,bd){var n=_io._n[hk],r=_kf_r[f];if(n&&r[d])n.insertBefore(r[d],bd>=0?r[bd]:null);},
        remove:function(f,d){var r=_kf_r[f];if(r[d]){r[d].remove();r[d]=null;_kf_s[f][d]=null;}},
        set_slot_str:function(f,d,si,v){var s=_kf_s[f][d];if(s)s.nodeValue=v;},
        set_class:function(f,d,on){var r=_kf_r[f][d];if(r)r.className=_kf_cls[f][on?1:0];}
      };""",
    )

    # Delegated event listeners on each keyed For container (1 listener per event type!)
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
                    "if($(target_expr)&&($(target_expr)===t||$(target_expr).contains(t))){ex._kfh_$(fid)_$(h.handler_idx)(BigInt(row._k));_io.present();return;}",
                )
            end
            push!(
                post_hydrate_parts,
                "        if(hk_$(hk))hk_$(hk).addEventListener('$(dom_ev)',function(e){var t=e.target,row=t;while(row&&row!==hk_$(hk)&&row.tagName!=='$(root_tag_upper)'){row=row.parentNode;}if(!row||row===hk_$(hk)||row._k===undefined)return;$(join(checks, ""))});",
            )
        end
    end

    return (init_parts, post_hydrate_parts)
end
