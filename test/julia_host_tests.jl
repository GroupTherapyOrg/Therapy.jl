# What a compiled module takes from Julia's runtime (src/Compiler/JuliaHost.jl), given to real modules in Node.
using Test, Therapy, WasmTarget

module JuliaHostPrograms
const LOCK = ReentrantLock()
locked(n::Int64)::Int64 = lock(() -> n + 1, LOCK)    # code that could wait, and here does not
printed(n::Int64)::Int64 = (println("n is ", n); n)
random(n::Int64)::Int64 = Int64(rand(UInt32)) + n
end

@testset "islands get what Julia's runtime needs" begin
    js = Therapy.julia_host_js()
    # every function WasmTarget's own host has is here too
    host = joinpath(pkgdir(WasmTarget), "src", "js", "julia_host.mjs")
    if isfile(host)
        named = Set(m[1] for m in eachmatch(r"^ {2,6}([A-Za-z_]+): \("m, read(host, String)))
        missing_here = filter(n -> !occursin(n * ":", js), setdiff(named, ("bind", "call", "flush", "shutdown")))
        @test isempty(missing_here)
    end
    # (WasmTarget 0.8 has no such file, and refuses these programs)
    if isfile(host) && Sys.which("node") !== nothing
        mktempdir() do dir
            write(joinpath(dir, "run.cjs"), js * """
            const [file, name] = process.argv.slice(2);
            const imports = { dart: _dart, julia: _julia, julia_task: _julia_task, julia_event: _julia_event };
            WebAssembly.instantiate(require("fs").readFileSync(file), imports, { builtins: ["js-string"], importedStringConstants: "_" })
              .then(({ instance }) => console.log("answer", String(instance.exports[name](41n))));
            """)
            function answer(f)
                file = joinpath(dir, "$f.wasm")
                write(file, WasmTarget.compile(f, (Int64,)))
                return readlines(`node $(joinpath(dir, "run.cjs")) $file $f`)
            end
            @test "answer 42" in answer(JuliaHostPrograms.locked)
            lines = answer(JuliaHostPrograms.printed)
            @test "n is 41" in lines && "answer 41" in lines
            @test answer(JuliaHostPrograms.random) != answer(JuliaHostPrograms.random)
        end
    end
end
