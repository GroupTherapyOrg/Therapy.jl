# Tailwind.jl - Tailwind CSS integration for Therapy.jl
#
# Two modes:
# 1. CDN (development) - Quick setup, no build step
# 2. CLI (production) - Optimized, only includes used classes
#
# The CLI binary is auto-downloaded on first use (zero config).

import Downloads
import SHA

# ─── Tailwind CLI Auto-Provisioning ────────────────────────────────────────

const TAILWIND_VERSION = "v4.1.18"

# Platform → binary name mapping
const TAILWIND_BINARIES = Dict{Tuple{Symbol, Symbol}, String}(
    (:Darwin, :aarch64) => "tailwindcss-macos-arm64",
    (:Darwin, :x86_64) => "tailwindcss-macos-x64",
    (:Linux, :x86_64) => "tailwindcss-linux-x64",
    (:Linux, :aarch64) => "tailwindcss-linux-arm64",
    (:NT, :x86_64) => "tailwindcss-windows-x64.exe",
    (:NT, :aarch64) => "tailwindcss-windows-x64.exe",
)

# SHA256 checksums for v4.1.18 binaries
const TAILWIND_CHECKSUMS = Dict{String, String}(
    "tailwindcss-macos-arm64" =>
        "7f27711dceac1a580b6ad58ddac46e59202c85a6c16f2f08f6fdcdee261008e1",
    "tailwindcss-macos-x64" =>
        "1e8a77fd796a3a4aa3d8727887de926ef9d38477aba113fd7c32c0d31a32a3ab",
    "tailwindcss-linux-x64" =>
        "737becf8d4ad1115ea98df69fa94026d402ca8feb91306a035b5b004167da8dd",
    "tailwindcss-linux-arm64" =>
        "7a7702db6c93718a9b6655d455304edda18600f5a4f195242342ed3b5b70ebe8",
    "tailwindcss-windows-x64.exe" =>
        "55bc5a2e294520a74fe3523eaa11915ef50047e7228a545aa181ec413cf52612",
)

"""
    _tailwind_binary_name() -> String

Return the Tailwind CLI binary name for the current platform.
"""
function _tailwind_binary_name(kernel::Symbol = Sys.KERNEL, arch::Symbol = Sys.ARCH)
    norm_kernel = kernel === :Windows ? :NT : kernel
    key = (norm_kernel, arch)
    if haskey(TAILWIND_BINARIES, key)
        return TAILWIND_BINARIES[key]
    end
    error(
        """
        Unsupported platform: $(kernel)-$(arch)
        Supported platforms: $(join(["$(k[1])-$(k[2])" for k in keys(TAILWIND_BINARIES)], ", "))
        You can manually download the Tailwind CLI from:
        https://github.com/tailwindlabs/tailwindcss/releases/tag/$(TAILWIND_VERSION)
        """,
    )
end

"""
    _tailwind_cache_dir() -> String

Return the cache directory for Tailwind CLI binaries.
Uses the first Julia depot path (typically ~/.julia/).
"""
function _tailwind_cache_dir()
    return joinpath(first(Base.DEPOT_PATH), "tailwind", TAILWIND_VERSION)
end

"""
    _verify_tailwind_checksum(path::String, binary_name::String)

Verify the SHA256 checksum of a downloaded Tailwind binary.
Deletes the file and throws an error if verification fails.
"""
function _verify_tailwind_checksum(path::String, binary_name::String)
    expected = get(TAILWIND_CHECKSUMS, binary_name, nothing)
    expected === nothing && return # No checksum available, skip verification

    actual = bytes2hex(open(SHA.sha256, path))
    if actual != expected
        rm(path, force = true)
        error(
            """
            SHA256 checksum mismatch for $(binary_name)!
            Expected: $(expected)
            Got:      $(actual)
            The downloaded binary has been deleted. Please try again.
            """,
        )
    end
end

"""
    _ensure_macos_codesign(path::String)

On macOS Apple Silicon, standalone Tailwind v4 Bun binaries can ship with an
invalid linker signature (`codesign --verify` fails and the kernel kills the
process with SIGKILL / exit 137). Re-sign ad-hoc when verification fails.
"""
function _ensure_macos_codesign(path::String)
    Sys.isapple() || return nothing
    try
        if !success(pipeline(`codesign --verify $path`; stdout = devnull, stderr = devnull))
            Base.run(pipeline(
                `codesign -s - --force $path`;
                stdout = devnull,
                stderr = devnull,
            ))
        end
    catch e
        @debug "macOS ad-hoc codesign skipped: $e"
    end
    return nothing
