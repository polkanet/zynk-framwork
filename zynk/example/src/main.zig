const std = @import("std");
const zynk = @import("zynk");

const version = "0.1.0";
const default_port: u16 = 3000;

/// The app's own metrics instance; handlers read it for /metrics and /status.
var metrics_state: zynk.metrics.Metrics = .{};

const Post = struct {
    id: []const u8,
    title: []const u8,
    lead: []const u8,
    summary: []const u8,
};

const posts = [_]Post{
    .{
        .id = "1",
        .title = "Getting Started",
        .lead = "Install Zynk, register a route and return HTML from a handler.",
        .summary = "Basics · 5 min",
    },
    .{
        .id = "2",
        .title = "Routing Deep Dive",
        .lead = "How the radix-tree router matches static segments, parameters and groups.",
        .summary = "Internals · 7 min",
    },
};

fn findPost(id: []const u8) ?Post {
    for (posts) |post| {
        if (std.mem.eql(u8, post.id, id)) return post;
    }
    return null;
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const port = resolvePort(init, allocator);

    var app = try zynk.App.initWith(allocator, .{
        .host = "0.0.0.0",
        .port = port,
        .name = "Zynk",
    });
    defer app.deinit();

    metrics_state = zynk.metrics.Metrics.init();

    try app.use(zynk.logger);
    try app.use(try zynk.cors.init(allocator, .{}));
    try app.use(cacheControl);
    try app.use(try zynk.compression.init(allocator, .{ .min_size = 512 }));
    try app.use(metrics_state.middleware());

    app.notFound(notFoundPage);

    try app.get("/", index);
    try app.get("/style.css", serveStyle);
    try app.get("/app.js", serveScript);
    try app.get("/favicon.svg", favicon);
    try app.get("/og.jpg", ogImage);
    try app.get("/robots.txt", robots);
    try app.get("/sitemap.xml", sitemap);
    try app.get("/metrics", metricsPage);
    try app.get("/health", health);
    try app.get("/docs", docs);
    try app.get("/hello/:name", hello);
    try app.get("/api/json", apiJson);
    try app.get("/api/users/:id", apiUser);
    try app.get("/about", about);
    try app.get("/blog", blog);
    try app.get("/blog/:id", blogPost);

    var api = app.group("/api/v1");
    try api.get("/status", status);
    try api.get("/echo/:msg", echo);

    std.debug.print("Starting example on http://localhost:{d}\n", .{port});
    try app.listenWithConfig();
}

/// `--port=8080` or `PORT=8080`, falling back to 3000.
fn resolvePort(init: std.process.Init, allocator: std.mem.Allocator) u16 {
    var args = std.process.Args.Iterator.initAllocator(init.minimal.args, allocator) catch {
        return portFromEnv(init);
    };
    defer args.deinit();

    _ = args.skip(); // argv[0]
    while (args.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--port=")) {
            return std.fmt.parseInt(u16, arg["--port=".len..], 10) catch default_port;
        }
    }

    return portFromEnv(init);
}

fn portFromEnv(init: std.process.Init) u16 {
    const value = init.environ_map.get("PORT") orelse return default_port;
    return std.fmt.parseInt(u16, std.mem.trim(u8, value, " \t\r\n"), 10) catch default_port;
}

/// HTML is always revalidated so content edits show up immediately.
fn cacheControl(ctx: *zynk.Context, next: zynk.Handler) !void {
    try next(ctx);
    const content_type = ctx.response.headers.get("content-type") orelse return;
    if (std.mem.startsWith(u8, content_type, "text/html")) {
        _ = try ctx.response.setHeader("cache-control", "no-cache");
    }
}

// ---------------------------------------------------------------------------
// Stylesheet
// ---------------------------------------------------------------------------

