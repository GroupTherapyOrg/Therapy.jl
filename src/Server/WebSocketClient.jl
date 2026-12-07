# WebSocketClient.jl - Client-side WebSocket JavaScript generation
#
# Generates JavaScript that connects to the Therapy.jl WebSocket server,
# handles reconnection, and provides a basic messaging API.
# Server signals, bidirectional signals, and channels are planned for future.

# Note: RawHtml is available from SSR/Render.jl which is included before this file

"""
    websocket_client_script(; signals, reconnect_delay, max_reconnect_delay, enable_hmr)

Generate client-side JavaScript for WebSocket connectivity.

# Arguments
- `reconnect_delay::Int`: Initial reconnect delay in ms (default: 1000)
- `max_reconnect_delay::Int`: Maximum reconnect delay in ms (default: 30000)
- `enable_hmr::Bool`: Include development HMR handlers, Shadow-DOM error overlay,
  and compiling status pill (default: `true`; explicitly `false` in production `serve`).
"""
function websocket_client_script(;
    signals::Vector{String} = String[],
    reconnect_delay::Int = 1000,
    max_reconnect_delay::Int = 30000,
    enable_hmr::Bool = true,
)
    hmr_dispatch = enable_hmr ? """
            case 'hmr':
                handleHMR(msg);
                break;""" : ""

    dev_flag_line = enable_hmr ? "    window.__therapyDev = true;\n" : ""

    hmr_block = enable_hmr ? _hmr_client_js() : ""

    report_runtime_err_prop = enable_hmr ?
        ",\n        reportRuntimeError: reportRuntimeError" :
        ""

    RawHtml(
        """
<script>
// Therapy.jl WebSocket Client
(function() {
    'use strict';

    // Prevent re-execution during SPA navigation
    if (window.TherapyWS) {
        return;
    }
$(dev_flag_line)
    const CONFIG = {
        reconnectDelay: $reconnect_delay,
        maxReconnectDelay: $max_reconnect_delay
    };

    let ws = null;
    let reconnectAttempts = 0;
    let connectionId = null;
    let isStaticMode = false;

    const isDevMode = (window.location.hostname === 'localhost' ||
                       window.location.hostname === '127.0.0.1');

    function getWsUrl() {
        const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
        return protocol + '//' + window.location.host + '/ws';
    }

    function connect() {
        if (isStaticMode) return;
        if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) {
            return;
        }

        try {
            ws = new WebSocket(getWsUrl());
            ws.binaryType = 'arraybuffer';

            ws.onopen = function() {
                console.log('[WS] Connected to server');
                reconnectAttempts = 0;
                window.dispatchEvent(new CustomEvent('therapy:ws:connected'));
            };

            ws.onmessage = function(e) {
                if (e.data instanceof ArrayBuffer) {
                    window.dispatchEvent(new CustomEvent('therapy:ws:binary', {
                        detail: new Uint8Array(e.data)
                    }));
                    return;
                }
                try {
                    const msg = JSON.parse(e.data);
                    handleMessage(msg);
                } catch (err) {
                    console.warn('[WS] Failed to parse message:', e.data);
                }
            };

            ws.onclose = function(e) {
                connectionId = null;
                window.dispatchEvent(new CustomEvent('therapy:ws:disconnected'));
                if (e.code !== 1000) {
                    if (isDevMode) {
                        scheduleReconnect();
                    } else if (reconnectAttempts >= 1) {
                        showStaticModeWarning();
                    } else {
                        reconnectAttempts++;
                        setTimeout(connect, 500);
                    }
                }
            };

            ws.onerror = function() {
                if (isDevMode) {
                    console.warn('[WS] Connection error - server may not be running');
                }
            };

        } catch (e) {
            showStaticModeWarning();
        }
    }

    function scheduleReconnect() {
        if (isStaticMode) return;
        const delay = Math.min(
            CONFIG.reconnectDelay * Math.pow(2, reconnectAttempts),
            CONFIG.maxReconnectDelay
        );
        reconnectAttempts++;
        console.log('[WS] Reconnecting in', delay, 'ms (attempt', reconnectAttempts + ')');
        setTimeout(connect, delay);
    }

    function handleMessage(msg) {
        switch (msg.type) {
            case 'connected':
                connectionId = msg.connection_id;
                console.log('[WS] Connection ID:', connectionId);
                break;
            case 'error':
                console.error('[WS] Server error:', msg.message);
                break;
            case 'pong':
                break;
$(hmr_dispatch)
            default:
                // Dispatch as custom event for application-level handling
                window.dispatchEvent(new CustomEvent('therapy:ws:message', {
                    detail: msg
                }));
        }
    }

$(hmr_block)
    function addWarningToElement(el) {
        if (el.querySelector('.ws-warning')) return;
        const warning = document.createElement('div');
        warning.className = 'ws-warning';
        warning.style.cssText = 'background: linear-gradient(135deg, #fef3c7, #fde68a); border: 1px solid #f59e0b; border-radius: 8px; padding: 16px; margin-bottom: 16px; color: #92400e;';
        warning.innerHTML = '<strong style="display: block; margin-bottom: 4px;">\\u26A0\\uFE0F Live Demo Unavailable</strong>' +
            '<span style="font-size: 14px;">This example requires a WebSocket server. Run locally with:</span>' +
            '<code style="display: block; margin-top: 8px; padding: 8px; background: rgba(0,0,0,0.1); border-radius: 4px; font-family: monospace;">julia docs/app.jl dev</code>';
        el.insertBefore(warning, el.firstChild);
    }

    function showStaticModeWarning() {
        if (isStaticMode) return;
        isStaticMode = true;
        console.log('[WS] Static mode detected - WebSocket features unavailable');
        document.querySelectorAll('[data-ws-example]').forEach(addWarningToElement);
        window.dispatchEvent(new CustomEvent('therapy:ws:static_mode'));
    }

    function showStaticModeWarningOnNewElements() {
        if (!isStaticMode) return;
        document.querySelectorAll('[data-ws-example]').forEach(addWarningToElement);
    }

    function send(msg) {
        if (ws && ws.readyState === WebSocket.OPEN) {
            ws.send(JSON.stringify(msg));
        }
    }

    function sendBinary(bytes) {
        if (ws && ws.readyState === WebSocket.OPEN) {
            ws.send(bytes);
            return true;
        }
        return false;
    }

    function sendAction(action, payload) {
        send({ type: 'action', action: action, payload: payload });
    }

    function isConnected() {
        return ws && ws.readyState === WebSocket.OPEN;
    }

    function getConnectionId() {
        return connectionId;
    }

    function disconnect() {
        if (ws) {
            ws.close(1000, 'Client disconnect');
            ws = null;
        }
    }

    // Expose API globally
    window.TherapyWS = {
        connect: connect,
        disconnect: disconnect,
        showStaticModeWarningOnNewElements: showStaticModeWarningOnNewElements,
        sendAction: sendAction,
        send: send,
        sendBinary: sendBinary,
        isConnected: isConnected,
        getConnectionId: getConnectionId,
        isStaticMode: function() { return isStaticMode; }$(report_runtime_err_prop)
    };

    // Handle data-action clicks
    function setupActionHandlers() {
        document.addEventListener('click', function(e) {
            const el = e.target.closest('[data-action]');
            if (!el) return;

            const action = el.getAttribute('data-action');
            if (!action) return;

            const payload = {};
            for (const attr of el.attributes) {
                if (attr.name.startsWith('data-') && attr.name !== 'data-action') {
                    const key = attr.name.substring(5).replace(/-/g, '_');
                    payload[key] = attr.value;
                }
            }

            if (el.hasAttribute('data-confirm')) {
                const msg = el.getAttribute('data-confirm');
                if (!confirm(msg)) return;
            }

            sendAction(action, payload);
            e.preventDefault();
        });
    }

    // Auto-connect when DOM is ready
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', function() {
            connect();
            setupActionHandlers();
        });
    } else {
        connect();
        setupActionHandlers();
    }
})();
</script>
""",
    )
