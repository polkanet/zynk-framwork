const std = @import("std");
const zynk = @import("zynk");

const version = "0.1.0";
const default_port: u16 = 3000;

/// The app's own metrics instance; handlers read it for /metrics and /status.
var metrics_state: zynk.metrics.Metrics = .{};

/// Template engine shared by every HTML route.
var templates: zynk.Template.Engine = undefined;

var style_path: []const u8 = undefined;
var script_path: []const u8 = undefined;
var favicon_path: []const u8 = undefined;
var robots_path: []const u8 = undefined;
var og_path: []const u8 = undefined;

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

    // Views and assets live next to the example, so running the binary from
    // the repository root or from `zynk/` both work.
    const example_root = try findExampleRoot(allocator);
    const views_dir = try std.fs.path.join(allocator, &.{ example_root, "views" });
    const public_dir = try std.fs.path.join(allocator, &.{ example_root, "public" });

    templates = zynk.Template.init(allocator, views_dir);
    defer templates.deinit();

    style_path = try std.fs.path.join(allocator, &.{ public_dir, "style.css" });
    script_path = try std.fs.path.join(allocator, &.{ public_dir, "app.js" });
    favicon_path = try std.fs.path.join(allocator, &.{ public_dir, "favicon.svg" });
    robots_path = try std.fs.path.join(allocator, &.{ public_dir, "robots.txt" });
    og_path = try std.fs.path.join(allocator, &.{ public_dir, "og.jpg" });

    var app = try zynk.App.initWith(allocator, .{
        .host = "0.0.0.0",
        .port = port,
        .name = "Zynk",
    });
    defer app.deinit();

    metrics_state = zynk.metrics.Metrics.init();

    // The scheduler allocates from its own thread-safe allocator and is stopped
    // before the app is torn down.
    var scheduler = zynk.Scheduler.init(std.heap.smp_allocator, .{});
    defer scheduler.deinit();
    try scheduler.every("metrics", 5 * 60 * 1000, logMetrics);
    try scheduler.after("ready", 1_000, logReady);
    try scheduler.start();

    try app.use(zynk.logger);
    try app.use(try zynk.cors.init(allocator, .{}));
    try app.use(cacheControl);
    try app.use(try zynk.compression.init(allocator, .{ .min_size = 512 }));
    try app.use(metrics_state.middleware());

    app.notFound(notFoundPage);

    try app.getNamed("home", "/", index);
    try app.get("/style.css", serveStyle);
    try app.get("/app.js", serveScript);
    try app.get("/favicon.svg", favicon);
    try app.get("/og.jpg", ogImage);
    try app.get("/robots.txt", robots);
    try app.get("/sitemap.xml", sitemap);
    try app.get("/metrics", metricsPage);
    try app.get("/health", health);
    try app.getNamed("docs", "/docs", docs);
    try app.getNamed("hello", "/hello/:name", hello);
    try app.get("/api/json", apiJson);
    try app.get("/api/users/:id", apiUser);
    try app.getNamed("about", "/about", about);
    try app.getNamed("blog", "/blog", blog);
    try app.getNamed("blog-post", "/blog/:id", blogPost);

    var api = app.group("/api/v1");
    try api.get("/status", status);
    try api.get("/echo/:msg", echo);

    std.debug.print("Starting example on http://localhost:{d}\n", .{port});
    try app.listenWithConfig();
}

