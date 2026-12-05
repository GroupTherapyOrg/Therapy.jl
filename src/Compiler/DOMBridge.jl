# DOMBridge.jl — Host-module DOM imports for WasmTarget v2 islands
#
# Single source of truth pairing:
# 1. `DOM_IMPORTS` — JS shim bodies emitted into `window.__tw.io(island).dom`
# 2. `@noinline _wasm_dom_*` / `_wasm_for_*` — typed Julia `ccall` stubs compiled
#    by `WasmTarget.compile(...; host_modules = [...])`.
#
# DOM elements and Show DocumentFragments are indexed once at hydration time by
# integer hydration key (`hk::Int32`) into per-island maps (`_n`, `_f`, `_fb`),
# eliminating per-update `querySelector` calls and raw WasmGC externref globals.
# Strings cross the JS boundary natively as `WasmTarget.WasmExternRef` via
# `WasmTarget.to_js_string` / `WasmTarget.from_js_string` (`wasm:js-string`).

import WasmTarget
const _WT = WasmTarget

# ─── DOM Import Registry ───

"""
    DOMImport(name, js_params, js_body)

Describes one function in the `"dom"` host import module provided by
`window.__tw.io(island)`. `dom_shims_js()` generates the JS object from
`DOM_IMPORTS`.
"""
struct DOMImport
    name::String
    js_params::String
    js_body::String
end

const DOM_IMPORTS = DOMImport[
    # ─── Text content ───
    DOMImport("set_text_i64", "hk,v", "if(_n[hk])_n[hk].textContent=String(Number(v))"),
    DOMImport("set_text_f64", "hk,v", "if(_n[hk])_n[hk].textContent=String(v)"),
    DOMImport("set_text_bool", "hk,v", "if(_n[hk])_n[hk].textContent=v?'true':'false'"),
    DOMImport("set_text_str", "hk,s", "if(_n[hk])_n[hk].textContent=s"),
    # ─── Form values ───
    DOMImport("set_value_i64", "hk,v", "if(_n[hk])_n[hk].value=String(Number(v))"),
    DOMImport("set_value_f64", "hk,v", "if(_n[hk])_n[hk].value=String(v)"),
    DOMImport("set_value_bool", "hk,v", "if(_n[hk])_n[hk].value=v?'true':'false'"),
    DOMImport("set_value_str", "hk,s", "if(_n[hk])_n[hk].value=s"),
    # ─── Class names ───
    DOMImport("set_class_i64", "hk,v", "if(_n[hk])_n[hk].className=String(Number(v))"),
    DOMImport("set_class_f64", "hk,v", "if(_n[hk])_n[hk].className=String(v)"),
    DOMImport("set_class_bool", "hk,v", "if(_n[hk])_n[hk].className=v?'true':'false'"),
    DOMImport("set_class_str", "hk,s", "if(_n[hk])_n[hk].className=s"),
    # ─── Attributes (e.g. BindBool) & Modal Dialogs (BindModal) ───
    DOMImport(
        "set_attr_str",
        "hk,a,v",
        "var el=_n[hk];if(el){var _bp={disabled:'disabled',checked:'checked',selected:'selected',open:'open',readonly:'readOnly',required:'required',hidden:'hidden',multiple:'multiple',novalidate:'noValidate',autofocus:'autofocus',autoplay:'autoplay',controls:'controls',loop:'loop',muted:'muted',playsinline:'playsInline',default:'default',formnovalidate:'formNoValidate',nomodule:'noModule',reversed:'reversed'};var la=String(a).toLowerCase();var p=_bp[la];if(p){var on=(v!==''&&v!=='false'&&v!=='0'&&v!==null&&v!==undefined);if(on){el.setAttribute(la,v==='true'?'':v);if(p in el)el[p]=true;}else{el.removeAttribute(la);if(p in el)el[p]=false;}}else{el.setAttribute(a,v);}}",
    ),
    DOMImport(
        "set_dialog_open",
        "hk,v",
        "var d=_n[hk];if(d){if(v){if(!d.open&&d.showModal)d.showModal();}else{if(d.open&&d.close)d.close();}}",
    ),
    # ─── innerHTML ───
    DOMImport("set_inner_html", "hk,h", "if(_n[hk])_n[hk].innerHTML=h"),
    # ─── Show swap: move children between container and DocumentFragment ───
    DOMImport(
        "show_swap",
        "hk,s",
        "var c=_n[hk],f=_f[hk];if(c&&f){if(s){while(f.firstChild)c.appendChild(f.firstChild);}else{while(c.firstChild)f.appendChild(c.firstChild);}}",
    ),
    DOMImport(
        "show_swap_fb",
        "hk,fbhk,s",
        "var c=_n[hk],f=_f[hk],fc=_n[fbhk],ff=_fb[hk];if(c&&f&&fc&&ff){if(s){while(fc.firstChild)ff.appendChild(fc.firstChild);while(f.firstChild)c.appendChild(f.firstChild);}else{while(c.firstChild)f.appendChild(c.firstChild);while(ff.firstChild)fc.appendChild(ff.firstChild);}}",
    ),
    # ─── String transfer slot (JS → Wasm for input/prop/shared updates) ───
    DOMImport("take_str", "", "return _st.s"),
]

