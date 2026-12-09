# Layout.jl - Shared page shell for Therapy.jl docs.
#
# Frosted sticky h-16 top bar (persisted across soft view-transition
# navigations because ClientRouter swaps #page-content), real therapy.svg brand
# mark, clean borderless pill-hover NavLinks, native <details data-mobile-nav>
# mobile menu, and a calm max-w-6xl canvas.

const _NAV_ITEMS = [
    ("getting-started", "Getting Started"),
    ("api", "API"),
    ("examples", "Examples"),
    ("notebooks", "Notebooks"),
    ("benchmarks", "Benchmarks"),
]

const _THERAPY_MARK = """<svg class="w-7 h-7 shrink-0" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" role="img" aria-hidden="true"><circle cx="71" cy="27" r="11.5" fill="#FBF8F1" stroke="#211C16" stroke-width="5"/><path d="M21 67 A26 26 0 0 1 73 67 Z" fill="#4aa34e" stroke="#211C16" stroke-width="5" stroke-linejoin="round"/><rect x="13" y="63" width="74" height="18" rx="9" fill="#FBF8F1" stroke="#211C16" stroke-width="5"/></svg>"""

const _GITHUB_ICON = """<svg class="w-[18px] h-[18px]" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M12 0c-6.626 0-12 5.373-12 12 0 5.302 3.438 9.8 8.207 11.387.599.111.793-.261.793-.577v-2.234c-3.338.726-4.033-1.416-4.033-1.416-.546-1.387-1.333-1.756-1.333-1.756-1.089-.745.083-.729.083-.729 1.205.084 1.839 1.237 1.839 1.237 1.07 1.834 2.807 1.304 3.492.997.107-.775.418-1.305.762-1.604-2.665-.305-5.467-1.334-5.467-5.931 0-1.311.469-2.381 1.236-3.221-.124-.303-.535-1.524.117-3.176 0 0 1.008-.322 3.301 1.23.957-.266 1.983-.399 3.003-.404 1.02.005 2.047.138 3.006.404 2.291-1.552 3.297-1.23 3.297-1.23.653 1.653.242 2.874.118 3.176.77.84 1.235 1.911 1.235 3.221 0 4.609-2.807 5.624-5.479 5.921.43.372.823 1.102.823 2.222v3.293c0 .319.192.694.801.576 4.765-1.589 8.199-6.086 8.199-11.386 0-6.627-5.373-12-12-12z"/></svg>"""

"""Resolve a docs route path against the active `THERAPY_BASE` prefix."""
function docs_href(path::AbstractString = "/")
    base = rstrip(get(ENV, "THERAPY_BASE", "/Therapy.jl"), '/')
    clean = startswith(path, "/") ? path : "/$(path)"
    return isempty(base) ? clean : "$(base)$(clean)"
end

"""Therapy.jl wordmark paired with the real therapy.svg brand icon."""
function TherapyWordmark()
    return NavLink(
        docs_href("/"),
        RawHtml(
            """$(_THERAPY_MARK)<span class="text-[1.0625rem] font-semibold tracking-[-0.025em] text-[var(--text)]">Therapy<span style="color:var(--jl-dot)">.</span><span style="color:var(--jl-j)">j</span><span style="color:var(--jl-l)">l</span></span>""",
        );
        class = "inline-flex items-center gap-2.5 no-underline hover:opacity-80 transition-opacity",
        active_class = "",
    )
end

