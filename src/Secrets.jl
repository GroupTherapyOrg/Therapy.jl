# Secrets.jl - Fail-closed ENV and server-only secret guardrails for Therapy.jl
#
# Uses Julia's built-in `Base.SecretBuffer` so secrets stay redacted in REPL
# output, logs, and stacktraces, and enforces a hard boundary preventing secrets
# from ever being rendered into SSR HTML or serialized into `@island` props.

"""
    SecretError(msg)

Exception thrown when a required secret environment variable is missing, already
shredded, or when `public_env` is called without a `PUBLIC_` prefix.
"""
struct SecretError <: Exception
    msg::String
end
Base.showerror(io::IO, e::SecretError) = print(io, "SecretError: ", e.msg)

"""
    SecretLeakError(msg)

Exception thrown when a `SecretValue` or `Base.SecretBuffer` is passed into SSR
HTML text, HTML attributes, or `@island` hydration props.
"""
struct SecretLeakError <: Exception
    msg::String
end
Base.showerror(io::IO, e::SecretLeakError) = print(io, "SecretLeakError: ", e.msg)

"""
    SecretValue(name, buf)

Redacted wrapper around Julia's `Base.SecretBuffer`. Always prints as
`SecretValue("<name>: ***")` in logs, stacktraces, and string interpolation, and
throws `SecretLeakError` if rendered into HTML or passed into an `@island` prop.
Use `reveal(s)` or `with_secret(f, s)` explicitly on the server when passing a
secret into an outbound header or database connection, and `shred!(s)` to wipe
its bytes from memory.
"""
struct SecretValue
    name::String
    buf::Base.SecretBuffer
end

function SecretValue(name::AbstractString, value::AbstractString)
    return SecretValue(String(name), Base.SecretBuffer(String(value)))
end

Base.show(io::IO, s::SecretValue) = print(io, "SecretValue(\"", s.name, ": ***\")")
Base.print(io::IO, s::SecretValue) = print(io, "SecretValue(\"", s.name, ": ***\")")
Base.string(s::SecretValue) = "SecretValue(\"$(s.name): ***\")"

"""
    is_shredded(s::SecretValue) -> Bool

Return `true` if `s` has been wiped with `shred!(s)`.
"""
is_shredded(s::SecretValue)::Bool = Base.isshredded(s.buf)

"""
    shred!(s::SecretValue) -> SecretValue

Zero out the underlying `Base.SecretBuffer` bytes in memory.
"""
function shred!(s::SecretValue)::SecretValue
    Base.shred!(s.buf)
    return s
end

"""
    reveal(s::SecretValue) -> String

Explicitly read the plaintext string from a server-side `SecretValue`. Throws
`SecretError` if the secret has already been shredded.
"""
function reveal(s::SecretValue)::String
    Base.isshredded(s.buf) && throw(SecretError("Secret `$(s.name)` has already been shredded"))
    seekstart(s.buf)
    return read(s.buf, String)
end

"""
    with_secret(f::Function, s::SecretValue)

Invoke `f(plaintext::String)` with the revealed value of `s`.
"""
with_secret(f::Function, s::SecretValue) = f(reveal(s))

"""
    secret(name::AbstractString; default=nothing) -> SecretValue

Read a server-only secret from `ENV[name]` into a redacted `SecretValue`.
Throws `SecretError` if `ENV[name]` is missing or empty and no `default` is
provided. Never store secrets in `Preferences.jl` or pass them to `@island`.
"""
function secret(
    name::AbstractString;
    default::Union{Nothing, AbstractString} = nothing,
)::SecretValue
    key = String(name)
    raw = get(ENV, key, nothing)
    if raw === nothing || isempty(raw)
        if default !== nothing
            return SecretValue(key, String(default))
        end
        throw(SecretError(
            "Required secret environment variable `$(key)` is not set. " *
            "Provide it via your hosting platform secret store or a gitignored `.env` file in local development."
        ))
    end
    return SecretValue(key, raw)
end

"""
    public_env(name::AbstractString; default="") -> String

Read a browser-safe public configuration value from `ENV[name]`. Enforces an
explicit `PUBLIC_` prefix so server-only credentials (such as `STRIPE_SECRET_KEY`
or `DATABASE_URL`) cannot be exposed accidentally to client code.
"""
function public_env(name::AbstractString; default::AbstractString = "")::String
    key = String(name)
    if !startswith(key, "PUBLIC_")
        throw(SecretError(
            "public_env requires a `PUBLIC_` prefix (got `$(key)`). " *
            "Use `secret(\"$(key)\")` for server-only credentials, or rename the public setting to `PUBLIC_$(key)`."
        ))
    end
    val = get(ENV, key, nothing)
    return (val === nothing || isempty(val)) ? String(default) : String(val)
