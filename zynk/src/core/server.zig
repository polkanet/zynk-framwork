const std = @import("std");
const Io = std.Io;
const net = Io.net;
const http = std.http;

const context = @import("context.zig");
const router_mod = @import("../router/router.zig");
const websocket_module = @import("../realtime/websocket.zig");

const Context = context.Context;
const Response = context.Response;
const Method = context.Method;
const Handler = context.Handler;
const Middleware = context.Middleware;
const Router = router_mod.Router;

pub const ServerConfig = struct {
    host: []const u8 = "0.0.0.0",
    port: u16 = 3000,
    /// Largest request body accepted, in bytes.
    max_body_size: usize = 10 * 1024 * 1024,
    /// Upper bound on simultaneous connections; the accept loop waits here.
    max_connections: usize = 512,
    reuse_port: bool = true,
};

pub const Server = struct {
    allocator: std.mem.Allocator,
    config: ServerConfig,
    router: *Router,
    running: std.atomic.Value(bool) = .init(false),
    middlewares: std.ArrayList(Middleware),
    not_found: ?Handler = null,
    error_handler: ?Handler = null,
    slots: Io.Semaphore = .{ .permits = 512 },
    listener: ?net.Server = null,
    listener_io: ?Io = null,
    listener_closed: std.atomic.Value(bool) = .init(false),

    pub fn init(allocator: std.mem.Allocator, router: *Router) Server {
        return .{
            .allocator = allocator,
            .config = .{},
            .router = router,
            .middlewares = .empty,
        };
    }

    pub fn deinit(self: *Server) void {
        self.middlewares.deinit(self.allocator);
    }

    pub fn use(self: *Server, mw: Middleware) !void {
        try self.middlewares.append(self.allocator, mw);
    }

    pub fn listen(self: *Server, port: u16) !void {
        self.config.port = port;
        try self.start();
    }

    pub fn listenOn(self: *Server, host: []const u8, port: u16) !void {
        self.config.host = host;
        self.config.port = port;
        try self.start();
    }

    fn start(self: *Server) !void {
        self.running.store(true, .release);
        self.slots.permits = self.config.max_connections;

        var threaded = Io.Threaded.init(
            self.allocator,
            .{
                .stack_size = std.Thread.SpawnConfig.default_stack_size,
                .async_limit = null,
                .concurrent_limit = .unlimited,
            },
        );
        defer threaded.deinit();
        const io = threaded.io();

        const address = try net.IpAddress.resolve(io, self.config.host, self.config.port);
        var tcp_server = try net.IpAddress.listen(&address, io, .{
            .reuse_address = self.config.reuse_port,
        });
        self.listener = tcp_server;
        self.listener_io = io;
        self.listener_closed.store(false, .release);
        defer {
            self.listener = null;
            self.listener_io = null;
            if (!self.listener_closed.swap(true, .acq_rel)) tcp_server.deinit(io);
        }

        printBanner(self.config);
        while (self.running.load(.acquire)) {
            const stream = tcp_server.accept(io) catch |err| {
                if (!self.running.load(.acquire)) break;
                std.debug.print("Accept error: {}\n", .{err});
                continue;
            };

            // Backpressure: block here rather than spawning unbounded threads.
            self.slots.waitUncancelable(io);

            const thread = std.Thread.spawn(.{}, handleRequest, .{
                self, stream, self.allocator,
            }) catch |err| {
                std.debug.print("Spawn error: {}\n", .{err});
                stream.close(io);
                self.slots.post(io);
                continue;
            };
            thread.detach();
        }
    }

    fn printBanner(config: ServerConfig) void {
        std.debug.print(
            \\
            \\  ╔══════════════════════════════════════╗
            \\  ║         Zynk v0.1.0                  ║
            \\  ║  Compile fast. Serve faster.         ║
            \\  ╠══════════════════════════════════════╣
            \\  ║  Listening on http://{s}:{d}
            \\  ╚══════════════════════════════════════╝
            \\
            \\
        , .{ config.host, config.port });
    }

    fn runMiddlewareChain(ctx: *Context) anyerror!void {
        if (ctx.mw_index < ctx.mw_list.len) {
            const mw = ctx.mw_list[ctx.mw_index];
            ctx.mw_index += 1;
            try mw.run(ctx, runMiddlewareChain);
        } else if (ctx.mw_handler) |h| {
            try h(ctx);
        } else {
            ctx.response.status_code = 404;
            _ = try ctx.response.contentType("text/plain; charset=utf-8");
            try ctx.response.body.appendSlice(ctx.allocator, "Not Found");
        }
    }

    fn handleRequest(self: *Server, stream: net.Stream, allocator: std.mem.Allocator) void {
        var threaded = Io.Threaded.init(allocator, .{});
        defer threaded.deinit();
        const io = threaded.io();
        defer self.slots.post(io);

        var handed_off = false;
        defer if (!handed_off) stream.close(io);

        var recv_buf: [65536]u8 = @splat(0);
        var send_buf: [65536]u8 = @splat(0);

        var connection_reader = stream.reader(io, &recv_buf);
        var connection_writer = stream.writer(io, &send_buf);
        var http_server: http.Server = .init(&connection_reader.interface, &connection_writer.interface);

        while (true) {
            var request = http_server.receiveHead() catch |err| switch (err) {
                error.HttpConnectionClosing => return,
                else => {
                    std.debug.print("HTTP receive error: {}\n", .{err});
                    return;
                },
            };

            const method = Method.fromString(@tagName(request.head.method)) orelse .GET;
            // HEAD is served by the GET handler; the body is dropped below.
            const route_method = if (method == .HEAD) Method.GET else method;
            var path: []const u8 = request.head.target;

            var query = context.Query.init(allocator);
            defer freeStringMap(allocator, &query);

            if (std.mem.indexOfScalar(u8, path, '?')) |qpos| {
                const qs = path[qpos + 1 ..];
                path = path[0..qpos];
                var qit = std.mem.splitScalar(u8, qs, '&');
                while (qit.next()) |pair| {
                    if (pair.len == 0) continue;
                    const eq = std.mem.indexOfScalar(u8, pair, '=');
                    const raw_key = if (eq) |e| pair[0..e] else pair;
                    const raw_val = if (eq) |e| pair[e + 1 ..] else "";
                    const key = context.urlDecode(allocator, raw_key) catch continue;
                    const val = context.urlDecode(allocator, raw_val) catch continue;
                    query.put(key, val) catch {
                        allocator.free(key);
                        allocator.free(val);
                    };
                }
            }

            var headers = context.Headers.init(allocator);
            defer freeStringMap(allocator, &headers);
            var hit = request.iterateHeaders();
            while (hit.next()) |header| {
                const name = allocator.dupe(u8, header.name) catch continue;
                const value = allocator.dupe(u8, header.value) catch {
                    allocator.free(name);
                    continue;
                };
                headers.put(name, value) catch {
                    allocator.free(name);
                    allocator.free(value);
                };
            }

            var body_too_large = false;
            if (method.hasBody()) {
                if (headers.get("content-length")) |cl| {
                    const len = std.fmt.parseInt(usize, cl, 10) catch 0;
                    if (len > self.config.max_body_size) body_too_large = true;
                }
            }

            var body: []const u8 = "";
            if (method.hasBody() and !body_too_large) {
                var body_buf: [8192]u8 = undefined;
                const body_reader = request.readerExpectNone(&body_buf);
                body = body_reader.readAlloc(allocator, self.config.max_body_size) catch |err| blk: {
                    std.debug.print("Body read error: {}\n", .{err});
                    break :blk "";
                };
            }
            defer if (body.len > 0) allocator.free(body);

            var ctx = Context.init(allocator);
            defer ctx.deinit();
            defer ctx.locals.deinit();
            defer ctx.request.params.deinit();
            defer ctx.response.deinit();

            ctx.io = io;
            ctx.url_router = @ptrCast(self.router);
            ctx.url_generate = generateUrl;
            ctx.raw_request = @constCast(&request);
            ctx.request = .{
                .method = method,
                .path = path,
                .target = request.head.target,
                .version = "HTTP/1.1",
                .headers = headers,
                .query = query,
                .params = context.Params.init(allocator),
                .body = body,
                .allocator = allocator,
            };
            ctx.response = Response.init(allocator);

            var route_middlewares: []const Middleware = &.{};
            if (self.router.match(route_method, path)) |match| {
                ctx.request.params.deinit();
                ctx.request.params = match.params;
                ctx.mw_handler = match.handler;
                route_middlewares = match.middlewares;
            } else if (self.not_found) |handler| {
                ctx.mw_handler = handler;
            }

            var mw_list: std.ArrayList(Middleware) = .empty;
            defer mw_list.deinit(allocator);
            mw_list.appendSlice(allocator, self.middlewares.items) catch {};
            mw_list.appendSlice(allocator, route_middlewares) catch {};

            ctx.mw_list = mw_list.items;
            ctx.mw_index = 0;

            if (body_too_large) {
                ctx.response.status_code = 413;
                _ = ctx.response.contentType("text/plain; charset=utf-8") catch {};
                ctx.response.body.appendSlice(allocator, "Payload Too Large") catch {};
            } else {
                runMiddlewareChain(&ctx) catch |err| {
                    std.debug.print("Handler error {s} {s}: {}\n", .{ @tagName(method), path, err });
                    ctx.response.body.deinit(allocator);
                    ctx.response.body = .empty;
                    ctx.response.status_code = 500;
                    if (self.error_handler) |handler| {
                        handler(&ctx) catch {};
                    } else {
                        _ = ctx.response.contentType("text/plain; charset=utf-8") catch {};
                        ctx.response.body.appendSlice(allocator, "Internal Server Error") catch {};
                    }
                };
            }

            if (ctx.ws_upgrade) {
                const ws_key = ctx.header("sec-websocket-key") orelse {
                    std.debug.print("WebSocket upgrade missing sec-websocket-key\n", .{});
                    return;
                };
                const ws = request.respondWebSocket(.{ .key = ws_key }) catch |err| {
                    std.debug.print("WebSocket upgrade error: {}\n", .{err});
                    return;
                };
                const wsw = allocator.create(websocket_module.WebSocket) catch return;
                wsw.* = .{ .allocator = allocator, .ws = ws };
                if (websocket_module.getHandler(&ctx)) |handler| {
                    const thread = std.Thread.spawn(.{}, struct {
                        pub fn run(h: *const fn (*websocket_module.WebSocket) void, socket: *websocket_module.WebSocket) void {
                            h(socket);
                        }
                    }.run, .{ handler, wsw }) catch return;
                    thread.detach();
                }
                handed_off = true;
                return;
            }

            const status: http.Status = @enumFromInt(ctx.response.status_code);

            var extra_headers: std.ArrayList(http.Header) = .empty;
            defer extra_headers.deinit(allocator);

            var hit2 = ctx.response.headers.iterator();
            while (hit2.next()) |entry| {
                extra_headers.append(allocator, .{
                    .name = entry.key_ptr.*,
                    .value = entry.value_ptr.*,
                }) catch {};
            }

            const response_body: []const u8 = if (method == .HEAD) "" else ctx.response.body.items;
            request.respond(response_body, .{
                .status = status,
                .extra_headers = extra_headers.items,
            }) catch |err| {
                std.debug.print("Response error: {}\n", .{err});
                return;
            };
        }
    }

    /// Stops the accept loop by closing the listening socket.
    pub fn stop(self: *Server) void {
        self.running.store(false, .release);
        if (self.listener_closed.swap(true, .acq_rel)) return;
        if (self.listener) |*listener| {
            if (self.listener_io) |io| listener.deinit(io);
        }
    }
};

fn generateUrl(
    router: *anyopaque,
    allocator: std.mem.Allocator,
    name: []const u8,
    params: []const context.RouteParam,
) anyerror![]const u8 {
    const typed: *const Router = @ptrCast(@alignCast(router));
    return typed.url(allocator, name, params);
}

fn freeStringMap(allocator: std.mem.Allocator, map: *std.StringHashMap([]const u8)) void {
    var it = map.iterator();
    while (it.next()) |entry| {
        allocator.free(entry.key_ptr.*);
        allocator.free(entry.value_ptr.*);
    }
    map.deinit();
}