function Layout(content)
    return Div(
        :class => "min-h-screen flex flex-col overflow-x-clip transition-colors",
        RawHtml("""<style>html,body{overflow-x:clip}</style>"""),
        # Sticky frosted top bar (persisted across ClientRouter #page-content swaps)
        Header(
            Symbol("data-transition-persist") => "docs-header",
            :class =>
                "sticky top-0 z-40 h-16 px-4 sm:px-8 backdrop-blur-md backdrop-saturate-150 border-b border-[var(--hairline)]",
            :style => "background:var(--header-bg)",
            Div(
                :class =>
                    "max-w-6xl mx-auto h-full flex items-center justify-between gap-4",
                TherapyWordmark(),
                Nav(
                    Symbol("aria-label") => "Primary navigation",
                    :class => "flex items-center gap-1",
                    Div(
                        :class => "hidden sm:flex items-center gap-1",
                        [
                            NavLink(
                                docs_href("/$(slug)/"),
                                label;
                                class = "tv-nav-link",
                                active_class = "tv-nav-link-on",
                                inactive_class = "",
                            )
                            for (slug, label) in _NAV_ITEMS
                        ]...,
                    ),
                    # Native <details> mobile navigation menu (keyboard-accessible, zero JS needed to open)
                    Details(
                        Symbol("data-mobile-nav") => "",
                        :class => "relative sm:hidden",
                        Summary(
                            Symbol("aria-label") => "Open navigation menu",
                            :class => "tv-icon-btn",
                            RawHtml(
                                """<svg class="w-[18px] h-[18px]" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M4 7h16M4 12h16M4 17h16"/></svg>""",
                            ),
                        ),
                        Div(
                            :class =>
                                "tv-glass absolute right-0 top-full mt-2.5 w-48 p-1.5 flex flex-col gap-0.5",
                            [
                                NavLink(
                                    docs_href("/$(slug)/"),
                                    label;
                                    class = "tv-nav-link justify-start w-full",
                                    active_class = "tv-nav-link-on",
                                    inactive_class = "",
                                )
                                for (slug, label) in _NAV_ITEMS
                            ]...,
                        ),
                    ),
                    A(
                        :href => "https://github.com/GroupTherapyOrg/Therapy.jl",
                        :target => "_blank",
                        Symbol("aria-label") => "Therapy.jl on GitHub",
                        :class => "tv-icon-btn ml-1",
                        RawHtml(_GITHUB_ICON),
                    ),
                    Div(
                        Symbol("data-transition-persist") => "dark-mode-toggle",
                        :class => "contents",
                        DarkModeToggle(),
                    ),
                ),
            ),
        ),
        # Main content: id="page-content" is swapped by ClientRouter on soft navigation
        MainEl(
            :id => "page-content",
            :class => "flex-1 w-full max-w-6xl mx-auto px-4 sm:px-8 pt-12 pb-24 sm:pt-16",
            content,
        ),
        Footer(
            :class => "border-t border-[var(--hairline)] px-4 sm:px-8 py-8",
            Div(
                :class =>
                    "max-w-6xl mx-auto flex flex-wrap gap-x-6 gap-y-2 items-center justify-center sm:justify-between text-sm tv-muted",
                A(
                    :href => "https://github.com/GroupTherapyOrg",
                    :target => "_blank",
                    :class => "no-underline hover:text-[var(--text)] transition-colors",
                    "GroupTherapyOrg",
                ),
                Div(
                    :class => "flex flex-wrap items-center gap-5",
                    A(
                        :href => "https://github.com/GroupTherapyOrg/Therapy.jl",
                        :target => "_blank",
                        :class => "no-underline hover:text-[var(--text)] transition-colors",
                        "Therapy.jl",
                    ),
                    A(
                        :href => "https://github.com/GroupTherapyOrg/WasmTarget.jl",
                        :target => "_blank",
                        :class => "no-underline hover:text-[var(--text)] transition-colors",
                        "WasmTarget.jl",
                    ),
                    A(
                        :href => "https://github.com/GroupTherapyOrg/WasmMakie.jl",
                        :target => "_blank",
                        :class => "no-underline hover:text-[var(--text)] transition-colors",
                        "WasmMakie.jl",
                    ),
                    A(
                        :href => "https://github.com/GroupTherapyOrg/Snapshot.jl",
                        :target => "_blank",
                        :class => "no-underline hover:text-[var(--text)] transition-colors",
                        "Snapshot.jl",
                    ),
                    A(
                        :href => "https://github.com/GroupTherapyOrg/Recollect.jl",
                        :target => "_blank",
                        :class => "no-underline hover:text-[var(--text)] transition-colors",
                        "Recollect.jl",
                    ),
                ),
                P(
                    :class => "m-0",
                    "Built with ",
                    RawHtml(
                        """<span class="font-medium text-[var(--text)]">Therapy<span style="color:var(--jl-dot)">.</span><span style="color:var(--jl-j)">j</span><span style="color:var(--jl-l)">l</span></span>""",
                    ),
                ),
            ),
        ),
        # Close the mobile dropdown after choosing a link, clicking outside, or pressing Escape
        RawHtml(
            """<script>(function(){document.addEventListener('click',function(e){var menu=document.querySelector('[data-mobile-nav]');if(menu&&menu.open&&(!menu.contains(e.target)||e.target.closest('[data-mobile-nav] a')))menu.removeAttribute('open');});document.addEventListener('keydown',function(e){var menu=document.querySelector('[data-mobile-nav]');if(e.key==='Escape'&&menu&&menu.open){menu.removeAttribute('open');var s=menu.querySelector('summary');if(s)s.focus();}});function bindOrbit3D(){document.querySelectorAll('[data-orbit3d]').forEach(function(root){if(root.dataset.orbitBound==='1')return;var canvas=root.querySelector('canvas');var azEl=root.querySelector('[data-orbit-az]');var elEl=root.querySelector('[data-orbit-el]');var zmEl=root.querySelector('[data-orbit-zoom]');if(!canvas||!azEl||!elEl)return;root.dataset.orbitBound='1';var drag=null;canvas.addEventListener('pointerdown',function(e){if(e.button!==0&&e.pointerType==='mouse')return;if(canvas.setPointerCapture)try{canvas.setPointerCapture(e.pointerId);}catch(_){}drag={id:e.pointerId,x:e.clientX,y:e.clientY,az:Number(azEl.value)||0,el:Number(elEl.value)||24};});canvas.addEventListener('pointermove',function(e){if(!drag||e.pointerId!==drag.id)return;var dx=e.clientX-drag.x,dy=e.clientY-drag.y;var naz=Math.round((drag.az-dx*0.65)%360);if(naz<0)naz+=360;var nel=Math.max(-80,Math.min(80,Math.round(drag.el+dy*0.55)));if(String(naz)!==azEl.value){azEl.value=String(naz);azEl.dispatchEvent(new Event('input',{bubbles:true}));}if(String(nel)!==elEl.value){elEl.value=String(nel);elEl.dispatchEvent(new Event('input',{bubbles:true}));}});function endDrag(e){if(drag&&e.pointerId===drag.id)drag=null;}canvas.addEventListener('pointerup',endDrag);canvas.addEventListener('pointercancel',endDrag);if(zmEl){canvas.addEventListener('wheel',function(e){e.preventDefault();var cur=Number(zmEl.value)||100;var next=Math.max(60,Math.min(160,Math.round(cur+(e.deltaY>0?-8:8))));if(String(next)!==zmEl.value){zmEl.value=String(next);zmEl.dispatchEvent(new Event('input',{bubbles:true}));}},{passive:false});}var resetBtn=root.querySelector('[data-orbit-reset]');if(resetBtn){resetBtn.addEventListener('click',function(){[azEl,elEl,zmEl].forEach(function(inp){if(!inp)return;var def=inp.getAttribute('data-default');if(def!==null){inp.value=def;inp.dispatchEvent(new Event('input',{bubbles:true}));}});});}});}if(document.readyState==='loading'){document.addEventListener('DOMContentLoaded',bindOrbit3D);}else{bindOrbit3D();}new MutationObserver(bindOrbit3D).observe(document.documentElement,{childList:true,subtree:true});})();</script>""",
        ),
    )
end