fn serveStyle(ctx: *zynk.Context) !void {
    _ = try ctx.response.contentType("text/css; charset=utf-8");
    _ = try ctx.response.setHeader("cache-control", "public, max-age=300");
    try ctx.response.body.appendSlice(ctx.allocator,
        \\/* Zynk — stylesheet */
        \\:root {
        \\  --bg: #fcfcfb;
        \\  --ink: #16181c;
        \\  --muted: #5b6068;
        \\  --faint: #8a8f97;
        \\  --rule: #e5e5e1;
        \\  --code: #f5f5f2;
        \\  --accent: #1d4ed8;
        \\  --code-ink: #2a2d33;
        \\  --sans: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
        \\  --mono: ui-monospace, SFMono-Regular, "SF Mono", Menlo, Consolas, "Liberation Mono", monospace;
        \\  --max: 960px;
        \\}
        \\
        \\* { margin: 0; padding: 0; box-sizing: border-box; }
        \\html { scroll-behavior: smooth; scroll-padding-top: 5rem; }
        \\body {
        \\  background: var(--bg);
        \\  color: var(--ink);
        \\  font: 16px/1.65 var(--sans);
        \\  -webkit-font-smoothing: antialiased;
        \\  min-height: 100vh;
        \\  display: flex;
        \\  flex-direction: column;
        \\}
        \\main { flex: 1; }
        \\.wrap { max-width: var(--max); margin: 0 auto; padding: 0 1.5rem; }
        \\a { color: var(--accent); text-decoration: none; }
        \\a:hover { text-decoration: underline; text-underline-offset: 2px; }
        \\p a, li a { text-decoration: underline; text-underline-offset: 2px; text-decoration-color: #c9ccd2; }
        \\p a:hover, li a:hover { text-decoration-color: var(--accent); }
        \\code, pre { font-family: var(--mono); }
        \\::selection { background: #dfe6ff; }
        \\:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; border-radius: 2px; }
        \\.skip { position: absolute; left: -9999px; }
        \\.skip:focus {
        \\  left: 1rem; top: 1rem; background: #fff; padding: .4rem .7rem;
        \\  border: 1px solid var(--rule); border-radius: 3px; font-size: .85rem;
        \\}
        \\
        \\/* ---------- nav ---------- */
        \\.nav { border-bottom: 1px solid var(--rule); }
        \\.nav-inner {
        \\  max-width: var(--max); margin: 0 auto; padding: .95rem 1.5rem;
        \\  display: flex; align-items: baseline; gap: 2rem;
        \\}
        \\.brand { color: var(--ink); font-size: .95rem; font-weight: 600; letter-spacing: -.01em; }
        \\.brand:hover { text-decoration: none; }
        \\.brand .ver {
        \\  font-family: var(--mono); font-size: 11px; font-weight: 400;
        \\  color: var(--faint); margin-left: .45rem;
        \\}
        \\.nav-links { margin-left: auto; display: flex; gap: 1.6rem; }
        \\.nav-links a { color: var(--muted); font-size: .875rem; }
        \\.nav-links a:hover, .nav-links a[aria-current="page"] { color: var(--ink); text-decoration: none; }
        \\
        \\/* ---------- hero ---------- */
        \\.hero { padding: 4.5rem 0 3.5rem; }
        \\.hero h1 {
        \\  font-size: clamp(2rem, 4.6vw, 2.9rem); font-weight: 600;
        \\  letter-spacing: -.03em; line-height: 1.12; max-width: 22ch;
        \\}
        \\.lede { margin-top: 1.2rem; max-width: 58ch; color: var(--muted); font-size: 1.02rem; }
        \\.actions { display: flex; align-items: center; flex-wrap: wrap; gap: 1.5rem; margin-top: 1.7rem; }
        \\.btn {
        \\  display: inline-block; font-size: .9rem; font-weight: 500;
        \\  padding: .55rem 1rem; border-radius: 4px;
        \\  background: var(--ink); border: 1px solid var(--ink); color: #fff;
        \\}
        \\.btn:hover { background: #000; text-decoration: none; color: #fff; }
        \\.link-arrow { font-size: .9rem; color: var(--muted); }
        \\.link-arrow:hover { color: var(--ink); text-decoration: none; }
        \\
        \\/* ---------- sections ---------- */
        \\.section { padding: 3.25rem 0; border-top: 1px solid var(--rule); }
        \\.section-head { max-width: 62ch; margin-bottom: 1.9rem; }
        \\.eyebrow {
        \\  font-family: var(--mono); font-size: 11px; letter-spacing: .08em;
        \\  text-transform: uppercase; color: var(--faint); margin-bottom: .55rem;
        \\}
        \\h2 { font-size: 1.3rem; font-weight: 600; letter-spacing: -.02em; line-height: 1.3; }
        \\.section-head p { color: var(--muted); font-size: .95rem; margin-top: .5rem; }
        \\
        \\/* ---------- feature list ---------- */
        \\.items { display: grid; grid-template-columns: 1fr 1fr; column-gap: 3rem; }
        \\.item { padding: 1.05rem 0; border-top: 1px solid var(--rule); }
        \\.item h3 { font-size: .95rem; font-weight: 600; margin-bottom: .2rem; }
        \\.item p { color: var(--muted); font-size: .9rem; }
        \\.item code, .section-head code, .prose p code {
        \\  font-size: .85em; color: var(--code-ink);
        \\}
        \\
        \\/* ---------- module list ---------- */
        \\.mods { display: grid; grid-template-columns: 1fr 1fr; column-gap: 3rem; list-style: none; }
        \\.mods li {
        \\  display: flex; gap: .6rem; align-items: baseline;
        \\  padding: .48rem 0; border-top: 1px solid var(--rule);
        \\  font-size: .875rem; color: var(--muted);
        \\}
        \\.mods b { font-family: var(--mono); font-weight: 400; font-size: .82rem; color: var(--ink); min-width: 9.5rem; }
        \\
        \\/* ---------- code ---------- */
        \\.code { border: 1px solid var(--rule); border-radius: 4px; background: var(--code); overflow: hidden; }
        \\.code .bar {
        \\  display: flex; align-items: center; gap: .5rem;
        \\  padding: .45rem .85rem; border-bottom: 1px solid var(--rule);
        \\  font-family: var(--mono); font-size: 11px; color: var(--faint);
        \\}
        \\.code .bar .copy {
        \\  margin-left: auto; background: none; border: 1px solid var(--rule);
        \\  border-radius: 3px; padding: .05rem .4rem; cursor: pointer;
        \\  font-family: var(--mono); font-size: 10.5px; color: var(--muted);
        \\}
        \\.code .bar .copy:hover { color: var(--ink); border-color: var(--faint); }
        \\.code pre { padding: .9rem 1rem; overflow-x: auto; font-size: 12.5px; line-height: 1.7; color: var(--code-ink); tab-size: 4; }
        \\.tk-s { color: #0b6b45; }
        \\.tk-c { color: var(--faint); font-style: italic; }
        \\.tk-k, .tk-t, .tk-f, .tk-n { color: inherit; }
        \\
        \\/* ---------- steps ---------- */
        \\.step { display: grid; grid-template-columns: 2rem 1fr; gap: 1rem; padding: 1.2rem 0; border-top: 1px solid var(--rule); }
        \\.step:first-child { border-top: none; padding-top: 0; }
        \\.step .n { font-family: var(--mono); font-size: 12px; color: var(--faint); padding-top: .18rem; }
        \\.step h3 { font-size: .95rem; font-weight: 600; margin-bottom: .2rem; }
        \\.step p { color: var(--muted); font-size: .9rem; }
        \\.step .code, .step .terminal { margin-top: .7rem; }
        \\.step .link-arrow { display: inline-block; margin-top: .6rem; }
        \\.terminal {
        \\  border: 1px solid var(--rule); border-radius: 4px; background: var(--code);
        \\  padding: .7rem .9rem; overflow-x: auto;
        \\  font-family: var(--mono); font-size: 12.5px; line-height: 1.8; color: var(--code-ink);
        \\}
        \\.terminal .p { color: var(--faint); }
        \\.terminal .c { color: var(--faint); }
        \\
        \\/* ---------- route table ---------- */
        \\.rows { display: grid; }
        \\.rows a {
        \\  display: flex; align-items: baseline; gap: 1rem;
        \\  padding: .7rem 0; border-top: 1px solid var(--rule);
        \\  color: var(--ink); font-size: .9rem;
        \\}
        \\.rows a:hover { text-decoration: none; }
        \\.rows a:hover .path { color: var(--accent); }
        \\.rows .m { font-family: var(--mono); font-size: 11px; letter-spacing: .04em; color: var(--faint); width: 2.2rem; }
        \\.rows .path { font-family: var(--mono); font-size: 12.5px; }
        \\.rows .note { margin-left: auto; color: var(--faint); font-size: .8rem; }
        \\
        \\/* ---------- content pages ---------- */
        \\.page { padding: 3.5rem 0 4rem; }
        \\.page-head { max-width: 62ch; margin-bottom: 2.2rem; }
        \\.page-head h1 {
        \\  font-size: clamp(1.7rem, 3.6vw, 2.2rem); font-weight: 600;
        \\  letter-spacing: -.025em; line-height: 1.15; margin-top: .45rem;
        \\}
        \\.page-head .lede { margin-top: .85rem; }
        \\.prose { max-width: 68ch; font-size: .98rem; color: #2f3439; }
        \\.prose h2 { margin: 2.4rem 0 .55rem; font-size: 1.15rem; }
        \\.prose h3 { font-size: .98rem; font-weight: 600; margin: 1.5rem 0 .35rem; }
        \\.prose p { margin-bottom: .9rem; }
        \\.prose ul, .prose ol { margin: 0 0 1rem 1.1rem; }
        \\.prose li { margin-bottom: .3rem; }
        \\.prose code {
        \\  background: var(--code); border: 1px solid var(--rule);
        \\  border-radius: 3px; padding: .04rem .3rem; font-size: .85em; color: var(--code-ink);
        \\}
        \\.prose .code, .prose .terminal { margin: 1rem 0 1.4rem; }
        \\.note {
        \\  border-left: 2px solid var(--rule); padding-left: 1rem;
        \\  color: var(--muted); font-size: .9rem; margin: 1.2rem 0;
        \\}
        \\
        \\/* ---------- docs ---------- */
        \\.docs { display: grid; grid-template-columns: 170px 1fr; gap: 3.5rem; padding: 3rem 0 4rem; }
        \\.docs-side { position: sticky; top: 1.5rem; align-self: start; font-size: .85rem; }
        \\.docs-side .label {
        \\  font-family: var(--mono); font-size: 11px; letter-spacing: .08em;
        \\  text-transform: uppercase; color: var(--faint); margin-bottom: .7rem;
        \\}
        \\.docs-side ul { list-style: none; display: grid; gap: .32rem; }
        \\.docs-side a { color: var(--muted); }
        \\.docs-side a:hover { color: var(--ink); text-decoration: none; }
        \\
        \\/* ---------- blog ---------- */
        \\.posts { display: grid; max-width: 68ch; }
        \\.post { display: block; padding: 1.05rem 0; border-top: 1px solid var(--rule); color: var(--ink); }
        \\.post:hover { text-decoration: none; }
        \\.post:hover h2 { color: var(--accent); }
        \\.post h2 { font-size: 1rem; }
        \\.post p { color: var(--muted); font-size: .9rem; margin-top: .15rem; }
        \\.post .meta { display: block; font-family: var(--mono); font-size: 11px; color: var(--faint); margin-top: .4rem; }
        \\
        \\/* ---------- footer ---------- */
        \\.footer { border-top: 1px solid var(--rule); margin-top: 2rem; }
        \\.footer-inner {
        \\  max-width: var(--max); margin: 0 auto; padding: 1.9rem 1.5rem 2.4rem;
        \\  display: flex; flex-wrap: wrap; align-items: baseline; gap: .6rem 2rem;
        \\  font-size: .85rem; color: var(--faint);
        \\}
        \\.footer-inner .brand { font-size: .875rem; }
        \\.footer-inner .links { margin-left: auto; display: flex; gap: 1.25rem; }
        \\.footer-inner .links a { color: var(--muted); }
        \\
        \\/* ---------- responsive ---------- */
        \\@media (max-width: 760px) {
        \\  .items, .mods { grid-template-columns: 1fr; }
        \\  .docs { grid-template-columns: 1fr; gap: 2rem; }
        \\  .docs-side { position: static; }
        \\  .docs-side ul { display: flex; flex-wrap: wrap; gap: .3rem 1rem; }
        \\  .step { grid-template-columns: 1.5rem 1fr; gap: .75rem; }
        \\  .footer-inner .links { margin-left: 0; }
        \\}
        \\@media (max-width: 520px) {
        \\  .hero { padding-top: 3rem; }
        \\  .hero h1 { max-width: none; }
        \\  .nav-links { gap: 1.1rem; }
        \\  .rows .note { display: none; }
        \\  .mods b { min-width: 8.5rem; }
        \\}
        \\.docs-side a.current { color: var(--ink); font-weight: 500; }
        \\
        \\/* ---------- dark mode ---------- */
        \\@media (prefers-color-scheme: dark) {
        \\  :root {
        \\    color-scheme: dark;
        \\    --bg: #101116;
        \\    --ink: #e9ebf0;
        \\    --muted: #a4a9b3;
        \\    --faint: #7c828d;
        \\    --rule: #262932;
        \\    --code: #171921;
        \\    --code-ink: #d9dce3;
        \\    --accent: #7ea6ff;
        \\  }
        \\  .btn { background: #e9ebf0; border-color: #e9ebf0; color: #101116; }
        \\  .btn:hover { background: #fff; color: #101116; }
        \\  ::selection { background: #2b3a63; }
        \\  .tk-s { color: #7fd6a6; }
        \\}
        \\
        \\@media (prefers-reduced-motion: reduce) {
        \\  html { scroll-behavior: auto; }
        \\}
        \\
    );
}

// ---------------------------------------------------------------------------
// Landing page
// ---------------------------------------------------------------------------

fn index(ctx: *zynk.Context) !void {
    try ctx.html(
        \\<!DOCTYPE html>
        \\<html lang="en">
        \\<head>
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width,initial-scale=1">
        \\<title>Zynk — a web framework for Zig</title>
        \\<meta name="description" content="Zynk is a web framework for the Zig programming language: routing, middleware and server-rendered HTML on top of the standard library.">
        \\<meta property="og:title" content="Zynk — a web framework for Zig">
        \\<meta property="og:description" content="Routing, middleware and server-rendered HTML on top of the Zig standard library. One static binary, no dependencies.">
        \\<meta property="og:type" content="website">
        \\<meta property="og:image" content="/og.jpg">
        \\<meta name="twitter:card" content="summary_large_image">
        \\<link rel="icon" href="/favicon.svg" type="image/svg+xml">
        \\<link rel="stylesheet" href="/style.css">
        \\<script src="/app.js" defer></script>
        \\</head>
        \\<body>
        \\<a class="skip" href="#main">Skip to content</a>
        \\<header class="nav">
        \\  <div class="nav-inner">
        \\    <a class="brand" href="/">Zynk<span class="ver">0.1.0</span></a>
        \\    <nav class="nav-links">
        \\      <a href="/docs">Docs</a>
        \\      <a href="/blog">Blog</a>
        \\      <a href="/about">About</a>
        \\    </nav>
        \\  </div>
        \\</header>
        \\<main id="main">
        \\  <div class="wrap">
        \\    <section class="hero">
        \\      <h1>A web framework for Zig.</h1>
        \\      <p class="lede">Zynk gives you routing, middleware and server-rendered HTML on top of the Zig standard library. One static binary, no third-party dependencies.</p>
        \\      <div class="actions">
        \\        <a class="btn" href="/docs">Read the docs</a>
        \\        <a class="link-arrow" href="#live">Live routes →</a>
        \\      </div>
        \\    </section>
        \\
        \\    <section class="section">
        \\      <div class="code">
        \\        <div class="bar">src/main.zig</div>
        \\<pre><code><span class="tk-k">const</span> zynk = @import(<span class="tk-s">"zynk"</span>);
        \\
        \\<span class="tk-k">pub fn</span> main() !<span class="tk-t">void</span> {
        \\    <span class="tk-k">var</span> app = <span class="tk-k">try</span> zynk.App.init(allocator);
        \\    <span class="tk-k">defer</span> app.deinit();
        \\
        \\    <span class="tk-k">try</span> app.get(<span class="tk-s">"/"</span>, index);
        \\    <span class="tk-k">try</span> app.listen(<span class="tk-n">3000</span>);
        \\}</code></pre>
        \\      </div>
        \\    </section>
        \\
        \\    <section class="section" id="features">
        \\      <div class="section-head">
        \\        <p class="eyebrow">Overview</p>
        \\        <h2>What's in the box</h2>
        \\      </div>
        \\      <div class="items">
        \\        <div class="item">
        \\          <h3>Router</h3>
        \\          <p>A radix tree matches static, parameterised and grouped routes in one pass. Segments are read with <code>ctx.param</code> and <code>ctx.query</code>.</p>
        \\        </div>
        \\        <div class="item">
        \\          <h3>Middleware</h3>
        \\          <p>Logger, CORS, compression, rate limiting, metrics, CSRF, recovery and static files, composed with <code>app.use</code>.</p>
        \\        </div>
        \\        <div class="item">
        \\          <h3>Templates</h3>
        \\          <p>Server-rendered HTML with variables, conditionals, loops, includes and blocks. Files are read and cached at runtime.</p>
        \\        </div>
        \\        <div class="item">
        \\          <h3>JSON and forms</h3>
        \\          <p><code>ctx.json</code> writes a response; <code>ctx.jsonBody</code> and <code>ctx.formBody</code> parse what came in.</p>
        \\        </div>
        \\        <div class="item">
        \\          <h3>WebSockets</h3>
        \\          <p>Upgrade a route and exchange messages from the same process, on the same port.</p>
        \\        </div>
        \\        <div class="item">
        \\          <h3>Auth and data</h3>
        \\          <p>JWT signing with <code>requireAuth</code> guards, plus a SQL query builder.</p>
        \\        </div>
        \\      </div>
        \\    </section>
        \\
        \\    <section class="section" id="modules">
        \\      <div class="section-head">
        \\        <p class="eyebrow">Modules</p>
        \\        <h2>Exported from one import</h2>
        \\      </div>
        \\      <ul class="mods">
        \\        <li><b>zynk.App</b><span>routes, groups, listen</span></li>
        \\        <li><b>zynk.Context</b><span>params, query, bodies</span></li>
        \\        <li><b>zynk.Router</b><span>radix tree</span></li>
        \\        <li><b>zynk.Template</b><span>SSR engine</span></li>
        \\        <li><b>zynk.logger</b><span>request log</span></li>
        \\        <li><b>zynk.cors</b><span>cross-origin</span></li>
        \\        <li><b>zynk.compression</b><span>gzip</span></li>
        \\        <li><b>zynk.rateLimit</b><span>per-client limits</span></li>
        \\        <li><b>zynk.metrics</b><span>counters</span></li>
        \\        <li><b>zynk.csrf</b><span>token checks</span></li>
        \\        <li><b>zynk.recovery</b><span>panic handler</span></li>
        \\        <li><b>zynk.staticFile</b><span>file serving</span></li>
        \\        <li><b>zynk.JWT</b><span>tokens, requireAuth</span></li>
        \\        <li><b>zynk.Database</b><span>query builder</span></li>
        \\        <li><b>zynk.WebSocket</b><span>realtime</span></li>
        \\        <li><b>zynk.cli</b><span>toolkit</span></li>
        \\      </ul>
        \\    </section>
        \\
        \\    <section class="section" id="quickstart">
        \\      <div class="section-head">
        \\        <p class="eyebrow">Quickstart</p>
        \\        <h2>Run the example</h2>
        \\      </div>
        \\      <div class="steps">
        \\        <div class="step">
        \\          <span class="n">01</span>
        \\          <div>
        \\            <h3>Build and serve</h3>
        \\            <p>From the repository root, with Zig 0.17 installed.</p>
        \\            <div class="terminal"><span class="p">$</span> zig build run<br><span class="c">Listening on http://0.0.0.0:3000</span></div>
        \\          </div>
        \\        </div>
        \\        <div class="step">
        \\          <span class="n">02</span>
        \\          <div>
        \\            <h3>Add a route</h3>
        \\            <p>A handler writes into the response through the context.</p>
        \\            <div class="code"><div class="bar">src/main.zig</div><pre><code><span class="tk-k">try</span> app.get(<span class="tk-s">"/hello/:name"</span>, hello);
        \\
        \\<span class="tk-k">fn</span> hello(ctx: *zynk.Context) !<span class="tk-t">void</span> {
        \\    <span class="tk-k">const</span> name = ctx.param(<span class="tk-s">"name"</span>) <span class="tk-k">orelse</span> <span class="tk-s">"world"</span>;
        \\    <span class="tk-k">try</span> ctx.html(<span class="tk-s">"&lt;h1&gt;Hello&lt;/h1&gt;"</span>);
        \\}</code></pre></div>
        \\          </div>
        \\        </div>
        \\        <div class="step">
        \\          <span class="n">03</span>
        \\          <div>
        \\            <h3>Run the tests</h3>
        \\            <p>Unit and router tests share the same build file.</p>
        \\            <div class="terminal"><span class="p">$</span> zig build test</div>
        \\          </div>
        \\        </div>
        \\      </div>
        \\    </section>
        \\
        \\    <section class="section" id="live">
        \\      <div class="section-head">
        \\        <p class="eyebrow">Example</p>
        \\        <h2>Live routes</h2>
        \\        <p>This site is served by the example app in <code>zynk/example</code>.</p>
        \\      </div>
        \\      <div class="rows">
        \\        <a href="/hello/Zynk"><span class="m">GET</span><span class="path">/hello/:name</span><span class="note">path parameter</span></a>
        \\        <a href="/api/json"><span class="m">GET</span><span class="path">/api/json</span><span class="note">JSON</span></a>
        \\        <a href="/api/users/42"><span class="m">GET</span><span class="path">/api/users/:id</span><span class="note">JSON</span></a>
        \\        <a href="/api/v1/status"><span class="m">GET</span><span class="path">/api/v1/status</span><span class="note">route group</span></a>
        \\        <a href="/api/v1/echo/hello"><span class="m">GET</span><span class="path">/api/v1/echo/:msg</span><span class="note">route group</span></a>
        \\        <a href="/blog"><span class="m">GET</span><span class="path">/blog</span><span class="note">rendered HTML</span></a>
        \\      </div>
        \\    </section>
        \\
        \\    <section class="section">
        \\      <div class="section-head">
        \\        <p class="eyebrow">Documentation</p>
        \\        <h2>Install, route, render</h2>
        \\        <p>The guide covers module setup, routing, middleware, the context API, templates and JSON handlers.</p>
        \\      </div>
        \\      <a class="link-arrow" href="/docs">Read the docs →</a>
        \\    </section>
        \\  </div>
        \\</main>
        \\<footer class="footer">
        \\  <div class="footer-inner">
        \\    <a class="brand" href="/">Zynk<span class="ver">0.1.0</span></a>
        \\    <span>Zig 0.17</span>
        \\    <nav class="links">
        \\      <a href="/docs">Docs</a>
        \\      <a href="/blog">Blog</a>
        \\      <a href="/about">About</a>
        \\      <a href="/api/json">API</a>
        \\    </nav>
        \\  </div>
        \\</footer>
        \\</body>
        \\</html>
    );
}

// ---------------------------------------------------------------------------
// Docs
// ---------------------------------------------------------------------------

fn docs(ctx: *zynk.Context) !void {
    try ctx.html(
        \\<!DOCTYPE html>
        \\<html lang="en">
        \\<head>
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width,initial-scale=1">
        \\<title>Docs — Zynk</title>
        \\<meta name="description" content="Zynk documentation: module setup, routing, middleware, the context API, templates and JSON handlers.">
        \\<link rel="icon" href="/favicon.svg" type="image/svg+xml">
        \\<link rel="stylesheet" href="/style.css">
        \\<script src="/app.js" defer></script>
        \\</head>
        \\<body>
        \\<a class="skip" href="#main">Skip to content</a>
        \\<header class="nav">
        \\  <div class="nav-inner">
        \\    <a class="brand" href="/">Zynk<span class="ver">0.1.0</span></a>
        \\    <nav class="nav-links">
        \\      <a href="/docs" aria-current="page">Docs</a>
        \\      <a href="/blog">Blog</a>
        \\      <a href="/about">About</a>
        \\    </nav>
        \\  </div>
        \\</header>
        \\<main id="main">
        \\  <div class="wrap docs">
        \\    <aside class="docs-side">
        \\      <p class="label">Guide</p>
        \\      <ul>
        \\        <li><a href="#install">Installation</a></li>
        \\        <li><a href="#app">App</a></li>
        \\        <li><a href="#routing">Routing</a></li>
        \\        <li><a href="#params">Parameters</a></li>
        \\        <li><a href="#groups">Groups</a></li>
        \\        <li><a href="#middleware">Middleware</a></li>
        \\        <li><a href="#context">Context</a></li>
        \\        <li><a href="#templates">Templates</a></li>
        \\        <li><a href="#json">JSON and forms</a></li>
        \\        <li><a href="#more">Auth, data, realtime</a></li>
        \\        <li><a href="#errors">Errors and 404s</a></li>
        \\        <li><a href="#ops">Operations</a></li>
        \\        <li><a href="#run">Build and run</a></li>
        \\      </ul>
        \\    </aside>
        \\    <div class="prose">
        \\      <div class="page-head">
        \\        <p class="eyebrow">Documentation</p>
        \\        <h1>Build a web app in Zig</h1>
        \\        <p class="lede">Zynk adds routing, middleware and rendering to the Zig standard library. This guide covers the API you use day to day.</p>
        \\      </div>
        \\
        \\      <h2 id="install">Installation</h2>
        \\      <p>Zynk targets Zig 0.17 and has no third-party dependencies. Add it as a module in your <code>build.zig</code>, pointing at <code>zynk/src/zynk.zig</code>:</p>
        \\      <div class="code"><div class="bar">build.zig</div>
        \\<pre><code><span class="tk-k">const</span> zynk_mod = b.createModule(.{ .root_source_file = b.path(<span class="tk-s">"zynk/src/zynk.zig"</span>) });
        \\
        \\<span class="tk-k">const</span> exe = b.addExecutable(.{
        \\    .name = <span class="tk-s">"my-app"</span>,
        \\    .root_module = b.createModule(.{
        \\        .root_source_file = b.path(<span class="tk-s">"src/main.zig"</span>),
        \\        .imports = &amp;.{.{ .name = <span class="tk-s">"zynk"</span>, .module = zynk_mod }},
        \\    }),
        \\});</code></pre></div>
        \\
        \\      <h2 id="app">App</h2>
        \\      <p>Create an <code>App</code> with an allocator, register routes, then call <code>listen</code>. <code>listenOn</code> takes an explicit host.</p>
        \\      <div class="code"><div class="bar">src/main.zig</div>
        \\<pre><code><span class="tk-k">pub fn</span> main() !<span class="tk-t">void</span> {
        \\    <span class="tk-k">var</span> app = <span class="tk-k">try</span> zynk.App.init(std.heap.page_allocator);
        \\    <span class="tk-k">defer</span> app.deinit();
        \\
        \\    <span class="tk-k">try</span> app.get(<span class="tk-s">"/"</span>, index);
        \\    <span class="tk-k">try</span> app.listen(<span class="tk-n">3000</span>);
        \\}</code></pre></div>
        \\
        \\      <h2 id="routing">Routing</h2>
        \\      <p>Routes live in a radix tree and are matched in a single pass. Each method has a shorthand: <code>get</code>, <code>post</code>, <code>put</code>, <code>patch</code>, <code>delete</code>.</p>
        \\      <div class="code"><div class="bar">routes</div>
        \\<pre><code><span class="tk-k">try</span> app.get(<span class="tk-s">"/"</span>, index);
        \\<span class="tk-k">try</span> app.post(<span class="tk-s">"/api/users"</span>, createUser);
        \\<span class="tk-k">try</span> app.delete(<span class="tk-s">"/api/users/:id"</span>, deleteUser);</code></pre></div>
        \\
        \\      <h2 id="params">Parameters</h2>
        \\      <p>Segments prefixed with <code>:</code> become parameters. Read them with <code>ctx.param</code>, and query strings with <code>ctx.query</code>.</p>
        \\      <div class="code"><div class="bar">handler</div>
        \\<pre><code><span class="tk-k">fn</span> hello(ctx: *zynk.Context) !<span class="tk-t">void</span> {
        \\    <span class="tk-k">const</span> name = ctx.param(<span class="tk-s">"name"</span>) <span class="tk-k">orelse</span> <span class="tk-s">"world"</span>;
        \\    <span class="tk-k">const</span> polite = ctx.query(<span class="tk-s">"polite"</span>) != <span class="tk-k">null</span>;
        \\    <span class="tk-k">try</span> ctx.html(<span class="tk-s">"&lt;h1&gt;Hello&lt;/h1&gt;"</span>);
        \\}</code></pre></div>
        \\
        \\      <h2 id="groups">Groups</h2>
        \\      <p>A group prefixes every route registered on it.</p>
        \\      <div class="code"><div class="bar">routes</div>
        \\<pre><code><span class="tk-k">var</span> api = app.group(<span class="tk-s">"/api/v1"</span>);
        \\<span class="tk-k">try</span> api.get(<span class="tk-s">"/status"</span>, status);
        \\<span class="tk-k">try</span> api.get(<span class="tk-s">"/echo/:msg"</span>, echo);</code></pre></div>
        \\
        \\      <h2 id="middleware">Middleware</h2>
        \\      <p>Middleware wraps the request and can run work before or after the handler. Register it once with <code>app.use</code>.</p>
        \\      <div class="code"><div class="bar">src/main.zig</div>
        \\<pre><code><span class="tk-k">try</span> app.use(zynk.logger); <span class="tk-c">// stateless</span>
        \\<span class="tk-k">try</span> app.use(<span class="tk-k">try</span> zynk.cors.init(allocator, .{}));
        \\<span class="tk-k">try</span> app.use(<span class="tk-k">try</span> zynk.recovery.init(allocator, .{}));   <span class="tk-c">// catch panics</span>
        \\<span class="tk-k">try</span> app.use(<span class="tk-k">try</span> zynk.compression.init(allocator, .{})); <span class="tk-c">// gzip</span>
        \\<span class="tk-k">try</span> app.use(metrics.middleware()); <span class="tk-c">// counters</span></code></pre></div>
        \\      <p>Stateful middleware is an instance: its config, buckets or counters live in a struct created with
        \\      your allocator, and the app frees it in <code>deinit</code>. Two apps in one process never share limits or counters.</p>
        \\      <p>Also available: <code>zynk.rateLimit</code>, <code>zynk.csrf</code> and <code>zynk.staticFile</code>, each with the same <code>init</code> shape.</p>
        \\
        \\      <h3>Per-route middleware</h3>
        \\      <p>Routes can carry their own middleware, which runs after the app-wide ones:</p>
        \\      <div class="code"><div class="bar">src/main.zig</div>
        \\<pre><code><span class="tk-k">const</span> guard = <span class="tk-k">try</span> zynk.auth.require(allocator, .{ .secret = secret });
        \\<span class="tk-k">try</span> app.getWith(&amp;.{guard}, <span class="tk-s">"/admin"</span>, adminDashboard);</code></pre></div>
        \\
        \\      <h2 id="context">Context</h2>
        \\      <p>Every handler receives a <code>*zynk.Context</code> holding the request, the response and an allocator that is reset per request.</p>
        \\      <ul>
        \\        <li><code>ctx.text</code>, <code>ctx.html</code>, <code>ctx.json</code> — response bodies</li>
        \\        <li><code>ctx.status</code>, <code>ctx.redirect</code>, <code>ctx.response.setHeader</code> — status and headers</li>
        \\        <li><code>ctx.param</code>, <code>ctx.query</code>, <code>ctx.header</code> — request data</li>
        \\        <li><code>ctx.jsonBody</code>, <code>ctx.formBody</code> — parsed bodies</li>
        \\        <li><code>ctx.sendFile</code> — a file with a guessed content type</li>
        \\      </ul>
        \\
        \\      <h2 id="templates">Templates</h2>
        \\      <p>The template engine reads files from a directory and caches them. It supports variables, <code>{% if %}</code>, <code>{% for %}</code>, <code>{% include %}</code> and <code>{% block %}</code>.</p>
        \\      <div class="code"><div class="bar">views/index.html</div>
        \\<pre><code>&lt;h1&gt;Hello {name}&lt;/h1&gt;
        \\{% if admin %}
        \\  &lt;p&gt;Welcome back&lt;/p&gt;
        \\{% endif %}</code></pre></div>
        \\      <p>Values are HTML-escaped by default; add <code>|raw</code> inside the braces to insert markup. Handlers can pass
        \\      data to a template with <code>renderVars</code>, or one value at a time with <code>ctx.setLocal</code>.</p>
        \\      <div class="note">Rendering happens per request, so values are also read from the params and query string of the current context.</div>
        \\
        \\      <h2 id="json">JSON and forms</h2>
        \\      <p>Responses use the std JSON writer; request bodies go through <code>std.json.parseFromSlice</code>.</p>
        \\      <div class="code"><div class="bar">handler</div>
        \\<pre><code><span class="tk-k">fn</span> status(ctx: *zynk.Context) !<span class="tk-t">void</span> {
        \\    <span class="tk-k">try</span> ctx.json(.{ .status = <span class="tk-s">"ok"</span>, .service = <span class="tk-s">"api-v1"</span> });
        \\}
        \\
        \\<span class="tk-k">const</span> Payload = <span class="tk-k">struct</span> { name: []<span class="tk-k">const</span> u8 };
        \\<span class="tk-k">const</span> body = <span class="tk-k">try</span> ctx.jsonBody(Payload);</code></pre></div>
        \\
        \\      <h2 id="more">Auth, data, realtime</h2>
        \\      <p>Alongside routing, the framework exports a few larger modules:</p>
        \\      <ul>
        \\        <li><code>zynk.JWT</code> for signing and verifying, <code>try zynk.auth.require(allocator, .{ .secret = keys })</code>
        \\          to guard routes; verified claims land in <code>ctx.auth_subject</code></li>
        \\        <li><code>zynk.Database</code> and <code>zynk.QueryBuilder</code> — build SQL queries</li>
        \\        <li><code>zynk.WebSocket</code> — upgrade a route and exchange messages</li>
        \\        <li><code>zynk.cli</code> — scaffold, run and generate project code</li>
        \\      </ul>
        \\
        \\      <h2 id="errors">Errors and 404s</h2>
        \\      <p>Handlers that return an error produce a 500 response. Both the error page and the not-found page
        \\      are replaceable with plain handlers:</p>
        \\      <div class="code"><div class="bar">src/main.zig</div>
        \\<pre><code>app.notFound(notFoundPage);
        \\app.onError(errorPage);</code></pre></div>
        \\
        \\      <h2 id="ops">Operations</h2>
        \\      <p>The example app exposes a few endpoints for monitoring and crawlers:</p>
        \\      <ul>
        \\        <li><code>/health</code> — liveness check</li>
        \\        <li><code>/metrics</code> — Prometheus text exposition</li>
        \\        <li><code>/robots.txt</code> and <code>/sitemap.xml</code></li>
        \\      </ul>
        \\
        \\      <h2 id="run">Build and run</h2>
        \\      <p>From the repository root:</p>
        \\      <div class="terminal"><span class="p">$</span> zig build        <span class="c"># library and example</span><br><span class="p">$</span> zig build run    <span class="c"># serve the example on :3000</span><br><span class="p">$</span> zig build test   <span class="c"># unit tests</span></div>
        \\      <div class="note">Deployment is a single static binary: copy <code>zig-out/bin/zynk-example.exe</code> and run it.</div>
        \\    </div>
        \\  </div>
        \\</main>
        \\<footer class="footer">
        \\  <div class="footer-inner">
        \\    <a class="brand" href="/">Zynk</a>
        \\    <nav class="links">
        \\      <a href="/">Home</a>
        \\      <a href="/blog">Blog</a>
        \\      <a href="/about">About</a>
        \\    </nav>
        \\  </div>
        \\</footer>
        \\</body>
        \\</html>
    );
}

// ---------------------------------------------------------------------------
// Demo pages
// ---------------------------------------------------------------------------

fn hello(ctx: *zynk.Context) !void {
    const name = ctx.param("name") orelse "world";
    try ctx.html(
        try std.fmt.allocPrint(ctx.allocator,
            \\<!DOCTYPE html>
            \\<html lang="en">
            \\<head>
            \\<meta charset="utf-8">
            \\<meta name="viewport" content="width=device-width,initial-scale=1">
            \\<title>Hello, {s} — Zynk</title>
            \\<link rel="icon" href="/favicon.svg" type="image/svg+xml">
        \\<link rel="stylesheet" href="/style.css">
        \\<script src="/app.js" defer></script>
            \\</head>
            \\<body>
            \\<header class="nav"><div class="nav-inner">
            \\  <a class="brand" href="/">Zynk</a>
            \\  <nav class="nav-links"><a href="/docs">Docs</a><a href="/blog">Blog</a><a href="/about">About</a></nav>
            \\</div></header>
            \\<main id="main">
            \\  <div class="wrap page">
            \\    <div class="page-head">
            \\      <p class="eyebrow">Path parameter</p>
            \\      <h1>Hello, {s}</h1>
            \\      <p class="lede">The <code>:name</code> segment was matched by the router and read with <code>ctx.param</code>.</p>
            \\    </div>
            \\    <div class="code"><div class="bar">GET /hello/:name</div>
            \\<pre><code><span class="tk-k">const</span> name = ctx.param(<span class="tk-s">"name"</span>) <span class="tk-k">orelse</span> <span class="tk-s">"world"</span>;</code></pre></div>
            \\    <div class="actions">
            \\      <a class="link-arrow" href="/docs#params">Parameters in the docs →</a>
            \\      <a class="link-arrow" href="/">Back home</a>
            \\    </div>
            \\  </div>
            \\</main>
            \\</body>
            \\</html>
        , .{ name, name }),
    );
}

fn about(ctx: *zynk.Context) !void {
    try ctx.html(
        \\<!DOCTYPE html>
        \\<html lang="en">
        \\<head>
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width,initial-scale=1">
        \\<title>About — Zynk</title>
        \\<meta name="description" content="About Zynk, a web framework for the Zig programming language.">
        \\<link rel="icon" href="/favicon.svg" type="image/svg+xml">
        \\<link rel="stylesheet" href="/style.css">
        \\<script src="/app.js" defer></script>
        \\</head>
        \\<body>
        \\<header class="nav"><div class="nav-inner">
        \\  <a class="brand" href="/">Zynk<span class="ver">0.1.0</span></a>
        \\  <nav class="nav-links"><a href="/docs">Docs</a><a href="/blog">Blog</a><a href="/about" aria-current="page">About</a></nav>
        \\</div></header>
        \\<main id="main">
        \\  <div class="wrap page">
        \\    <div class="page-head">
        \\      <p class="eyebrow">About</p>
        \\      <h1>Zynk</h1>
        \\      <p class="lede">A web framework for Zig, built on the standard library alone.</p>
        \\    </div>
        \\    <div class="prose">
        \\      <p>Zynk collects the parts a web application needs — routing, a middleware chain, server-rendered HTML, JSON handling — into one small package. There is no transpiler, no package tree and no runtime to ship: the compiler produces a static binary.</p>
        \\      <h2>Design</h2>
        \\      <ul>
        \\        <li>No third-party dependencies; the standard library is the whole foundation.</li>
        \\        <li>Middleware is a function, a route is a function, a response is a call on the context.</li>
        \\        <li>Handlers are checked at compile time, so type errors appear before the app runs.</li>
        \\        <li>Auth, database queries, templates and WebSockets are included rather than bolted on.</li>
        \\      </ul>
        \\      <h2>How a request is handled</h2>
        \\      <p>A request enters the server loop, passes through the middleware chain, and reaches the router, which walks a radix tree to select a handler. The handler writes into the response buffer, and the server writes it back to the socket.</p>
        \\      <h2>Status</h2>
        \\      <p>Version 0.1.0. The router, middleware, templates and JSON handling are in use; the newer modules are still settling. The example application on this site is the reference implementation.</p>
        \\      <div class="actions">
        \\        <a class="link-arrow" href="/docs">Read the docs →</a>
        \\        <a class="link-arrow" href="/blog">Blog</a>
        \\      </div>
        \\    </div>
        \\  </div>
        \\</main>
        \\<footer class="footer"><div class="footer-inner">
        \\  <a class="brand" href="/">Zynk</a>
        \\  <nav class="links"><a href="/">Home</a><a href="/docs">Docs</a><a href="/blog">Blog</a></nav>
        \\</div></footer>
        \\</body>
        \\</html>
    );
}

fn blog(ctx: *zynk.Context) !void {
    var items: std.ArrayList(u8) = .empty;
    for (posts) |post| {
        const item = try std.fmt.allocPrint(ctx.arenaAllocator(),
            \\        <a class="post" href="/blog/{s}">
            \\          <h2>{s}</h2>
            \\          <p>{s}</p>
            \\          <span class="meta">{s}</span>
            \\        </a>
        , .{ post.id, post.title, post.lead, post.summary });
        try items.appendSlice(ctx.arenaAllocator(), item);
    }

    try ctx.html(
        try std.fmt.allocPrint(ctx.allocator,
            \\<!DOCTYPE html>
            \\<html lang="en">
            \\<head>
            \\<meta charset="utf-8">
            \\<meta name="viewport" content="width=device-width,initial-scale=1">
            \\<title>Blog — Zynk</title>
            \\<link rel="icon" href="/favicon.svg" type="image/svg+xml">
        \\<link rel="stylesheet" href="/style.css">
        \\<script src="/app.js" defer></script>
            \\</head>
            \\<body>
            \\<header class="nav"><div class="nav-inner">
            \\  <a class="brand" href="/">Zynk</a>
            \\  <nav class="nav-links"><a href="/docs">Docs</a><a href="/blog" aria-current="page">Blog</a><a href="/about">About</a></nav>
            \\</div></header>
            \\<main id="main">
            \\  <div class="wrap page">
            \\    <div class="page-head">
            \\      <p class="eyebrow">Blog</p>
            \\      <h1>Notes on the framework</h1>
            \\    </div>
            \\    <div class="posts">
            \\{s}
            \\    </div>
            \\  </div>
            \\</main>
            \\</body>
            \\</html>
        , .{items.items}),
    );
}

fn blogPost(ctx: *zynk.Context) !void {
    const id = ctx.param("id") orelse posts[0].id;
    const post = findPost(id) orelse return notFoundPage(ctx);
    const title = post.title;

    try ctx.html(
        try std.fmt.allocPrint(ctx.allocator,
            \\<!DOCTYPE html>
            \\<html lang="en">
            \\<head>
            \\<meta charset="utf-8">
            \\<meta name="viewport" content="width=device-width,initial-scale=1">
            \\<title>{s} — Zynk</title>
            \\<link rel="icon" href="/favicon.svg" type="image/svg+xml">
        \\<link rel="stylesheet" href="/style.css">
        \\<script src="/app.js" defer></script>
            \\</head>
            \\<body>
            \\<header class="nav"><div class="nav-inner">
            \\  <a class="brand" href="/">Zynk</a>
            \\  <nav class="nav-links"><a href="/docs">Docs</a><a href="/blog" aria-current="page">Blog</a><a href="/about">About</a></nav>
            \\</div></header>
            \\<main id="main">
            \\  <div class="wrap page">
            \\    <div class="page-head">
            \\      <p class="eyebrow">Post {s}</p>
            \\      <h1>{s}</h1>
            \\      <p class="lede">{s}</p>
            \\    </div>
            \\    <div class="prose">
            \\      <p>Zynk keeps the core small: a request is a struct, a handler fills a response, and the server loop does the rest. There is no hidden lifecycle to learn.</p>
            \\      <h2>One route</h2>
            \\      <p>Register a handler and return HTML from the context. The response buffer is owned by the server and reset after each request.</p>
            \\      <div class="code"><div class="bar">src/main.zig</div>
            \\<pre><code><span class="tk-k">try</span> app.get(<span class="tk-s">"/"</span>, index);
            \\
            \\<span class="tk-k">fn</span> index(ctx: *zynk.Context) !<span class="tk-t">void</span> {{
            \\    <span class="tk-k">try</span> ctx.html(<span class="tk-s">"&lt;h1&gt;Hello, Zynk&lt;/h1&gt;"</span>);
            \\}}</code></pre></div>
            \\      <h2>Then structure</h2>
            \\      <p>Middleware, route groups and templates are additive. Each is a single call, and none of them change how handlers are written.</p>
            \\    </div>
            \\    <div class="actions">
            \\      <a class="link-arrow" href="/blog">← All posts</a>
            \\      <a class="link-arrow" href="/docs">Docs</a>
            \\    </div>
            \\  </div>
            \\</main>
            \\</body>
            \\</html>
        , .{ title, id, title, post.lead }),
    );
}

// ---------------------------------------------------------------------------
// Static assets and operational routes
// ---------------------------------------------------------------------------

fn serveScript(ctx: *zynk.Context) !void {
    _ = try ctx.response.contentType("text/javascript; charset=utf-8");
    _ = try ctx.response.setHeader("cache-control", "public, max-age=300");
    try ctx.response.body.appendSlice(ctx.allocator,
        \\(function () {
        \\  var links = document.querySelectorAll('.docs-side a[href^="#"]');
        \\  if (links.length) {
        \\    var sections = Array.prototype.map.call(links, function (link) {
        \\      return document.getElementById(link.getAttribute('href').slice(1));
        \\    });
        \\    var mark = function () {
        \\      var current = -1;
        \\      for (var i = 0; i < sections.length; i++) {
        \\        if (sections[i] && sections[i].getBoundingClientRect().top <= 140) current = i;
        \\      }
        \\      links.forEach(function (link, i) {
        \\        link.classList.toggle('current', i === current);
        \\      });
        \\    };
        \\    document.addEventListener('scroll', mark, { passive: true });
        \\    mark();
        \\  }
        \\
        \\  document.querySelectorAll('.code').forEach(function (block) {
        \\    var bar = block.querySelector('.bar');
        \\    var code = block.querySelector('code');
        \\    if (!bar || !code || !navigator.clipboard) return;
        \\    var button = document.createElement('button');
        \\    button.className = 'copy';
        \\    button.type = 'button';
        \\    button.textContent = 'Copy';
        \\    button.addEventListener('click', function () {
        \\      navigator.clipboard.writeText(code.innerText).then(function () {
        \\        button.textContent = 'Copied';
        \\        window.setTimeout(function () { button.textContent = 'Copy'; }, 1500);
        \\      });
        \\    });
        \\    bar.appendChild(button);
        \\  });
        \\})();
        \\
    );
}

fn favicon(ctx: *zynk.Context) !void {
    _ = try ctx.response.contentType("image/svg+xml");
    _ = try ctx.response.setHeader("cache-control", "public, max-age=86400");
    try ctx.response.body.appendSlice(ctx.allocator,
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
        \\  <rect width="64" height="64" rx="14" fill="#16181c"/>
        \\  <path d="M20 19h24L26 45h18" fill="none" stroke="#fcfcfb" stroke-width="5"
        \\        stroke-linecap="round" stroke-linejoin="round"/>
        \\</svg>
        \\
    );
}

const og_image = @embedFile("og.jpg");

/// Social preview image, embedded so it does not depend on the working dir.
fn ogImage(ctx: *zynk.Context) !void {
    _ = try ctx.response.contentType("image/jpeg");
    _ = try ctx.response.setHeader("cache-control", "public, max-age=86400");
    try ctx.response.body.appendSlice(ctx.allocator, og_image);
}

fn robots(ctx: *zynk.Context) !void {
    _ = try ctx.response.contentType("text/plain; charset=utf-8");
    try ctx.response.body.appendSlice(ctx.allocator,
        \\User-agent: *
        \\Allow: /
        \\
        \\Sitemap: /sitemap.xml
        \\
    );
}

fn sitemap(ctx: *zynk.Context) !void {
    const host = ctx.header("host") orelse "localhost:3000";
    const arena = ctx.arenaAllocator();
    const paths = [_][]const u8{ "/", "/docs", "/about", "/blog", "/blog/1", "/blog/2" };

    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    try out.appendSlice(arena, "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n");
    for (paths) |path| {
        try out.appendSlice(arena, "  <url><loc>http://");
        try out.appendSlice(arena, host);
        try out.appendSlice(arena, path);
        try out.appendSlice(arena, "</loc></url>\n");
    }
    try out.appendSlice(arena, "</urlset>\n");

    _ = try ctx.response.contentType("application/xml; charset=utf-8");
    try ctx.response.body.appendSlice(ctx.allocator, out.items);
}

fn metricsPage(ctx: *zynk.Context) !void {
    _ = try ctx.response.contentType("text/plain; version=0.0.4; charset=utf-8");
    const body = try metrics_state.render(ctx.arenaAllocator());
    try ctx.response.body.appendSlice(ctx.allocator, body);
}

fn health(ctx: *zynk.Context) !void {
    try ctx.json(.{ .status = "ok" });
}

fn notFoundPage(ctx: *zynk.Context) !void {
    ctx.response.status_code = 404;
    try ctx.html(
        \\<!DOCTYPE html>
        \\<html lang="en">
        \\<head>
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width,initial-scale=1">
        \\<title>Page not found — Zynk</title>
        \\<meta name="robots" content="noindex">
        \\<link rel="icon" href="/favicon.svg" type="image/svg+xml">
        \\<link rel="stylesheet" href="/style.css">
        \\<script src="/app.js" defer></script>
        \\</head>
        \\<body>
        \\<header class="nav"><div class="nav-inner">
        \\  <a class="brand" href="/">Zynk</a>
        \\  <nav class="nav-links"><a href="/docs">Docs</a><a href="/blog">Blog</a><a href="/about">About</a></nav>
        \\</div></header>
        \\<main id="main">
        \\  <div class="wrap page">
        \\    <div class="page-head">
        \\      <p class="eyebrow">404</p>
        \\      <h1>Page not found</h1>
        \\      <p class="lede">That URL does not match any route registered in the example app.</p>
        \\    </div>
        \\    <div class="rows">
        \\      <a href="/"><span class="m">GET</span><span class="path">/</span><span class="note">home</span></a>
        \\      <a href="/docs"><span class="m">GET</span><span class="path">/docs</span><span class="note">documentation</span></a>
        \\    </div>
        \\    <div class="actions">
        \\      <a class="link-arrow" href="/">Back home →</a>
        \\    </div>
        \\  </div>
        \\</main>
        \\</body>
        \\</html>
    );
}

// ---------------------------------------------------------------------------
// JSON API
// ---------------------------------------------------------------------------

fn apiJson(ctx: *zynk.Context) !void {
    try ctx.json(.{
        .app = "Zynk",
        .version = "0.1.0",
    });
}

fn apiUser(ctx: *zynk.Context) !void {
    const id = ctx.param("id") orelse "0";
    try ctx.json(.{
        .id = id,
        .name = try std.fmt.allocPrint(ctx.allocator, "User {s}", .{id}),
    });
}

fn status(ctx: *zynk.Context) !void {
    const snapshot = metrics_state.snapshot();
    try ctx.json(.{
        .status = "ok",
        .service = "zynk",
        .version = version,
        .uptime_seconds = snapshot.uptime_sec,
        .requests = snapshot.request_count,
        .active_requests = snapshot.active_requests,
    });
}

fn echo(ctx: *zynk.Context) !void {
    const msg = ctx.param("msg") orelse "nothing";
    try ctx.json(.{ .echo = msg });
}