# ─── Typed Julia Host-Import Stubs ("dom" and "for_fns") ───

@noinline _wasm_dom_set_text_i64(hk::Int32, v::Int64)::Nothing = ccall(
    (:set_text_i64, "dom"),
    Cvoid,
    (Int32, Int64),
    hk,
    v,
)
@noinline _wasm_dom_set_text_f64(hk::Int32, v::Float64)::Nothing = ccall(
    (:set_text_f64, "dom"),
    Cvoid,
    (Int32, Float64),
    hk,
    v,
)
@noinline _wasm_dom_set_text_bool(hk::Int32, v::Int32)::Nothing = ccall(
    (:set_text_bool, "dom"),
    Cvoid,
    (Int32, Int32),
    hk,
    v,
)
@noinline _wasm_dom_set_text_str(hk::Int32, s::_WT.WasmExternRef)::Nothing = ccall(
    (:set_text_str, "dom"),
    Cvoid,
    (Int32, _WT.WasmExternRef),
    hk,
    s,
)

@noinline _wasm_dom_set_value_i64(hk::Int32, v::Int64)::Nothing = ccall(
    (:set_value_i64, "dom"),
    Cvoid,
    (Int32, Int64),
    hk,
    v,
)
@noinline _wasm_dom_set_value_f64(hk::Int32, v::Float64)::Nothing = ccall(
    (:set_value_f64, "dom"),
    Cvoid,
    (Int32, Float64),
    hk,
    v,
)
@noinline _wasm_dom_set_value_bool(hk::Int32, v::Int32)::Nothing = ccall(
    (:set_value_bool, "dom"),
    Cvoid,
    (Int32, Int32),
    hk,
    v,
)
@noinline _wasm_dom_set_value_str(hk::Int32, s::_WT.WasmExternRef)::Nothing = ccall(
    (:set_value_str, "dom"),
    Cvoid,
    (Int32, _WT.WasmExternRef),
    hk,
    s,
)

@noinline _wasm_dom_set_class_i64(hk::Int32, v::Int64)::Nothing = ccall(
    (:set_class_i64, "dom"),
    Cvoid,
    (Int32, Int64),
    hk,
    v,
)
@noinline _wasm_dom_set_class_f64(hk::Int32, v::Float64)::Nothing = ccall(
    (:set_class_f64, "dom"),
    Cvoid,
    (Int32, Float64),
    hk,
    v,
)
@noinline _wasm_dom_set_class_bool(hk::Int32, v::Int32)::Nothing = ccall(
    (:set_class_bool, "dom"),
    Cvoid,
    (Int32, Int32),
    hk,
    v,
)
@noinline _wasm_dom_set_class_str(hk::Int32, s::_WT.WasmExternRef)::Nothing = ccall(
    (:set_class_str, "dom"),
    Cvoid,
    (Int32, _WT.WasmExternRef),
    hk,
    s,
)

