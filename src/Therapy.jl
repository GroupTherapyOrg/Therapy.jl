module Therapy

# Core Reactivity
include("Reactivity/Types.jl")
include("Reactivity/Context.jl")
include("Reactivity/Effect.jl")
include("Reactivity/Memo.jl")
include("Reactivity/Signal.jl")
include("Reactivity/Resource.jl")
include("Reactivity/JsInterop.jl")

# DOM
include("DOM/VNode.jl")
include("DOM/Elements.jl")
include("DOM/Events.jl")

# Components
include("Components/Props.jl")
include("Components/Component.jl")
include("Components/Island.jl")
include("Components/Lifecycle.jl")
include("Components/Suspense.jl")
include("Components/ErrorBoundary.jl")

# Secrets & ENV guardrails (must load before SSR/Render.jl and App/App.jl)
include("Secrets.jl")

# SSR
include("SSR/Render.jl")

# External Library Support (depends on SSR/Render.jl for RawHtml)
include("Components/ExternalLibrary.jl")
include("Components/SnapshotNotebook.jl")

# Router
include("Router/Router.jl")

# Tailwind
include("Styles/Tailwind.jl")

# Server
include("Server/Middleware.jl")
include("Server/WebSocket.jl")
include("Server/WebSocketClient.jl")
include("Server/ApiRoutes.jl")
include("Server/StaticFiles.jl")

# Compiler
include("Compiler/Compile.jl")

# Static Site Generator
include("SSG/StaticSite.jl")

# App Framework
include("App/App.jl")

# Exports - Reactivity
export create_signal,
    create_effect,
    create_memo,
    create_selector,
    batch,
    untrack,
    dispose!,
    js,
    set_shared!
export register_canvas_provider!, active_canvas_provider, CanvasProvider
export HostExtension, register_host_extension!, unregister_host_extension!, active_host_extensions
export create_compilable_signal, CompilableSignal, CompilableSetter
export BindBool, BindClass, BindModal, ShowDescendants

# Exports - Resource (async data primitives)
export Resource, ResourceState, create_resource, refetch!, loading, ready
export RESOURCE_PENDING, RESOURCE_LOADING, RESOURCE_READY, RESOURCE_ERROR

# Exports - Suspense (async loading boundaries)
export Suspense, SuspenseNode, SuspenseContext, Await
export register_resource!, current_suspense_context

# Exports - ErrorBoundary (error handling)
export ErrorBoundary, ErrorBoundaryNode, ErrorBoundaryContext
export has_error, get_error, throw_to_boundary
export current_error_boundary

# Exports - Context API (leptos-style component data sharing)
export Context, ContextProvider
export provide_context, use_context, use_context_signal
export push_context_scope!, pop_context_scope!, set_context_value!, get_context_value
export push_symbol_context_scope!, pop_symbol_context_scope!

# Exports - DOM Elements (Capitalized like JSX)
export VNode, Fragment, Show, For, ForNode, RawHtml
export Div, Span, P, A, Button, Input, Form, Label, Br, Hr
export H1, H2, H3, H4, H5, H6, Strong, Em, Code, Pre, Blockquote
export Ul, Ol, Li, Dl, Dt, Dd
export Table, Thead, Tbody, Tfoot, Tr, Th, Td, Caption
export Img, Video, Audio, Source, Iframe
export Header, Footer, Nav, MainEl, Section, Article, Aside
export Details, Summary, Dialog, Figure, Figcaption
export Textarea, Select, Option, Fieldset, Legend
export Script, Style, Meta
export Svg, Path, Circle, Rect, Line, Polygon, Polyline, Text, G, Defs, Use
export Canvas

# Exports - Components (DEPRECATED: use plain functions + @island instead)
# component, Props, get_prop, get_children removed from exports in T27.
# Still accessible as Therapy.component etc. for backward compat during transition.
export render_component

# Exports - Islands (interactive components compiled to JavaScript)
export @island,
    island,
    IslandDef,
    IslandVNode,
    ChildrenSlot,
    get_islands,
    clear_islands!,
    is_island

# Exports - Lifecycle
export on_mount, on_cleanup

# Exports - External Libraries
export register_external_library, external_library_script, register_codemirror_pluto
export ExternalLibraryConfig, EXTERNAL_LIBRARIES

# Exports - SSR
export render_to_string, render_page

# Exports - Router
export create_router, match_route, handle_request, NavLink, router_script, print_routes
export client_router_script # Client-side routing

# Exports - Router Hooks (reactive route access)
export use_params, use_query, use_location
export set_route_params!, set_route_query!, set_route_path!
export parse_query_string, encode_uri_component, decode_uri_component
export RouteParams, RouteQuery

# Exports - Nested Routing (Outlet)
export Outlet, OutletNode, OutletContext
export with_outlet_context, set_outlet_child!, current_outlet_context
export NestedRoute, match_nested_route, render_nested_routes

# Exports - Tailwind
export tailwind_cdn, tailwind_config, build_tailwind_css
export ensure_tailwind_input

# Exports - Middleware
export compose_middleware, write_response
export CorsMiddleware, RateLimiterMiddleware, BearerAuthMiddleware

# Exports - API Routes
export json_response, create_api_router
export json_body, text_body, form_body, query_params

# Exports - Static Files
export staticfiles, dynamicfiles, asset_url

# Exports - WebSocket
export handle_websocket, websocket_client_script
export on_ws_connect, off_ws_connect, on_ws_disconnect, off_ws_disconnect
export broadcast_all, broadcast_all_binary, send_ws_message, send_ws_binary
export ws_connection_count, ws_connection_ids
export WSConnection, WS_CONNECTIONS, CHANNEL_SUBSCRIBERS
export websocket, handle_ws_upgrade, match_ws_route
export ws_routes, clear_ws_routes!
export subscribe, unsubscribe, get_subscriptions
export broadcast_channel, broadcast_channel_binary, channel_connections, channel_count
export on_channel_message, off_channel_message
export on_channel_binary, off_channel_binary
export on_ws_binary, off_ws_binary
export ws_max_binary_frame_bytes, set_ws_max_binary_frame_bytes!
export ws_max_pending_sends, set_ws_max_pending_sends!

# Exports - Compiler
export compile_island, compile_island_wasm
export WasmPlatformSpec, WasmLinkedModule, WasmCompileResult
export DEFAULT_WASM_PLATFORM, wasm_platform_triplet, wasm_backend_fingerprint
export wasm_cache_dir, clear_wasm_cache!
export SnapshotNotebook, load_snapshot_notebooks
export IslandJSOutput
export signal_runtime_js, signal_runtime_script
export compute_position, SIDE_BOTTOM, SIDE_TOP, SIDE_RIGHT, SIDE_LEFT
export ALIGN_START, ALIGN_CENTER, ALIGN_END, VIEWPORT_PAD

# Exports - Static Site Generator
export SiteConfig, PageRoute, BuildResult, build_static_site

# Exports - Secrets & ENV Guardrails
export SecretValue, SecretError, SecretLeakError
export secret, reveal, with_secret, shred!, is_shredded
export public_env, load_dotenv!, scan_build_for_secrets

# Exports - App Framework
export App, InteractiveComponent, DevServerHandle
export dev, serve, build, preview, run_app, apply_config_file!

# Module initialization
function __init__() end

end # module