end

function _parse_dotenv_value(raw::AbstractString)::String
    s = strip(String(raw))
    isempty(s) && return ""
    if length(s) >= 2 && first(s) == '"' && last(s) == '"'
        inner = s[2:prevind(s, lastindex(s))]
        out = IOBuffer()
        i = firstindex(inner)
        while i <= lastindex(inner)
            c = inner[i]
            if c == '\\' && i < lastindex(inner)
                ni = nextind(inner, i)
                nc = inner[ni]
                if nc == 'n'
                    write(out, '\n')
                elseif nc == 'r'
                    write(out, '\r')
                elseif nc == 't'
                    write(out, '\t')
                elseif nc == '"'
                    write(out, '"')
                elseif nc == '\\'
                    write(out, '\\')
                else
                    write(out, '\\', nc)
                end
                i = nextind(inner, ni)
            else
                write(out, c)
                i = nextind(inner, i)
            end
        end
        return String(take!(out))
    elseif length(s) >= 2 && first(s) == '\'' && last(s) == '\''
        return s[2:prevind(s, lastindex(s))]
    end
    # Unquoted value: strip inline `# comment` preceded by whitespace
    m = match(r"\s+#.*$", s)
    return m === nothing ? s : strip(s[1:prevind(s, m.offset)])
end

"""
    load_dotenv!(path=".env"; override=false) -> Dict{String, Bool}

Load local development environment variables from a `.env` file into `ENV`.
Existing `ENV` keys are preserved unless `override = true`. Returns a map of
`key => loaded` (never returns or logs secret values). Called automatically by
`Therapy.dev()` and never during `Therapy.build()`.
"""
function load_dotenv!(
    path::AbstractString = ".env";
    override::Bool = false,
)::Dict{String, Bool}
    loaded = Dict{String, Bool}()
    isfile(path) || return loaded
    for raw_line in eachline(path)
        line = strip(raw_line)
        (isempty(line) || startswith(line, '#')) && continue
        if startswith(line, "export ") || startswith(line, "export\t")
            line = strip(line[7:end])
        end
        eq = findfirst('=', line)
        eq === nothing && continue
        key = strip(line[1:prevind(line, eq)])
        occursin(r"^[A-Za-z_][A-Za-z0-9_]*$", key) || continue
        val = _parse_dotenv_value(line[nextind(line, eq):end])
        if override || !haskey(ENV, key)
            ENV[key] = val
            loaded[key] = true
        else
            loaded[key] = false
        end
    end
    return loaded
end

const _SECRET_SCAN_PATTERNS = Pair{String, Regex}[
    "Stripe live secret key" => r"\b[sr]k_live_[A-Za-z0-9]{16,}\b",
    "GitHub personal access token" => r"\b(?:ghp|gho|ghu|ghs)_[A-Za-z0-9]{20,}\b",
    "GitHub fine-grained token" => r"\bgithub_pat_[A-Za-z0-9_]{20,}\b",
    "AWS access key ID" => r"\bAKIA[0-9A-Z]{16}\b",
    "Private key PEM block" => r"-----BEGIN (?:RSA |EC |DSA |OPENSSH )?PRIVATE KEY-----",
    "Supabase personal access token" => r"\bsbp_[a-f0-9]{20,}\b",
]

const _SECRET_SCAN_EXTS = Set([".html", ".htm", ".js", ".mjs", ".json", ".txt", ".css"])

"""
    scan_build_for_secrets(output_dir::AbstractString) -> Vector{NamedTuple{(:file, :pattern), Tuple{String, String}}}

Scan built static text assets under `output_dir` for high-confidence live secret
tokens (Stripe live secret keys, GitHub tokens, AWS access keys, PEM private
keys, and Supabase personal access tokens). Never prints the matched secret value.
"""
function scan_build_for_secrets(output_dir::AbstractString)
    findings = NamedTuple{(:file, :pattern), Tuple{String, String}}[]
    isdir(output_dir) || return findings
    for (root, _dirs, files) in walkdir(output_dir)
        for fname in files
            ext = lowercase(splitext(fname)[2])
            ext in _SECRET_SCAN_EXTS || continue
            fp = joinpath(root, fname)
            content = try
                read(fp, String)
            catch
                continue
            end
            rel = relpath(fp, output_dir)
            for (label, rx) in _SECRET_SCAN_PATTERNS
                if occursin(rx, content)
                    push!(findings, (file = rel, pattern = label))
                end
            end
        end
    end
    return findings
end