/// The example can be built from the repository root (`zynk/example`) or from
/// `zynk/` (`example`); detect which one the process is running from.
fn findExampleRoot(allocator: std.mem.Allocator) ![]const u8 {
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const candidates = [_][]const u8{ "zynk/example", "example" };
    for (candidates) |candidate| {
        const probe = try std.fs.path.join(allocator, &.{ candidate, "views", "index.html" });
        defer allocator.free(probe);
        if (std.Io.Dir.cwd().statFile(io, probe, .{})) |_| {
            return std.fs.path.resolveAlloc(allocator, &.{candidate});
        } else |_| {}
    }

    return error.ExampleRootNotFound;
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
// HTML pages
// ---------------------------------------------------------------------------

fn index(ctx: *zynk.Context) !void {
    try templates.renderVars(ctx, "index.html", &.{
        .{ .name = "page_title", .value = "Zynk — a web framework for Zig" },
        .{ .name = "description", .value = "Zynk is a web framework for the Zig programming language: routing, middleware and server-rendered HTML on top of the standard library." },
        .{ .name = "og_description", .value = "Routing, middleware and server-rendered HTML on top of the Zig standard library. One static binary, no dependencies." },
        .{ .name = "show_version", .value = "true" },
    });
}

fn docs(ctx: *zynk.Context) !void {
    try templates.renderVars(ctx, "docs.html", &.{
        .{ .name = "page_title", .value = "Docs — Zynk" },
        .{ .name = "description", .value = "Zynk documentation: module setup, routing, middleware, the context API, templates and JSON handlers." },
        .{ .name = "docs_current", .value = "true" },
    });
}

fn hello(ctx: *zynk.Context) !void {
    const name = ctx.param("name") orelse "world";
    const page_title = try std.fmt.allocPrint(ctx.arenaAllocator(), "Hello, {s} — Zynk", .{name});
    try templates.renderVars(ctx, "hello.html", &.{
        .{ .name = "name", .value = name },
        .{ .name = "page_title", .value = page_title },
    });
}

fn about(ctx: *zynk.Context) !void {
    try templates.renderVars(ctx, "about.html", &.{
        .{ .name = "page_title", .value = "About — Zynk" },
        .{ .name = "description", .value = "About Zynk, a web framework for the Zig programming language." },
        .{ .name = "about_current", .value = "true" },
    });
}

fn blog(ctx: *zynk.Context) !void {
    try templates.renderVars(ctx, "blog.html", &.{
        .{ .name = "page_title", .value = "Blog — Zynk" },
        .{ .name = "blog_current", .value = "true" },
    });
}

fn blogPost(ctx: *zynk.Context) !void {
    const id = ctx.param("id") orelse posts[0].id;
    const post = findPost(id) orelse return notFoundPage(ctx);
    const page_title = try std.fmt.allocPrint(ctx.arenaAllocator(), "{s} — Zynk", .{post.title});

    try templates.renderVars(ctx, "blog-post.html", &.{
        .{ .name = "page_title", .value = page_title },
        .{ .name = "post_id", .value = id },
        .{ .name = "title", .value = post.title },
        .{ .name = "lead", .value = post.lead },
        .{ .name = "blog_current", .value = "true" },
    });
}

fn notFoundPage(ctx: *zynk.Context) !void {
    ctx.response.status_code = 404;
    try templates.renderVars(ctx, "not-found.html", &.{
        .{ .name = "page_title", .value = "Page not found — Zynk" },
        .{ .name = "noindex", .value = "true" },
    });
}

// ---------------------------------------------------------------------------
// Static assets and operational routes
// ---------------------------------------------------------------------------

fn serveStyle(ctx: *zynk.Context) !void {
    _ = try ctx.response.setHeader("cache-control", "public, max-age=300");
    try ctx.sendFile(style_path);
}

fn serveScript(ctx: *zynk.Context) !void {
    _ = try ctx.response.setHeader("cache-control", "public, max-age=300");
    try ctx.sendFile(script_path);
}

fn favicon(ctx: *zynk.Context) !void {
    _ = try ctx.response.setHeader("cache-control", "public, max-age=86400");
    try ctx.sendFile(favicon_path);
}

fn ogImage(ctx: *zynk.Context) !void {
    _ = try ctx.response.setHeader("cache-control", "public, max-age=86400");
    try ctx.sendFile(og_path);
}

fn robots(ctx: *zynk.Context) !void {
    try ctx.sendFile(robots_path);
}

fn sitemap(ctx: *zynk.Context) !void {
    const host = ctx.header("host") orelse "localhost:3000";
    const arena = ctx.arenaAllocator();

    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    try out.appendSlice(arena, "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n");

    const pages = [_][]const u8{ "home", "docs", "about", "blog" };
    for (pages) |name| {
        try appendSitemapUrl(&out, arena, host, try ctx.url(name, &.{}));
    }

    const post_ids = [_][]const u8{ "1", "2" };
    for (post_ids) |id| {
        const path = try ctx.url("blog-post", &.{.{ .name = "id", .value = id }});
        try appendSitemapUrl(&out, arena, host, path);
    }

    try out.appendSlice(arena, "</urlset>\n");

    _ = try ctx.response.contentType("application/xml; charset=utf-8");
    try ctx.response.body.appendSlice(ctx.allocator, out.items);
}

fn logReady(ctx: *zynk.JobContext) !void {
    std.debug.print("Background job '{s}' fired\n", .{ctx.name});
}

fn logMetrics(_: *zynk.JobContext) !void {
    const snapshot = metrics_state.snapshot();
    std.debug.print(
        "uptime: {d}s, requests: {d}, active: {d}\n",
        .{ snapshot.uptime_sec, snapshot.request_count, snapshot.active_requests },
    );
}

fn appendSitemapUrl(out: *std.ArrayList(u8), allocator: std.mem.Allocator, host: []const u8, path: []const u8) !void {
    try out.appendSlice(allocator, "  <url><loc>http://");
    try out.appendSlice(allocator, host);
    try out.appendSlice(allocator, path);
    try out.appendSlice(allocator, "</loc></url>\n");
}

fn metricsPage(ctx: *zynk.Context) !void {
    _ = try ctx.response.contentType("text/plain; version=0.0.4; charset=utf-8");
    const body = try metrics_state.render(ctx.arenaAllocator());
    try ctx.response.body.appendSlice(ctx.allocator, body);
}

fn health(ctx: *zynk.Context) !void {
    try ctx.json(.{ .status = "ok" });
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