@noinline _wasm_dom_set_attr_str(
    hk::Int32,
    attr::_WT.WasmExternRef,
    val::_WT.WasmExternRef,
)::Nothing = ccall(
    (:set_attr_str, "dom"),
    Cvoid,
    (Int32, _WT.WasmExternRef, _WT.WasmExternRef),
    hk,
    attr,
    val,
)

@noinline _wasm_dom_set_dialog_open(hk::Int32, open_flag::Int32)::Nothing = ccall(
    (:set_dialog_open, "dom"),
    Cvoid,
    (Int32, Int32),
    hk,
    open_flag,
)

@noinline _wasm_dom_set_inner_html(hk::Int32, html::_WT.WasmExternRef)::Nothing = ccall(
    (:set_inner_html, "dom"),
    Cvoid,
    (Int32, _WT.WasmExternRef),
    hk,
    html,
)

@noinline _wasm_dom_show_swap(hk::Int32, visible::Int32)::Nothing = ccall(
    (:show_swap, "dom"),
    Cvoid,
    (Int32, Int32),
    hk,
    visible,
)

@noinline _wasm_dom_show_swap_fb(hk::Int32, fbhk::Int32, visible::Int32)::Nothing = ccall(
    (:show_swap_fb, "dom"),
    Cvoid,
    (Int32, Int32, Int32),
    hk,
    fbhk,
    visible,
)

@noinline _wasm_dom_take_str()::_WT.WasmExternRef = ccall(
    (:take_str, "dom"),
    _WT.WasmExternRef,
    (),
)

# ─── For() Host-Import Stubs ("for_fns") ───

@noinline _wasm_for_begin(fid::Int32)::Nothing = ccall(
    (:begin, "for_fns"),
    Cvoid,
    (Int32,),
    fid,
)
@noinline _wasm_for_item_str(
    fid::Int32,
    item::_WT.WasmExternRef,
    idx::Int32,
)::Nothing = ccall(
    (:item_str, "for_fns"),
    Cvoid,
    (Int32, _WT.WasmExternRef, Int32),
    fid,
    item,
    idx,
)
@noinline _wasm_for_item_i64(fid::Int32, item::Int64, idx::Int32)::Nothing = ccall(
    (:item_i64, "for_fns"),
    Cvoid,
    (Int32, Int64, Int32),
    fid,
    item,
    idx,
)
@noinline _wasm_for_item_f64(fid::Int32, item::Float64, idx::Int32)::Nothing = ccall(
    (:item_f64, "for_fns"),
    Cvoid,
    (Int32, Float64, Int32),
    fid,
    item,
    idx,
)
@noinline _wasm_for_commit(fid::Int32, hk::Int32)::Nothing = ccall(
    (:commit, "for_fns"),
    Cvoid,
    (Int32, Int32),
    fid,
    hk,
)

# ─── Keyed For() Host-Import Stubs ("kfor") ───
# Template-cloning + O(1) DOM mutation primitives driven by pure-Julia WasmGC keyed reconciler.

