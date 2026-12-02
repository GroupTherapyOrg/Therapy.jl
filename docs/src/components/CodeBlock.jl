# CodeBlock.jl - Dark code block with top-right one-click Copy button.
# Clicking Copy copies the block's code and toggles `data-copied` for 1.4s so
# CSS (`.tv-copy`) swaps "Copy" to "Copied" without extra dependencies.

const _CODEBLOCK_COPY_BTN = """<button type="button" aria-label="Copy code to clipboard" onclick="(function(b){var c=b.closest('[data-codeblock]').querySelector('code');if(!c)return;navigator.clipboard.writeText(c.innerText).then(function(){b.setAttribute('data-copied','');setTimeout(function(){b.removeAttribute('data-copied')},1400)})})(this)" class="tv-pill tv-pill-sm tv-copy"><span class="tv-copy-idle">Copy</span><span class="tv-copy-done">Copied</span></button>"""

"""
    CodeBlock(code; lang = "julia", language = nothing, id = nothing, scroll = false)

Render a dark, Prism-highlighted code block with a top-right Copy pill button.
Set `scroll = true` to cap long listings at `30rem` with vertical scrolling.
"""
function CodeBlock(
    code::AbstractString;
    lang::AbstractString = "julia",
    language::Union{Nothing, AbstractString} = nothing,
    id = nothing,
    scroll::Bool = false,
)
    effective_lang = language === nothing ? lang : language
    pre_class = scroll ? "tv-pre tv-pre-scroll" : "tv-pre"
    code_el = Code(:class => "language-$(effective_lang)", code)
    pre_el = id === nothing ?
        Pre(:class => pre_class, code_el) :
        Pre(:class => pre_class, :id => id, code_el)

    return Div(
        Symbol("data-codeblock") => "",
        :class => "relative",
        RawHtml(_CODEBLOCK_COPY_BTN),
        pre_el,
    )
end
