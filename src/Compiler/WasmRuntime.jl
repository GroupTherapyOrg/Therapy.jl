# WasmRuntime.jl — WASM island loader runtime (WasmTarget v2)
#
# Provides the JS import object for WebAssembly.instantiate(_wb, _io, {builtins:['js-string']}).
# DOM operations index per-island node/fragment maps by integer hydration key (hk).
# Strings cross natively via WasmTarget's `wasm:js-string` builtins.
#
# API:
#   window.__tw.io(island) → import object for WebAssembly.instantiate

"""
    therapy_wasm_runtime_js() -> String

Return the WASM island runtime JavaScript.

Provides `window.__tw` with:
- `__tw.io(el)` — creates the import object for `WebAssembly.instantiate()`,
  including WasmTarget's `"dart"` standalone embedder shims, `"dom"` host shims
  closed over per-island node/fragment maps (`_n`, `_f`, `_fb`, `_st`), and
  optional `"canvas2d"` provider glue.
"""
function therapy_wasm_runtime_js()::String
    shims = dom_shims_js()
    # Active canvas provider glue (generic protocol, E-002): defines
    # canvas2d_imports(target) and optional canvas2d_frame_presenter(canvas).
    glue = canvas_glue_js()
    glue_script = glue === nothing ?
        "" :
        "(function(){" *
            glue *
            "\nwindow.__tw_canvas_glue=canvas2d_imports;" *
            "window.__tw_canvas_presenter=typeof canvas2d_frame_presenter==='function'?canvas2d_frame_presenter:null;})();\n"
    exts = active_host_extensions()
    ext_scripts = IOBuffer()
    for ext in exts
        js_chunk = ext.runtime_js()
        if !isempty(js_chunk)
            write(ext_scripts, js_chunk, "\n")
        end
    end
    ext_script_str = String(take!(ext_scripts))
    return glue_script *
        ext_script_str *
        """
(function(){
var _dart={stackTraceGetCurrent:function(){return new Error().stack||'';},stackTraceToString:function(t){return String(t);},print:function(s){console.log(s);},stringFromAsciiBytes:function(){return '';},stringFromCharCodeArray:function(){return '';}};
window.__tw_ext=window.__tw_ext||{};
window.__tw={
io:function(el){var _n={},_f={},_fb={},_st={s:''};var _cv=el.querySelector('canvas');var _fp=(_cv&&window.__tw_canvas_presenter)?window.__tw_canvas_presenter(_cv):null;var _target=_fp?_fp.target:_cv;var c2d=_target?(window.__tw_canvas_glue?window.__tw_canvas_glue(_target):{}):{};var io={_n:_n,_f:_f,_fb:_fb,_st:_st,setStr:function(v){_st.s=(v===null||v===undefined)?'':String(v);},dart:_dart,Math:{pow:Math.pow},dom:$(shims),canvas2d:c2d,present:_fp?function(){_fp.present();}:function(){}};var _bxs=[];for(var k in window.__tw_ext){if(typeof window.__tw_ext[k]==='function'){var mod=window.__tw_ext[k](el,io);if(typeof io.bindExports==='function'){_bxs.push(io.bindExports);delete io.bindExports;}if(mod&&typeof mod==='object'){for(var mk in mod){if(mk==='bindExports'&&typeof mod[mk]==='function'){_bxs.push(mod[mk]);}else{io[mk]=mod[mk];}}}}}if(_bxs.length){io.bindExports=function(ex){for(var i=0;i<_bxs.length;i++)_bxs[i](ex);};}return io;}
};
})();"""
end
