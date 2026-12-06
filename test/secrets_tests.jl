@testset "Secrets & ENV Guardrails" begin
    @testset "SecretValue redaction, reveal, with_secret, and shred!" begin
        s = SecretValue("API_KEY", "super-secret-token-123")
        @test !occursin("super-secret-token-123", repr(s))
        @test !occursin("super-secret-token-123", string(s))
        @test !occursin("super-secret-token-123", sprint(print, s))
        @test occursin("API_KEY", string(s))
        @test occursin("***", string(s))

        @test reveal(s) == "super-secret-token-123"
        @test with_secret(v -> "Bearer " * v, s) == "Bearer super-secret-token-123"
        @test !is_shredded(s)
        shred!(s)
        @test is_shredded(s)
        @test_throws SecretError reveal(s)
    end

    @testset "secret() and public_env() enforce server vs browser boundary" begin
        withenv("THERAPY_TEST_SECRET" => "tok_abc_999", "PUBLIC_APP_NAME" => "TherapyDemo", "STRIPE_SECRET_KEY" => "hidden") do
            s = secret("THERAPY_TEST_SECRET")
            @test s isa SecretValue
            @test reveal(s) == "tok_abc_999"
            shred!(s)

            @test_throws SecretError secret("THERAPY_DEFINITELY_MISSING_SECRET")
            d = secret("THERAPY_DEFINITELY_MISSING_SECRET"; default = "fallback-val")
            @test reveal(d) == "fallback-val"
            shred!(d)

            @test public_env("PUBLIC_APP_NAME") == "TherapyDemo"
            @test public_env("PUBLIC_MISSING_KEY"; default = "default-pub") == "default-pub"
            @test_throws SecretError public_env("STRIPE_SECRET_KEY")
            @test_throws SecretError public_env("DATABASE_URL")
        end
    end

    @testset "SSR and @island refuse to render or serialize SecretValue / SecretBuffer" begin
        s = SecretValue("DB_PASS", "hunter2")
        buf = Base.SecretBuffer("raw-secret-bytes")

        # Direct HTML text interpolation refused
        @test_throws SecretLeakError render_to_string(Div(s))
        @test_throws SecretLeakError render_to_string(Div(buf))

        # HTML attribute interpolation refused
        @test_throws SecretLeakError render_to_string(Div(:data_token => s, "ok"))
        @test_throws SecretLeakError render_to_string(Div(:title => buf, "ok"))

        # @island hydration data-props refused (direct and nested!)
        island_node = IslandVNode(:SecretTestIsland, Div("hi"), Dict{Symbol, Any}(:token => s), :idle)
        @test_throws SecretLeakError render_to_string(island_node)

        nested_island = IslandVNode(:SecretTestIsland, Div("hi"), Dict{Symbol, Any}(:cfg => (nested = [s],)), :idle)
        @test_throws SecretLeakError render_to_string(nested_island)

        shred!(s)
        Base.shred!(buf)
    end

    @testset "load_dotenv! parses local .env without overwriting existing ENV" begin
        mktempdir() do dir
            env_file = joinpath(dir, ".env")
            write(env_file, """
# Comment line
export DOTENV_KEY_A=alpha
DOTENV_KEY_B="line1\\nline2"
DOTENV_KEY_C='single quoted # not a comment'
DOTENV_KEY_D=plain_val # trailing comment
DOTENV_PRESET=from_file
""")
            withenv(
                "DOTENV_KEY_A" => nothing,
                "DOTENV_KEY_B" => nothing,
                "DOTENV_KEY_C" => nothing,
                "DOTENV_KEY_D" => nothing,
                "DOTENV_PRESET" => "already_set",
            ) do
                res = load_dotenv!(env_file; override = false)
                @test res["DOTENV_KEY_A"] == true
                @test res["DOTENV_PRESET"] == false
                @test ENV["DOTENV_KEY_A"] == "alpha"
                @test ENV["DOTENV_KEY_B"] == "line1\nline2"
                @test ENV["DOTENV_KEY_C"] == "single quoted # not a comment"
                @test ENV["DOTENV_KEY_D"] == "plain_val"
                @test ENV["DOTENV_PRESET"] == "already_set"

                res2 = load_dotenv!(env_file; override = true)
                @test res2["DOTENV_PRESET"] == true
                @test ENV["DOTENV_PRESET"] == "from_file"
            end
        end
    end

    @testset "scan_build_for_secrets catches live tokens and ignores publishable keys" begin
        mktempdir() do dir
            # Publishable key and ordinary HTML pass cleanly
            write(joinpath(dir, "index.html"), "<script>const pk = 'pk_live_1234567890abcdefghij';</script>")
            @test isempty(scan_build_for_secrets(dir))

            # Construct synthetic live token fragments at runtime so test source itself never trips secret scanners
            stripe_tok = "sk_" * "live_" * "abcdefghijklmnop1234"
            gh_tok = "ghp_" * "AbCdEfGhIjKlMnOpQrStUvWxYz123456"
            pem_hdr = "-----BEGIN RSA " * "PRIVATE KEY-----"

            write(joinpath(dir, "leak.js"), "const key = '$(stripe_tok)';")
            write(joinpath(dir, "meta.json"), "{\"gh\": \"$(gh_tok)\", \"pem\": \"$(pem_hdr)\"}")

            hits = scan_build_for_secrets(dir)
            @test length(hits) == 3
            @test any(h -> h.file == "leak.js" && occursin("Stripe", h.pattern), hits)
            @test any(h -> h.file == "meta.json" && occursin("GitHub", h.pattern), hits)
            @test any(h -> h.file == "meta.json" && occursin("Private key", h.pattern), hits)
        end
    end
end
