# ClientRouter.jl - Astro-style View Transitions for islands architecture
#
# Intercepts internal link clicks, fetches the next page, swaps the body
# using the View Transitions API, and re-hydrates islands. Same pattern
# as Astro's `<ViewTransitions />` component (~3-4KB).
#
# This is NOT an SPA router — there's no client-side route table, no JS
# bundle containing all pages. Each page is independently server-rendered.
# The router just makes navigation smooth.

"""
Generate the client-side navigation script (Astro View Transitions pattern).

- Intercepts internal `<a>` clicks
- Fetches next page via `fetch()`
- Swaps `<body>` content using `document.startViewTransition()`
- Diffs `<head>` (updates title, meta, styles)
- Re-hydrates `<therapy-island>` components on the new page
- Handles browser back/forward via `popstate`
- Updates active link styling

# Arguments
- `content_selector`: CSS selector for the content container (default: "#therapy-content")
- `base_path`: Base path for the app (e.g., "/Therapy.jl" for GitHub Pages)
"""
function client_router_script(;
    content_selector::String = "#therapy-content",
    base_path::String = "",
)
    RawHtml(
        """
<script>
// Therapy.jl Navigation — Astro View Transitions pattern
(function() {
    'use strict';

    // Prevent re-execution during SPA navigation
    if (window.TherapyRouter) return;

    const CONFIG = {
        contentSelector: '$(content_selector)',
        basePath: '$(base_path)',
        debug: false
    };

    let currentNavigation = null;
    let commitQueue = Promise.resolve();
    let hardNavigationPending = false;
    let currentLocationKey = normalizePath(window.location.pathname) + window.location.search;

    function log(...args) {
        if (CONFIG.debug) console.log('%c[Router]', 'color: #748ffc', ...args);
    }

    function normalizePath(path) {
        if (CONFIG.basePath && path.startsWith(CONFIG.basePath)) {
            path = path.slice(CONFIG.basePath.length) || '/';
        }
        return path.replace(/\\/+\$/, '') || '/';
    }

    function isInternalLink(href, link) {
        if (!href || href.startsWith('#') || href.startsWith('javascript:')) return false;
        if (link.hasAttribute('target') || link.hasAttribute('download')) return false;
        if (link.hasAttribute('data-therapy-reload') || link.dataset.therapyReload === 'true') return false;
        if (link.dataset.external === 'true') return false;
        try {
            const url = new URL(href, window.location.origin);
            return url.origin === window.location.origin;
        } catch { return false; }
    }

    function resolveUrl(href) {
        try {
            const url = new URL(href, window.location.href);
            let path = url.pathname;
            if (!path.endsWith('/') && !path.includes('.')) path += '/';
            return path;
        } catch { return href; }
    }

    function parseTarget(href) {
        try {
            const url = new URL(href, window.location.href);
            let pathname = url.pathname;
            if (!pathname.endsWith('/') && !pathname.includes('.')) pathname += '/';
            const search = url.search || '';
            const hash = url.hash || '';
            return {
                pathname,
                search,
                hash,
                fetchPath: pathname + search,
                fullUrl: pathname + search + hash,
                locationKey: normalizePath(pathname) + search
            };
        } catch {
            return {
                pathname: href,
                search: '',
                hash: '',
                fetchPath: href,
                fullUrl: href,
                locationKey: normalizePath(href)
            };
        }
    }

    function scrollToHash(hash) {
        if (!hash || hash.length < 2) return false;
        try {
            const id = decodeURIComponent(hash.slice(1));
            const target = document.getElementById(id);
            if (target) {
                target.scrollIntoView({ behavior: 'instant', block: 'start' });
                return true;
            }
        } catch {}
        return false;
    }

    // ─── Head Diffing (Astro pattern) ─────────────────────────────────────
    // Update <title>, <meta>, and page-specific <link>/<style> tags
    function diffHead(newDoc) {
        // Update title
        const newTitle = newDoc.querySelector('title');
        if (newTitle) document.title = newTitle.textContent;

        // Update meta tags (description, og:*, etc.) and remove stale per-page meta tags
        const oldMetas = document.querySelectorAll('head meta[name], head meta[property]');
        const newMetas = newDoc.querySelectorAll('head meta[name], head meta[property]');
        const newMetaMap = new Map();
        newMetas.forEach(m => {
            const rawKey = m.getAttribute('name') || m.getAttribute('property');
            const key = rawKey ? rawKey.toLowerCase() : '';
            if (key) newMetaMap.set(key, m);
        });
        oldMetas.forEach(m => {
            const rawKey = m.getAttribute('name') || m.getAttribute('property');
            const key = rawKey ? rawKey.toLowerCase() : '';
            if (!key) return;
            if (newMetaMap.has(key)) {
                const newMeta = newMetaMap.get(key);
                if (m.getAttribute('content') !== newMeta.getAttribute('content')) {
                    m.setAttribute('content', newMeta.getAttribute('content') || '');
                }
                newMetaMap.delete(key);
            } else if (key !== 'viewport') {
                m.remove();
            }
        });
        // Add any new meta tags
        newMetaMap.forEach(m => document.head.appendChild(m.cloneNode(true)));
    }

    function applyScroll(scrollTarget) {
        if (!scrollTarget) return;
        if (scrollTarget.hash && scrollToHash(scrollTarget.hash)) {
            return;
        }
        if (typeof scrollTarget.top === 'number') {
            window.scrollTo({ top: scrollTarget.top, behavior: 'instant' });
        }
    }

    // ─── Navigation ───────────────────────────────────────────────────────
    async function navigate(href, options = {}) {
        const { replace = false, scroll = true } = options;
        const target = parseTarget(href);
        log('Navigating to:', target.fullUrl);

        const scrollTarget = { hash: target.hash, top: scroll ? 0 : null };
        const committed = await loadPage(target.fetchPath, scrollTarget, {
            commitHistory: () => {
                // Save outgoing scroll position only right before swapping to the committed page
                if (!replace) {
                    try {
                        history.replaceState(
                            Object.assign({}, history.state || {}, { scrollY: window.scrollY }),
                            ''
                        );
                    } catch {}
                    history.pushState({ path: target.fullUrl, scrollY: 0 }, '', target.fullUrl);
                } else {
                    history.replaceState({ path: target.fullUrl, scrollY: 0 }, '', target.fullUrl);
                }
                currentLocationKey = target.locationKey;
            },
        });

        if (committed) {
            updateActiveLinks();
        }
    }

    // ─── Page Load + Swap ─────────────────────────────────────────────────
    async function loadPage(path, scrollTarget = null, navOptions = null) {
        const primaryContainer = document.querySelector(CONFIG.contentSelector);
        const fallbackContainer = primaryContainer ? null : document.querySelector('#therapy-content');
        let container = primaryContainer || fallbackContainer;
        if (!container) {
            window.location.href = path;
            return false;
        }

        // Fetches are cancellable. Once a DOM commit begins it is deliberately
        // non-interruptible: removing a script element cannot reliably cancel
        // module evaluation already started by the browser.
        if (currentNavigation && currentNavigation.phase === 'fetch') {
            currentNavigation.controller.abort();
            log('Cancelled previous navigation');
        }
        const abortController = new AbortController();
        const navigation = { controller: abortController, phase: 'fetch' };
        currentNavigation = navigation;

        try {
            const response = await fetch(path, {
                headers: { 'Accept': 'text/html' },
                credentials: 'same-origin',
                signal: abortController.signal
            });
            if (!response.ok) throw new Error('HTTP ' + response.status);

            const html = await response.text();
            if (abortController.signal.aborted) return false;

            // Parse the full document
            const parser = new DOMParser();
            const newDoc = parser.parseFromString(html, 'text/html');

            // Keep primary container (#page-content) when present in both docs;
            // fall back to #therapy-content only when #page-content is absent.
            let newContent = newDoc.querySelector(CONFIG.contentSelector);
            if (primaryContainer && !newContent) {
                const tcOld = document.querySelector('#therapy-content');
                const tcNew = newDoc.querySelector('#therapy-content');
                if (tcOld && tcNew) {
                    container = tcOld;
                    newContent = tcNew;
                }
            } else if (!primaryContainer) {
                newContent = newContent || newDoc.querySelector('#therapy-content');
            }
            const newHTML = newContent ? newContent.innerHTML
                : (newDoc.body ? newDoc.body.innerHTML : html);

            // Extract hydration scripts (island IIFEs), skipping signal_runtime_script when already loaded
            const scriptsToExecute = [];
            const headBlockingScripts = Array.from(newDoc.head ? newDoc.head.querySelectorAll('script[data-therapy-rerun]') : []);
            newDoc.querySelectorAll('body script:not([src]):not([data-therapy-rerun])').forEach(script => {
                const content = script.textContent;
                if (!content) return;
                const isSignalRuntime = content.includes('window.__tw={') || content.includes('window.__therapy=window.__therapy||');
                if (isSignalRuntime && window.__tw && window.__therapy) return;
                if (content.includes('therapy-island') ||
                    content.includes('TherapyHydrate') ||
                    content.includes('__therapy') ||
                    content.includes('__tw') ||
                    content.includes('wasmmakie')) {
                    // 'wasmmakie': embedded plot snippets (html_snippet /
                    // wasm_html_snippet) — innerHTML-inserted scripts are
                    // inert, so without re-execution their canvases stayed
                    // BLANK after SPA navigation (fine on hard reload)
                    scriptsToExecute.push(content);
                }
            });

            navigation.phase = 'ready';

            // Serialize the non-cancellable commit phase. A newer navigation
            // may supersede this one before it commits, but never midway
            // through script activation/hydration.
            const commit = commitQueue.catch(() => {}).then(async () => {
            if (hardNavigationPending) return false;
            if (currentNavigation !== navigation) return false;
            navigation.phase = 'commit';

            // Commit history only once fetch+parse succeeded and this commit owns the transition.
            if (navOptions && typeof navOptions.commitHistory === 'function') {
                navOptions.commitHistory();
            }

            // Swap content — with View Transitions API if available
            const doSwap = async () => {
                // Head changes belong to the guarded commit too. A fetched page
                // that was superseded before commit must not leak stale title,
                // metadata, or styles into the current document.
                diffHead(newDoc);
                const swapDetail = { path, container };
                window.dispatchEvent(new CustomEvent('therapy:router:before-swap', { detail: swapDetail }));
                window.dispatchEvent(new CustomEvent('therapy:before-swap', { detail: swapDetail }));
                // Disconnect active IntersectionObservers & abort in-flight island hydrations before replacing DOM
                if (Array.isArray(window._therapyObservers)) {
                    window._therapyObservers.forEach(function(obs) {
                        try { obs.disconnect(); } catch (e) {}
                    });
                    window._therapyObservers = [];
                }
                container.querySelectorAll('therapy-island[data-hydrated], therapy-island[data-hydrating], therapy-island[data-observing]').forEach(function(isl) {
                    if (isl._therapyObserver) {
                        try { isl._therapyObserver.unobserve(isl); } catch (e) {}
                        isl._therapyObserver = null;
                    }
                    if (isl._therapyAbort) {
                        try { isl._therapyAbort.abort(); } catch (e) {}
                        isl._therapyAbort = null;
                    }
                    if (Array.isArray(isl._therapyUnsubs)) {
                        isl._therapyUnsubs.forEach(function(unsub) {
                            if (typeof unsub === 'function') {
                                try { unsub(); } catch (e) {}
                            }
                        });
                        isl._therapyUnsubs = [];
                    }
                    delete isl.dataset.hydrating;
                    delete isl.dataset.observing;
                });
                container.innerHTML = newHTML;

                if (headBlockingScripts.length > 0) {
                    await executeScriptNodes(headBlockingScripts, true);
                }

                // Navigation-safe prerequisites run in their emitted document
                // order. Await external/module scripts so later initializers do
                // not observe a stale runtime from the previous page.
                await runNavigationScripts(container);

                // Re-run syntax highlighting
                if (typeof Prism !== 'undefined' && Prism.highlightAll) Prism.highlightAll();

                // Update NavLink active classes on the FRESHLY-SWAPPED DOM.
                updateActiveLinks();

                // Apply target scroll position inside doSwap BEFORE the View
                // Transition captures the incoming frame and BEFORE loaded hooks
                // (like TOC scroll-spy) measure element positions.
                applyScroll(scrollTarget);

                // Public post-swap lifecycle hooks (canonical + concise alias).
                window.dispatchEvent(new CustomEvent('therapy:after-swap', { detail: swapDetail }));
                window.dispatchEvent(new CustomEvent('therapy:router:loaded', { detail: swapDetail }));
            };

            let transition = null;
            if (document.startViewTransition) {
                transition = document.startViewTransition(doSwap);
                // Do not let navigate() scroll or a later navigation race the
                // DOM replacement before the transition callback has run.
                await transition.updateCallbackDone;
            } else {
                await doSwap();  // Fallback: instant swap, no animation
            }

            // Hydrate islands after the browser has shown the new page. An island
            // may compute for a while when it starts, and until then the visitor
            // would still be looking at the previous page.
            const swapId = window._therapySwapId = (window._therapySwapId || 0) + 1;
            const runIslandHydration = () => {
                if (window._therapySwapId !== swapId) return; // another page replaced this one
                window._therapyRouterHydrating = true;
                try {
                    for (const scriptContent of scriptsToExecute) {
                        try {
                            const script = document.createElement('script');
                            script.textContent = scriptContent;
                            document.head.appendChild(script);
                            document.head.removeChild(script);
                        } catch (e) {
                            console.error('[Router] Hydration script error:', e);
                        }
                    }
                    hydrateIslands();
                } finally {
                    window._therapyRouterHydrating = false;
                }
            };
            if (scriptsToExecute.length > 0 || document.querySelector('therapy-island:not([data-hydrated])')) {
                afterPaint(transition).then(runIslandHydration);
            }

            if (currentNavigation === navigation) currentNavigation = null;
            log('Page loaded');
            return true;
            });
            // Keep the queue usable after a commit failure while returning the
            // real result/error to this navigation's caller.
            commitQueue = commit.catch(() => {});
            return await commit;

        } catch (error) {
            if (error.name === 'AbortError') return false;
            console.error('[Router] Failed to load page:', error);
            // If a newer request superseded the failing commit, honor the URL
            // the user most recently chose. Stop queued commits while the
            // browser performs this full-navigation fallback.
            hardNavigationPending = true;
            const fallback = currentNavigation !== navigation ? window.location.href : path;
            if (currentNavigation === navigation) currentNavigation = null;
            window.location.href = fallback;
            return false;
        }
    }

    // Resolves once the current DOM has been painted. Hidden tabs do not paint, so
    // a timer stands in there.
    async function afterPaint(transition) {
        if (transition) await transition.ready.catch(() => {});
        await new Promise(resolve => {
            const timer = setTimeout(resolve, 200);
            requestAnimationFrame(() => requestAnimationFrame(() => {
                clearTimeout(timer);
                setTimeout(resolve, 0);
            }));
        });
    }

    // ─── Island Hydration ─────────────────────────────────────────────────
    function hydrateIslands() {
        const islands = document.querySelectorAll('therapy-island:not([data-hydrated]):not([data-hydrating])');
        log('Hydrating', islands.length, 'new islands');

        islands.forEach(island => {
            const name = island.dataset.component;
            if (!name) return;

            const key = name.toLowerCase();
            const strat = island.dataset.hydrate;

            const invokeHydrate = () => {
                if (island.isConnected === false || island.dataset.hydrated || island.dataset.hydrating) return;
                if (window.TherapyHydrate && typeof window.TherapyHydrate[key] === 'function') {
                    try {
                        window.TherapyHydrate[key](island);
                        log('Hydrated:', name);
                    } catch (e) {
                        console.error('[Router] Hydration failed:', name, e);
                    }
                } else if (window.__hydrateTherapyIsland) {
                    try {
                        window.__hydrateTherapyIsland(island);
                        log('Hydrated (v2):', name);
                    } catch (e) {
                        console.error('[Router] V2 hydration failed:', name, e);
                    }
                }
            };

            if (strat === 'visible') {
                if (window.TherapyObserve && typeof window.TherapyObserve[key] === 'function') {
                    try {
                        window.TherapyObserve[key](island);
                        log('Observing (visible):', name);
                    } catch (e) {
                        console.error('[Router] Observe failed:', name, e);
                    }
                } else if (typeof IntersectionObserver !== 'undefined') {
                    island.dataset.observing = 'true';
                    window._therapyObservers = window._therapyObservers || [];
                    const io = new IntersectionObserver(entries => {
                        entries.forEach(entry => {
                            if (entry.isIntersecting) {
                                io.unobserve(entry.target);
                                delete entry.target.dataset.observing;
                                invokeHydrate();
                            }
                        });
                    }, { rootMargin: '100px' });
                    window._therapyObservers.push(io);
                    island._therapyObserver = io;
                    io.observe(island);
                } else {
                    invokeHydrate();
                }
            } else if (strat === 'idle') {
                (window.requestIdleCallback || setTimeout)(invokeHydrate);
            } else {
                invokeHydrate();
            }
        });
    }

    async function executeScriptNodes(scripts, appendToHead = false) {
        for (const inert of scripts) {
            const blocking = inert.dataset.therapyRerun === 'blocking';
            await new Promise((resolve, reject) => {
                const active = document.createElement('script');
                for (const attr of inert.attributes) {
                    active.setAttribute(attr.name, attr.value);
                }
                active.textContent = inert.textContent;
                if (inert.nonce) active.nonce = inert.nonce;
                const hasSrc = Boolean(inert.getAttribute('src'));
                const isModule = active.type === 'module';
                const asynchronous = hasSrc;
                let timeout = null;
                let settled = false;
                const finish = (error = null) => {
                    if (settled) return;
                    settled = true;
                    if (timeout !== null) clearTimeout(timeout);
                    active.removeEventListener('load', loaded);
                    active.removeEventListener('error', failed);
                    error ? reject(error) : resolve();
                };
                const loaded = () => finish();
                const failed = (event) => {
                    const error = new Error('Navigation script failed: ' + (active.src || 'inline module'));
                    if (blocking) {
                        active.remove();
                        finish(error);
                    } else {
                        console.error('[Router] Navigation script failed:', active.src || 'inline module', event);
                        finish();
                    }
                };
                if (asynchronous) {
                    active.addEventListener('load', loaded, { once: true });
                    active.addEventListener('error', failed, { once: true });
                }
                if (asynchronous && blocking) {
                    timeout = setTimeout(function() {
                        const error = new Error('Navigation script timed out: ' + (active.src || 'inline module'));
                        active.remove();
                        finish(error);
                    }, 15000);
                }
                if (appendToHead) {
                    document.head.appendChild(active);
                } else {
                    inert.replaceWith(active);
                }
                if (!asynchronous || !blocking) {
                    if (isModule && blocking && !hasSrc) {
                        queueMicrotask(() => finish());
                    } else {
                        finish();
                    }
                }
            });
        }
    }

    // Execute only scripts that explicitly opt into running after a content
    // swap. Scripts inserted through innerHTML are inert by browser design;
    // replacing an opted-in node with a fresh script preserves the browser's
    // normal classic/module semantics without executing arbitrary page code.
    async function runNavigationScripts(root) {
        const scripts = Array.from(root.querySelectorAll('script[data-therapy-rerun]'));
        await executeScriptNodes(scripts, false);
    }

    // ─── Active Link Styling ──────────────────────────────────────────────
    function updateActiveLinks() {
        const currentPath = normalizePath(window.location.pathname);
        const basePath = normalizePath(CONFIG.basePath || '/');

        document.querySelectorAll('[data-navlink]').forEach(link => {
            const href = link.getAttribute('href');
            if (!href) return;

            const linkPath = normalizePath(resolveUrl(href));
            const activeClasses = (link.dataset.activeClass || 'active').split(/\\s+/).filter(c => c);
            const inactiveClasses = (link.dataset.inactiveClass || '').split(/\\s+/).filter(c => c);
            const exact = link.hasAttribute('data-exact');

            const isActive = exact
                ? linkPath === currentPath
                : currentPath === linkPath ||
                  (linkPath !== '/' && linkPath !== basePath && currentPath.startsWith(linkPath + '/'));

            if (isActive) {
                link.classList.add(...activeClasses);
                if (inactiveClasses.length) link.classList.remove(...inactiveClasses);
            } else {
                link.classList.remove(...activeClasses);
                if (inactiveClasses.length) link.classList.add(...inactiveClasses);
            }
        });
    }

    // ─── Event Handlers ───────────────────────────────────────────────────
    // Astro pattern: intercept clicks, but let hash-only links scroll natively
    function handleLinkClick(event) {
        if (event.defaultPrevented || event.button !== 0) return;
        if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;

        const link = event.target.closest('a[href]');
        if (!link) return;

        const href = link.getAttribute('href');
        if (!isInternalLink(href, link)) return;

        // Astro samePage check: if navigating to #hash on the same page,
        // let the browser handle it natively (scroll to anchor). No fetch needed.
        try {
            // Resolve relative and hash-only hrefs against the current document.
            // Using `origin` here turns `#section` into `/#section`, which makes
            // base-path deployments look like cross-page navigation and causes
            // an unnecessary DOM swap (visible as a TOC scroll flicker).
            const target = new URL(href, window.location.href);
            const current = new URL(window.location.href);
            if (normalizePath(target.pathname) === normalizePath(current.pathname) &&
                target.search === current.search && target.hash) {
                // Same page, just a hash change — browser handles scroll
                return;
            }
        } catch {}

        event.preventDefault();
        navigate(href);
    }

    async function handlePopState(event) {
        const nextKey = normalizePath(window.location.pathname) + window.location.search;
        if (nextKey === currentLocationKey) {
            // Same-page hash back/forward — keep current DOM & island state intact.
            return;
        }
        currentLocationKey = nextKey;
        const savedY = event && event.state && typeof event.state.scrollY === 'number'
            ? event.state.scrollY
            : 0;
        const scrollTarget = { hash: window.location.hash || '', top: savedY };
        await loadPage(window.location.pathname + window.location.search, scrollTarget);
    }

    // ─── Init ─────────────────────────────────────────────────────────────
    function init() {
        document.addEventListener('click', handleLinkClick, true);
        window.addEventListener('popstate', handlePopState);
        updateActiveLinks();
        log('Router initialized');
    }

    window.TherapyRouter = {
        navigate,
        hydrateIslands,
        runNavigationScripts,
        updateActiveLinks,
        setDebug: (v) => { CONFIG.debug = v; }
    };

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', init);
    } else {
        init();
    }
})();
</script>
""",
    )
end