end

function _hmr_client_js()::String
    return """
    // ── HMR (Hot Module Replacement) & Dev Overlay (GroupTherapyOrg Design System) ──
    var activeDevErrors = [];
    var overlayHost = null;
    var pillHost = null;
    var configBannerHost = null;

    function isDarkTheme() {
        return document.documentElement.classList.contains('dark');
    }

    function ensureOverlayHost() {
        if (overlayHost && document.body && document.body.contains(overlayHost)) {
            return overlayHost;
        }
        overlayHost = document.createElement('therapy-dev-overlay');
        overlayHost.style.cssText = 'position:fixed;inset:0;z-index:2147483647;display:none;';
        overlayHost.attachShadow({ mode: 'open' });
        if (document.body) {
            document.body.appendChild(overlayHost);
        }
        return overlayHost;
    }

    function renderOverlay() {
        if (!document.body) return;
        var host = ensureOverlayHost();
        var root = host.shadowRoot;
        while (root.firstChild) root.removeChild(root.firstChild);

        if (!activeDevErrors.length) {
            host.style.display = 'none';
            return;
        }

        var dark = isDarkTheme();
        var bgBackdrop = dark ? 'rgba(14,14,13,0.78)' : 'rgba(26,26,24,0.48)';
        var bgCard = dark ? '#161614' : '#ffffff';
        var bgSurface = dark ? '#0e0e0d' : '#f8f7f4';
        var ink = dark ? '#efece6' : '#1a1a18';
        var inkMuted = dark ? '#a8a49c' : '#63615b';
        var border = dark ? 'rgba(239,236,230,0.12)' : 'rgba(26,26,24,0.12)';
        var crimson = dark ? '#C45B5B' : '#A64B4B';
        var crimsonSoft = dark ? 'rgba(196,91,91,0.14)' : 'rgba(166,75,75,0.10)';

        var style = document.createElement('style');
        style.textContent =
            ':host{font-family:"EB Garamond",Georgia,serif;}' +
            '.backdrop{position:fixed;inset:0;background:' + bgBackdrop + ';backdrop-filter:blur(4px);display:flex;align-items:flex-start;justify-content:center;padding:48px 20px;overflow:auto;box-sizing:border-box;}' +
            '.card{width:100%;max-width:780px;background:' + bgCard + ';color:' + ink + ';border:1px solid ' + border + ';border-top:3px solid ' + crimson + ';border-radius:10px;box-shadow:0 20px 50px rgba(0,0,0,0.35);overflow:hidden;}' +
            '.hdr{display:flex;align-items:center;justify-content:space-between;padding:14px 20px;border-bottom:1px solid ' + border + ';background:' + bgSurface + ';}' +
            '.title{display:flex;align-items:center;gap:10px;font-size:18px;font-weight:600;margin:0;}' +
            '.badge{font-family:ui-monospace,"JuliaMono","SFMono-Regular",Menlo,monospace;font-size:11px;letter-spacing:0.04em;text-transform:uppercase;padding:3px 8px;border-radius:999px;background:' + crimsonSoft + ';color:' + crimson + ';border:1px solid ' + crimson + ';}' +
            '.close{background:transparent;border:1px solid ' + border + ';color:' + inkMuted + ';border-radius:6px;padding:4px 10px;cursor:pointer;font-family:ui-monospace,monospace;font-size:12px;}' +
            '.close:hover{color:' + ink + ';border-color:' + inkMuted + ';}' +
            '.body{padding:18px 20px;display:flex;flex-direction:column;gap:16px;}' +
            '.err{border:1px solid ' + border + ';border-radius:8px;padding:14px 16px;background:' + bgSurface + ';}' +
            '.meta{font-family:ui-monospace,"JuliaMono","SFMono-Regular",Menlo,monospace;font-size:12px;color:' + inkMuted + ';margin-bottom:8px;display:flex;gap:10px;flex-wrap:wrap;}' +
            '.loc{color:' + crimson + ';font-weight:600;}' +
            '.msg{font-family:ui-monospace,"JuliaMono","SFMono-Regular",Menlo,monospace;font-size:13px;line-height:1.5;white-space:pre-wrap;word-break:break-word;margin:0;color:' + ink + ';}' +
            '.stack{margin-top:10px;padding:10px 12px;border-radius:6px;background:' + bgCard + ';border:1px solid ' + border + ';font-family:ui-monospace,"JuliaMono","SFMono-Regular",Menlo,monospace;font-size:11.5px;line-height:1.45;color:' + inkMuted + ';white-space:pre-wrap;overflow-x:auto;max-height:220px;}';
        root.appendChild(style);

        var backdrop = document.createElement('div');
        backdrop.className = 'backdrop';
        var card = document.createElement('div');
        card.className = 'card';

        var hdr = document.createElement('div');
        hdr.className = 'hdr';
        var title = document.createElement('div');
        title.className = 'title';
        var badge = document.createElement('span');
        badge.className = 'badge';
        badge.textContent = 'Therapy Dev Error';
        var countLabel = document.createElement('span');
        countLabel.textContent = activeDevErrors.length === 1 ? '1 active error' : (activeDevErrors.length + ' active errors');
        title.appendChild(badge);
        title.appendChild(countLabel);

        var closeBtn = document.createElement('button');
        closeBtn.className = 'close';
        closeBtn.type = 'button';
        closeBtn.textContent = 'Dismiss (Esc)';
        closeBtn.addEventListener('click', function() {
            host.style.display = 'none';
        });

        hdr.appendChild(title);
        hdr.appendChild(closeBtn);
        card.appendChild(hdr);

        var body = document.createElement('div');
        body.className = 'body';
        activeDevErrors.forEach(function(err) {
            var block = document.createElement('div');
            block.className = 'err';

            var meta = document.createElement('div');
            meta.className = 'meta';
            var kindSpan = document.createElement('span');
            kindSpan.textContent = '[' + (err.kind || 'error') + ']';
            meta.appendChild(kindSpan);

            if (err.target) {
                var tgtSpan = document.createElement('span');
                tgtSpan.textContent = String(err.target);
                meta.appendChild(tgtSpan);
            }
            if (err.file) {
                var locSpan = document.createElement('span');
                locSpan.className = 'loc';
                locSpan.textContent = err.file + (err.line ? (':' + err.line) : '');
                meta.appendChild(locSpan);
            }
            block.appendChild(meta);

            var msgPre = document.createElement('pre');
            msgPre.className = 'msg';
            msgPre.textContent = err.message || 'Unknown error';
            block.appendChild(msgPre);

            if (err.stacktrace) {
                var stackPre = document.createElement('pre');
                stackPre.className = 'stack';
                stackPre.textContent = err.stacktrace;
                block.appendChild(stackPre);
            }
            body.appendChild(block);
        });

        card.appendChild(body);
        backdrop.appendChild(card);
        root.appendChild(backdrop);
        host.style.display = 'block';
    }

    document.addEventListener('keydown', function(e) {
        if (e.key === 'Escape' && overlayHost && overlayHost.style.display === 'block') {
            overlayHost.style.display = 'none';
        }
    });

    function showDevError(err) {
        if (!err) return;
        var key = (err.kind || '') + '::' + (err.target || '');
        activeDevErrors = activeDevErrors.filter(function(existing) {
            return ((existing.kind || '') + '::' + (existing.target || '')) !== key;
        });
        activeDevErrors.unshift(err);
        renderOverlay();
    }

    function clearDevError(kind, target) {
        if (!kind && !target) {
            activeDevErrors = [];
        } else {
            activeDevErrors = activeDevErrors.filter(function(err) {
                if (kind && err.kind !== kind) return true;
                if (target && err.target !== target) return true;
                return false;
            });
        }
        renderOverlay();
    }

    function ensurePillHost() {
        if (pillHost && document.body && document.body.contains(pillHost)) {
            return pillHost;
        }
        pillHost = document.createElement('therapy-dev-pill');
        pillHost.style.cssText = 'position:fixed;right:16px;bottom:16px;z-index:2147483646;pointer-events:none;';
        pillHost.attachShadow({ mode: 'open' });
        if (document.body) {
            document.body.appendChild(pillHost);
        }
        return pillHost;
    }

    function showCompilingPill(label) {
        if (!document.body) return;
        var host = ensurePillHost();
        var root = host.shadowRoot;
        while (root.firstChild) root.removeChild(root.firstChild);

        var dark = isDarkTheme();
        var bg = dark ? '#161614' : '#ffffff';
        var ink = dark ? '#efece6' : '#1a1a18';
        var indigo = dark ? '#637EC4' : '#4D66A8';
        var border = dark ? 'rgba(99,126,196,0.4)' : 'rgba(77,102,168,0.35)';

        var style = document.createElement('style');
        style.textContent =
            '@keyframes tpulse{0%,100%{opacity:1;}50%{opacity:0.35;}}' +
            '.pill{display:inline-flex;align-items:center;gap:8px;padding:7px 12px;border-radius:999px;background:' + bg + ';color:' + ink + ';border:1px solid ' + border + ';box-shadow:0 6px 20px rgba(0,0,0,0.18);font-family:ui-monospace,"JuliaMono",monospace;font-size:12px;}' +
            '.dot{width:8px;height:8px;border-radius:999px;background:' + indigo + ';animation:tpulse 1.1s ease-in-out infinite;}';
        root.appendChild(style);

        var pill = document.createElement('div');
        pill.className = 'pill';
        var dot = document.createElement('span');
        dot.className = 'dot';
        var text = document.createElement('span');
        text.textContent = label || 'Compiling island...';
        pill.appendChild(dot);
        pill.appendChild(text);
        root.appendChild(pill);
        host.style.display = 'block';
    }

    function hideCompilingPill() {
        if (pillHost) {
            pillHost.style.display = 'none';
        }
    }

    function showConfigBanner(files) {
        if (!document.body) return;
        if (!configBannerHost || !document.body.contains(configBannerHost)) {
            configBannerHost = document.createElement('therapy-dev-config-banner');
            configBannerHost.style.cssText = 'position:fixed;left:16px;bottom:16px;z-index:2147483645;';
            configBannerHost.attachShadow({ mode: 'open' });
            document.body.appendChild(configBannerHost);
        }
        var root = configBannerHost.shadowRoot;
        while (root.firstChild) root.removeChild(root.firstChild);

        var dark = isDarkTheme();
        var bg = dark ? '#161614' : '#ffffff';
        var ink = dark ? '#efece6' : '#1a1a18';
        var plum = dark ? '#9474B8' : '#7C5C9E';
        var border = dark ? 'rgba(148,116,184,0.45)' : 'rgba(124,92,158,0.4)';

        var style = document.createElement('style');
        style.textContent =
            '.banner{display:flex;align-items:center;gap:10px;padding:9px 14px;border-radius:8px;background:' + bg + ';color:' + ink + ';border:1px solid ' + border + ';border-left:3px solid ' + plum + ';box-shadow:0 8px 24px rgba(0,0,0,0.2);font-family:ui-monospace,"JuliaMono",monospace;font-size:12px;}' +
            '.btn{background:transparent;border:none;color:' + plum + ';cursor:pointer;font-weight:700;padding:0 4px;}';
        root.appendChild(style);

        var bar = document.createElement('div');
        bar.className = 'banner';
        var txt = document.createElement('span');
        var list = Array.isArray(files) && files.length ? files.join(', ') : 'app config';
        txt.textContent = 'Config changed (' + list + ') — restart dev server to apply';
        var dismiss = document.createElement('button');
        dismiss.className = 'btn';
        dismiss.type = 'button';
        dismiss.textContent = '×';
        dismiss.addEventListener('click', function() {
            configBannerHost.style.display = 'none';
        });
        bar.appendChild(txt);
        bar.appendChild(dismiss);
        root.appendChild(bar);
        configBannerHost.style.display = 'block';
    }

    function reportRuntimeError(islandName, err) {
        var msg = err && err.message ? String(err.message) : String(err || 'WASM runtime error');
        var stack = err && err.stack ? String(err.stack) : '';
        showDevError({
            kind: 'wasm_runtime',
            target: islandName || 'island',
            file: '',
            line: 0,
            message: msg,
            stacktrace: stack
        });
        send({
            type: 'dev_runtime_error',
            island: islandName || 'island',
            message: msg,
            stack: stack
        });
    }

    function handleHMR(msg) {
        switch (msg.event) {
            case 'island_update':
                handleIslandUpdate(msg);
                break;
            case 'css_update':
                handleCSSUpdate(msg);
                break;
            case 'page_reload':
                console.log('[HMR] Reloading page' + (msg.reason ? (' (' + msg.reason + ')') : ''));
                window.location.reload();
                break;
            case 'compiling':
                showCompilingPill(msg.label || ('Compiling ' + (msg.island || 'island') + '...'));
                break;
            case 'ready':
                hideCompilingPill();
                break;
            case 'error':
                hideCompilingPill();
                if (Array.isArray(msg.errors)) {
                    msg.errors.forEach(showDevError);
                } else if (msg.error) {
                    showDevError(msg.error);
                }
                break;
            case 'clear_error':
                clearDevError(msg.kind, msg.target);
                break;
            case 'config_changed':
                showConfigBanner(msg.files || []);
                break;
            default:
                console.warn('[HMR] Unknown event:', msg.event);
        }
    }

    function snapshotIslandState(island) {
        var snapshot = {};
        if (island._wasmExports) {
            for (var name in island._wasmExports) {
                if (name.startsWith('_get_s') && typeof island._wasmExports[name] === 'function') {
                    try {
                        var val = island._wasmExports[name]();
                        snapshot[name] = { value: val, type: typeof val, kind: 'fn' };
                    } catch (e) {}
                } else if (name.startsWith('signal_') && island._wasmExports[name] && 'value' in island._wasmExports[name]) {
                    try {
                        var val2 = island._wasmExports[name].value;
                        snapshot[name] = { value: val2, type: typeof val2, kind: 'global' };
                    } catch (e) {}
                }
            }
        }
        return snapshot;
    }

    function cleanupIsland(island) {
        if (island._therapyAbort) {
            try { island._therapyAbort.abort(); } catch (e) {}
            island._therapyAbort = null;
        }
        if (Array.isArray(island._therapyUnsubs)) {
            island._therapyUnsubs.forEach(function(unsub) {
                if (typeof unsub === 'function') {
                    try { unsub(); } catch (e) {}
                }
            });
            island._therapyUnsubs = [];
        }
        island.removeAttribute('data-hydrated');
        island.removeAttribute('data-hydrating');
        island.removeAttribute('data-observing');
    }

    function restoreIslandState(island, snapshot) {
        if (!island._wasmExports || !snapshot || Object.keys(snapshot).length === 0) return;
        var compatible = true;
        for (var name in snapshot) {
            if (snapshot[name].kind === 'fn') {
                var setter = name.replace('_get_s', '_set_s');
                if (typeof island._wasmExports[name] !== 'function' || typeof island._wasmExports[setter] !== 'function') {
                    compatible = false; break;
                }
                if (typeof island._wasmExports[name]() !== snapshot[name].type) { compatible = false; break; }
            } else {
                if (!(name in island._wasmExports)) { compatible = false; break; }
                if (typeof island._wasmExports[name].value !== snapshot[name].type) { compatible = false; break; }
            }
        }
        if (compatible) {
            for (var key in snapshot) {
                try {
                    if (snapshot[key].kind === 'fn') {
                        var fnSetter = key.replace('_get_s', '_set_s');
                        island._wasmExports[fnSetter](snapshot[key].value);
                    } else {
                        island._wasmExports[key].value = snapshot[key].value;
                    }
                } catch (e) {}
            }
        }
    }

    function refreshIslandSSR(islandName, islands) {
        return fetch(window.location.href, {
            cache: 'no-store',
            headers: { 'X-Therapy-HMR-Refresh': '1' }
        }).then(function(resp) {
            if (!resp.ok) return;
            return resp.text().then(function(html) {
                var doc = new DOMParser().parseFromString(html, 'text/html');
                var fresh = doc.querySelectorAll('[data-component="' + islandName + '"]');
                if (fresh.length === islands.length) {
                    for (var i = 0; i < islands.length; i++) {
                        islands[i].innerHTML = fresh[i].innerHTML;
                        if (fresh[i].hasAttribute('data-props')) {
                            islands[i].setAttribute('data-props', fresh[i].getAttribute('data-props'));
                        }
                    }
                }
            });
        }).catch(function(err) {
            console.warn('[HMR] SSR refresh failed for', islandName, err);
        });
    }

    function handleIslandUpdate(msg) {
        var islandName = msg.island;
        var wasmJs = msg.wasm_js;
        if (!islandName || !wasmJs) return;

        hideCompilingPill();
        clearDevError('island_compile', islandName);
        clearDevError('wasm_runtime', islandName);

        var islands = Array.prototype.slice.call(
            document.querySelectorAll('[data-component="' + islandName + '"]')
        );
        if (!islands.length) {
            return;
        }

        console.log('[HMR] Island update:', islandName, '(' + islands.length + ' instance' + (islands.length === 1 ? '' : 's') + ')');

        var snapshots = islands.map(function(el) {
            var snap = snapshotIslandState(el);
            cleanupIsland(el);
            return snap;
        });

        var needsSSR = !!msg.ssr_changed;
        var prep = needsSSR ? refreshIslandSSR(islandName, islands) : Promise.resolve();

        prep.then(function() {
            try {
                // Prevent auto-idle scheduling race; we explicitly hydrate each target below
                var prevFlag = window._therapyRouterHydrating;
                window._therapyRouterHydrating = true;
                var script = document.createElement('script');
                script.textContent = wasmJs;
                document.head.appendChild(script);
                document.head.removeChild(script);
                window._therapyRouterHydrating = prevFlag;
            } catch (e) {
                console.error('[HMR] Failed to evaluate island script:', islandName, e);
                reportRuntimeError(islandName, e);
                return;
            }

            var hydrateFn = window.TherapyHydrate && window.TherapyHydrate[islandName];
            var promises = islands.map(function(el, idx) {
                if (typeof hydrateFn === 'function') {
                    try { hydrateFn(el); } catch (e) { reportRuntimeError(islandName, e); }
                }
                var p = el._hydrationPromise || Promise.resolve();
                return p.then(function() {
                    restoreIslandState(el, snapshots[idx]);
                });
            });

            Promise.all(promises).then(function() {
                window.dispatchEvent(new CustomEvent('therapy:hmr:island_update', {
                    detail: { island: islandName }
                }));
            });
        });
    }

    function handleCSSUpdate(msg) {
        clearDevError('css', 'tailwind');
        var href = msg.href;
        var css = msg.css;

        if (href) {
            var existing = document.querySelector('link[rel="stylesheet"][href*="styles.css"]');
            var oldInline = document.getElementById('therapy-hmr-css');
            var nextLink = document.createElement('link');
            nextLink.rel = 'stylesheet';
            nextLink.href = href;
            nextLink.onload = function() {
                if (existing && existing.parentNode) existing.parentNode.removeChild(existing);
                if (oldInline && oldInline.parentNode) oldInline.parentNode.removeChild(oldInline);
                window.dispatchEvent(new CustomEvent('therapy:hmr:css_update', {
                    detail: { href: href, version: msg.version }
                }));
            };
            nextLink.onerror = function() {
                if (nextLink.parentNode) nextLink.parentNode.removeChild(nextLink);
                console.warn('[HMR] Failed to load updated stylesheet:', href);
            };
            if (existing && existing.parentNode) {
                existing.parentNode.insertBefore(nextLink, existing.nextSibling);
            } else {
                document.head.appendChild(nextLink);
            }
            console.log('[HMR] CSS link swap:', href);
            return;
        }

        if (typeof css === 'string') {
            console.log('[HMR] CSS inline update:', (css.length / 1024).toFixed(1), 'KB');
            var existingLink = document.querySelector('link[href*="styles.css"]');
            var oldHmr = document.getElementById('therapy-hmr-css');
            if (oldHmr) {
                oldHmr.textContent = css;
            } else {
                var style = document.createElement('style');
                style.id = 'therapy-hmr-css';
                style.textContent = css;
                if (existingLink && existingLink.parentNode) {
                    existingLink.parentNode.insertBefore(style, existingLink.nextSibling);
                } else {
                    document.head.appendChild(style);
                }
            }
            if (existingLink && existingLink.parentNode) {
                existingLink.parentNode.removeChild(existingLink);
            }
            window.dispatchEvent(new CustomEvent('therapy:hmr:css_update'));
        }
    }
"""
end