end

"""
    ensure_tailwind_cli() -> String

Ensure a working Tailwind CSS CLI binary is available and return its path.

On first call, downloads the correct platform-specific binary from GitHub Releases
and caches it in `~/.julia/tailwind/vX.Y.Z/`. Subsequent calls return the cached path.
The download is verified with SHA256 checksums.
"""
function ensure_tailwind_cli()::String
    binary_name = _tailwind_binary_name()

    # 1. Check Julia-managed cache first (most common path after first run)
    cache_dir = _tailwind_cache_dir()
    cached_path = joinpath(cache_dir, binary_name)
    if isfile(cached_path)
        _ensure_macos_codesign(cached_path)
        return cached_path
    end

    # 2. Download from GitHub Releases
    mkpath(cache_dir)
    url = "https://github.com/tailwindlabs/tailwindcss/releases/download/$(TAILWIND_VERSION)/$(binary_name)"

    println(
        "  Downloading Tailwind CSS $(TAILWIND_VERSION) for $(Sys.KERNEL)-$(Sys.ARCH)...",
    )
    println("  URL: $(url)")

    tmp_path = joinpath(cache_dir, ".$(binary_name).$(getpid()).tmp")
    try
        Downloads.download(url, tmp_path)
    catch e
        rm(tmp_path, force = true)
        error(
            """
            Failed to download Tailwind CSS CLI: $(e)

            You can manually download it from:
            $(url)

            Then place it at: $(cached_path)
            Or anywhere in your project directory as 'tailwindcss'
            """,
        )
    end

    # 3. Verify checksum before installing into cache path
    _verify_tailwind_checksum(tmp_path, binary_name)

    # 4. Make executable (Unix only) and atomically move into place
    if !Sys.iswindows()
        chmod(tmp_path, 0o755)
    end
    mv(tmp_path, cached_path; force = true)
    _ensure_macos_codesign(cached_path)

    println("  Cached at: $(cached_path)")
    return cached_path
end

"""
    tailwind_cdn(; plugins=[], config=nothing)

Generate Tailwind CSS CDN script tag for development.
Uses the Play CDN which works great for development.

# Example
```julia
render_page(MyApp();
    head_extra = tailwind_cdn()
)
```
"""
function tailwind_cdn(; plugins::Vector{String} = String[], dark_mode::String = "class")
    plugin_urls = join(
        ["<script src=\"https://cdn.tailwindcss.com/\$(p)\"></script>" for p in plugins],
        "\n    ",
    )

    config_script = """
    <script>
        tailwind.config = {
            darkMode: '$(dark_mode)',
            theme: {
                extend: {}
            }
        }
    </script>
    """

    return """
    <script src="https://cdn.tailwindcss.com"></script>
    $(plugin_urls)
    $(config_script)
    """
end

"""
    tailwind_config(; content=["**/*.jl"], theme=Dict(), plugins=[])

Generate a tailwind.config.js content for production builds.
Write this to tailwind.config.js and run the Tailwind CLI.

# Example
```julia
config = tailwind_config(
    content = ["src/**/*.jl", "routes/**/*.jl"],
    theme = Dict("extend" => Dict("colors" => Dict("brand" => "#ff6b6b")))
)
write("tailwind.config.js", config)
# Then run: npx tailwindcss -i input.css -o output.css
```
"""
function tailwind_config(;
    content::Vector{String} = ["**/*.jl"],
    theme::Dict = Dict(),
    plugins::Vector{String} = String[],
    dark_mode::String = "class",
)
    content_json = "[" * join(["\"$c\"" for c in content], ", ") * "]"
    theme_json = dict_to_js(theme)
    plugins_json = "[" * join(plugins, ", ") * "]"

    return """
/** @type {import('tailwindcss').Config} */
module.exports = {
    content: $(content_json),
    darkMode: '$(dark_mode)',
    theme: $(theme_json),
    plugins: $(plugins_json),
}
"""
end

