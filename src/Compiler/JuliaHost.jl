# JuliaHost.jl — what a compiled module takes from JavaScript to run Julia's own runtime: standard output and error, clocks,
# random bits, weak references, and tasks. The functions are those of WasmTarget's `src/js/julia_host.mjs`, which has the
# reasons for each. A module imports only those its program reaches.
#
# An event handler of an island returns before the browser goes on, so no task of an island can wait. A module may still
# import the functions that make a task wait, because code it reaches could (a lock, for one). They raise an error here.

# JavaScript cannot read a WasmGC array; this small module of dart's turns one into a string
const JULIA_ARRAY_HELPER = "AGFzbQEAAAABOQledwFeeAFebwFgA2MAf38BZG9gA29jAH8Bf2ADZAF/fwFkb2ADZAB/fwFkb2ADb2QAfwBgAAFkAgJHAg53YXNtOmpzLXN0cmluZxFmcm9tQ2hhckNvZGVBcnJheQADDndhc206anMtc3RyaW5nEWludG9DaGFyQ29kZUFycmF5AAQDBQQFBgcIB2AEFHN0cmluZ0Zyb21Bc2NpaUJ5dGVzAAIXc3RyaW5nRnJvbUNoYXJDb2RlQXJyYXkAAxVzdHJpbmdUb0NoYXJDb2RlQXJyYXkABBNlbXB0eUV4dGVyblJlZkFycmF5AAUKagRGAgF/AWQAIAIhA0EAIAL7BgAhBAJAA0AgA0F/aiEDIANBAEgNASAEIAMgACADIAFq+w0B+w4ADAALAAsgBEEAIAT7DxAACw0AIAAgASABIAJqEAALCwAgACABIAIQARoLBwBBAPsHAgs="

"""
    julia_host_js() -> String

JavaScript that declares `_dart`, `_julia`, `_julia_task` and `_julia_event`, the import objects of the same names.
"""
julia_host_js()::String = """
var _jh=null;
function _ascii(a,s,n){if(!_jh){_jh=new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(atob('$(JULIA_ARRAY_HELPER)'),function(c){return c.charCodeAt(0);}),{builtins:['js-string']}),{}).exports;}return _jh.stringFromAsciiBytes(a,s,n);}
var _dart={stackTraceGetCurrent:function(){return new Error().stack||'';},stackTraceToString:function(t){return String(t);},print:function(s){console.error(String(s));},stringFromAsciiBytes:_ascii,stringFromCharCodeArray:function(){return '';},
timeZoneOffsetInSecondsForClampedSeconds:function(s){var at=new Date(Number(s)*1000),u=new Date(0);u.setUTCFullYear(at.getFullYear(),at.getMonth(),at.getDate());u.setUTCHours(at.getHours(),at.getMinutes(),at.getSeconds());return (u-at)/1000;},
weakRefCreate:function(o){return new WeakRef(o);},weakRefGet:function(r){return r.deref()||null;},expandoCreate:function(){return new WeakMap();},expandoGet:function(t,o){var v=t.get(o);return v===undefined?null:v;},expandoSet:function(t,o,_h,v){t.set(o,v);}};
var _lines={1:[],2:[]},_flush=0;
function _emit(fd){var l=_lines[fd];if(!l.length)return;_lines[fd]=[];(fd===2?console.error:console.log)(new TextDecoder().decode(new Uint8Array(l)));}
var _julia={write_byte:function(fd,b){if(b===10){if(_lines[fd].length)_emit(fd);else (fd===2?console.error:console.log)('');return;}_lines[fd].push(b);if(!_flush)_flush=setTimeout(function(){_flush=0;_emit(1);_emit(2);},0);},
hrtime:function(){return BigInt(Math.round(performance.now()*1e6));},clock_now:function(){return Math.round((performance.timeOrigin+performance.now())*1e3)*1e-6;},random_word:function(){return crypto.getRandomValues(new BigUint64Array(1))[0];}};
function _wait(){throw new Error('A task of this island has to wait, and an island cannot: its handlers return before the page goes on. Do the work without sleep, a Channel or a lock that is held.');}
var _julia_task={switch:_wait,exit:_wait},_julia_event={wait:_wait};
"""