@noinline _wasm_kfor_clear(fid::Int32, hk::Int32)::Nothing = ccall(
    (:clear, "kfor"),
    Cvoid,
    (Int32, Int32),
    fid,
    hk,
)
@noinline _wasm_kfor_create_i64_str(
    fid::Int32,
    hk::Int32,
    dom_id::Int32,
    key::Int64,
    slot_str::_WT.WasmExternRef,
    before_dom_id::Int32,
)::Nothing = ccall(
    (:create_i64_str, "kfor"),
    Cvoid,
    (Int32, Int32, Int32, Int64, _WT.WasmExternRef, Int32),
    fid,
    hk,
    dom_id,
    key,
    slot_str,
    before_dom_id,
)
@noinline _wasm_kfor_create_batch(
    fid::Int32,
    hk::Int32,
    count::Int32,
    packed::_WT.WasmExternRef,
    before_dom_id::Int32,
)::Nothing = ccall(
    (:create_batch, "kfor"),
    Cvoid,
    (Int32, Int32, Int32, _WT.WasmExternRef, Int32),
    fid,
    hk,
    count,
    packed,
    before_dom_id,
)
@noinline _wasm_kfor_create_row(
    fid::Int32,
    hk::Int32,
    dom_id::Int32,
    key::Int64,
    before_dom_id::Int32,
)::Nothing = ccall(
    (:create_row, "kfor"),
    Cvoid,
    (Int32, Int32, Int32, Int64, Int32),
    fid,
    hk,
    dom_id,
    key,
    before_dom_id,
)
@noinline _wasm_kfor_move_before(
    fid::Int32,
    hk::Int32,
    dom_id::Int32,
    before_dom_id::Int32,
)::Nothing = ccall(
    (:move_before, "kfor"),
    Cvoid,
    (Int32, Int32, Int32, Int32),
    fid,
    hk,
    dom_id,
    before_dom_id,
)
@noinline _wasm_kfor_remove(fid::Int32, dom_id::Int32)::Nothing = ccall(
    (:remove, "kfor"),
    Cvoid,
    (Int32, Int32),
    fid,
    dom_id,
)
@noinline _wasm_kfor_set_slot_str(
    fid::Int32,
    dom_id::Int32,
    slot_idx::Int32,
    val::_WT.WasmExternRef,
)::Nothing = ccall(
    (:set_slot_str, "kfor"),
    Cvoid,
    (Int32, Int32, Int32, _WT.WasmExternRef),
    fid,
    dom_id,
    slot_idx,
    val,
)
@noinline _wasm_kfor_set_slot_i64(
    fid::Int32,
    dom_id::Int32,
    slot_idx::Int32,
    val::Int64,
)::Nothing = ccall(
    (:set_slot_i64, "kfor"),
    Cvoid,
    (Int32, Int32, Int32, Int64),
    fid,
    dom_id,
    slot_idx,
    val,
)
@noinline _wasm_kfor_set_slot_f64(
    fid::Int32,
    dom_id::Int32,
    slot_idx::Int32,
    val::Float64,
)::Nothing = ccall(
    (:set_slot_f64, "kfor"),
    Cvoid,
    (Int32, Int32, Int32, Float64),
    fid,
    dom_id,
    slot_idx,
    val,
)
@noinline _wasm_kfor_set_slot_bool(
    fid::Int32,
    dom_id::Int32,
    slot_idx::Int32,
    val::Int32,
)::Nothing = ccall(
    (:set_slot_bool, "kfor"),
    Cvoid,
    (Int32, Int32, Int32, Int32),
    fid,
    dom_id,
    slot_idx,
    val,
)
@noinline _wasm_kfor_set_class(fid::Int32, dom_id::Int32, on::Int32)::Nothing = ccall(
    (:set_class, "kfor"),
    Cvoid,
    (Int32, Int32, Int32),
    fid,
    dom_id,
    on,
)

# ─── JS Shim Generation ───

"""
    dom_shims_js() -> String

Generate the JS implementation of `"dom"` host imports from `DOM_IMPORTS`.
Expected to be embedded inside `window.__tw.io(el)` where `_n`, `_f`, `_fb`,
and `_st` are per-island local variables.
"""
function dom_shims_js()::String
    parts = String[]
    for di in DOM_IMPORTS
        push!(parts, "$(di.name):function($(di.js_params)){$(di.js_body);}")
    end
    return "{\n" * join(parts, ",\n") * "\n}"
end