"""
Convert a Julia Dict to JavaScript object literal string.
"""
function dict_to_js(d::Dict)
    if isempty(d)
        return "{}"
    end

    parts = String[]
    for (k, v) in d
        key = string(k)
        if v isa Dict
            value = dict_to_js(v)
        elseif v isa String
            value = "\"$v\""
        elseif v isa Vector
            value = "[" * join(["\"$x\"" for x in v], ", ") * "]"
        else
            value = string(v)
        end
        push!(parts, "\"$key\": $value")
    end

    return "{\n        " * join(parts, ",\n        ") * "\n    }"
end

"""
    tw(classes...)

Helper to join Tailwind classes. Filters out empty strings and nothing.

# Example
```julia
Div(:class => tw("flex", "items-center", is_active && "bg-blue-500"),
    "Content"
)
```
"""
function tw(classes...)
    valid = filter(c -> c !== nothing && c !== "" && c !== false, classes)
    return join(string.(valid), " ")
end

# Export tw helper
export tw

"""
Base CSS for Tailwind (minimal reset).
Include this if not using the CDN.
"""
const TAILWIND_BASE_CSS = """
@tailwind base;
@tailwind components;
@tailwind utilities;
"""

"""
    tailwind_input_css()

Returns the input CSS content for Tailwind CLI.
Write this to input.css before running the Tailwind CLI.
"""
function tailwind_input_css()
    return TAILWIND_BASE_CSS
end

"""
Common Tailwind class combinations as Julia constants for convenience.
"""
module TW
# Layout
const FLEX_CENTER = "flex items-center justify-center"
const FLEX_BETWEEN = "flex items-center justify-between"
const FLEX_COL = "flex flex-col"
const GRID_CENTER = "grid place-items-center"

# Sizing
const FULL = "w-full h-full"
const SCREEN = "w-screen h-screen"

# Spacing
const CONTAINER = "container mx-auto px-4"

# Buttons
const BTN = "px-4 py-2 rounded font-medium transition-colors"
const BTN_PRIMARY = "px-4 py-2 rounded font-medium bg-blue-500 text-white hover:bg-blue-600"
const BTN_SECONDARY = "px-4 py-2 rounded font-medium bg-gray-200 text-gray-800 hover:bg-gray-300"
const BTN_DANGER = "px-4 py-2 rounded font-medium bg-red-500 text-white hover:bg-red-600"

# Inputs
const INPUT = "px-3 py-2 border rounded focus:outline-none focus:ring-2 focus:ring-blue-500"

# Cards
const CARD = "bg-warm-50 rounded-lg shadow p-6"
const CARD_DARK = "bg-warm-800 rounded-lg shadow p-6"

# Text
const HEADING = "text-2xl font-bold"
const SUBHEADING = "text-lg font-semibold text-gray-600"
const MUTED = "text-gray-500 text-sm"
end

export TW

const _TAILWIND_CLI_LOCK = ReentrantLock()
const _TAILWIND_CLI_CACHE = Ref{Union{Nothing, Cmd}}(nothing)

function _resolve_tailwind_cli_cmd()::Union{Nothing, Cmd}
    lock(_TAILWIND_CLI_LOCK) do
        if _TAILWIND_CLI_CACHE[] !== nothing
            return _TAILWIND_CLI_CACHE[]
        end

        # 1. Auto-provisioned binary (downloads on first use, cached thereafter)
        try
            cli_path = ensure_tailwind_cli()
            cmd = `$cli_path`
            _TAILWIND_CLI_CACHE[] = cmd
            return cmd
        catch e
            @debug "Auto-provisioned Tailwind CLI unavailable: $e"
        end

        # 2. Standalone CLI in PATH
        tw_path = Sys.which("tailwindcss")
        if tw_path !== nothing
            cmd = `$tw_path`
            _TAILWIND_CLI_CACHE[] = cmd
            return cmd
        end

        # 3. npx tailwindcss (on Windows, npx is npx.cmd and needs cmd /c)
        npx_path = Sys.iswindows() ? (Sys.which("npx.cmd") !== nothing ? Sys.which("npx.cmd") : Sys.which("npx")) : Sys.which("npx")
        if npx_path !== nothing
            cmd = Sys.iswindows() ? `cmd /c $npx_path tailwindcss` : `$npx_path tailwindcss`
            _TAILWIND_CLI_CACHE[] = cmd
            return cmd
        end

        return nothing
    end
end

"""
    build_tailwind_css_detailed(;
        input_css::String,
        output_file::String,
        minify::Bool = true,
        cwd::String = ".",
    ) -> NamedTuple{(:ok, :error, :duration_ms), Tuple{Bool, String, Float64}}

Run the Tailwind CLI and return structured status, captured stderr on error, and
wall-clock build duration in milliseconds.
"""
function build_tailwind_css_detailed(;
    input_css::String,
    output_file::String,
    minify::Bool = true,
    cwd::String = ".",
)::NamedTuple{(:ok, :error, :duration_ms), Tuple{Bool, String, Float64}}
    t0 = time()
    mkpath(dirname(abspath(output_file)))

    cli_base = _resolve_tailwind_cli_cmd()
    if cli_base === nothing
        return (
            ok = false,
            error = "Tailwind CLI not available (auto-download failed and no tailwindcss/npx found in PATH)",
            duration_ms = (time() - t0) * 1000.0,
        )
    end

    abs_input = abspath(input_css)
    abs_output = abspath(output_file)
    abs_cwd = abspath(cwd)

    minify_flag = minify ? `--minify` : ``
    cmd = `$cli_base -i $abs_input -o $abs_output $minify_flag --cwd $abs_cwd`

    err_buf = IOBuffer()
    out_buf = IOBuffer()
    try
        proc = Base.run(
            pipeline(ignorestatus(cmd); stdout = out_buf, stderr = err_buf);
            wait = true,
        )
        dur = (time() - t0) * 1000.0
        if proc.exitcode == 0 && isfile(abs_output)
            return (ok = true, error = "", duration_ms = dur)
        end
        err_text = strip(String(take!(err_buf)))
        if isempty(err_text)
            err_text = strip(String(take!(out_buf)))
        end
        if isempty(err_text)
            err_text = "Tailwind CLI exited with code $(proc.exitcode)"
        end
        return (ok = false, error = err_text, duration_ms = dur)
    catch e
        dur = (time() - t0) * 1000.0
        return (ok = false, error = sprint(showerror, e), duration_ms = dur)
    end
end

"""
    build_tailwind_css(;
        input_css::String,
        output_file::String,
        minify::Bool=true,
        cwd::String="."
    )

Build Tailwind CSS using the CLI.

Search order for the CLI binary:
1. Auto-provisioned binary via `ensure_tailwind_cli()` (auto-downloads on first use)
2. `tailwindcss` in system PATH
3. `npx tailwindcss` (requires Node.js)

Tailwind v4 auto-detects config from:
- `@config` directive in input CSS
- `tailwind.config.js` in the same directory as input CSS

Returns `true` if build succeeded, `false` if no CLI available or build failed.
"""
function build_tailwind_css(;
    input_css::String,
    output_file::String,
    minify::Bool = true,
    cwd::String = ".",
)
    res = build_tailwind_css_detailed(;
        input_css = input_css,
        output_file = output_file,
        minify = minify,
        cwd = cwd,
    )
    if !res.ok
        @warn "Tailwind CSS build failed: $(res.error)"
    end
    return res.ok
end

"""
    ensure_tailwind_input(dir::String; source_paths::Vector{String}=["./src/**/*.jl"])

Create input.css in the given directory if it doesn't exist.
Uses Tailwind v4 CSS-first configuration format with @source directives.
Returns the path to the input file.
"""
function ensure_tailwind_input(
    dir::String;
    source_paths::Vector{String} = ["./src/**/*.jl"],
)
    input_path = joinpath(dir, "input.css")

    if !isfile(input_path)
        # Generate @source directives for each content path (always POSIX '/' for CSS strings)
        source_directives = join(
            ["@source \"$(replace(path, "\\" => "/"))\";" for path in source_paths],
            "\n",
        )

        input_content = """
@import "tailwindcss";

/* Configure content sources for Tailwind v4 */
$source_directives

/* Theme customizations */
@theme {
  --font-sans: 'Optima', 'Palatino Linotype', 'Book Antiqua', 'EB Garamond', serif;
  --font-serif: 'EB Garamond', 'Palatino Linotype', 'Book Antiqua', Georgia, serif;
}

/* Custom base styles */
@layer base {
  html {
    scroll-behavior: smooth;
  }
  pre code {
    font-family: 'JuliaMono', 'Fira Code', 'JetBrains Mono', monospace;
  }
}
"""
        write(input_path, input_content)
        println("  Created: input.css")
    end

    return input_path
end
