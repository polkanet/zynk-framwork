const std = @import("std");
const context = @import("core/context.zig");
const router_mod = @import("router/router.zig");
const server_mod = @import("core/server.zig");

const Context = context.Context;
const Handler = context.Handler;
const MiddlewareFn = context.MiddlewareFn;
const Middleware = context.Middleware;
const Method = context.Method;
const Router = router_mod.Router;

pub const App = struct {
    allocator: std.mem.Allocator,
    router: *Router,
    server: *server_mod.Server,
    middlewares: std.ArrayList(Middleware),
    config: Config,

    pub const Config = struct {
        host: []const u8 = "0.0.0.0",
        port: u16 = 3000,
        max_body_size: usize = 10 * 1024 * 1024,
        max_connections: usize = 512,
        name: []const u8 = "Zynk App",
    };

    pub fn init(allocator: std.mem.Allocator) !App {
        return initWith(allocator, .{});
    }

    pub fn initWith(allocator: std.mem.Allocator, config: Config) !App {
        const router = try allocator.create(Router);
        router.* = try Router.init(allocator);

        const server = try allocator.create(server_mod.Server);
        server.* = server_mod.Server.init(allocator, router);
        server.config = .{
            .host = config.host,
            .port = config.port,
            .max_body_size = config.max_body_size,
            .max_connections = config.max_connections,
        };

        return .{
            .allocator = allocator,
            .router = router,
            .server = server,
            .middlewares = .empty,
            .config = config,
        };
    }

    pub fn deinit(self: *App) void {
        for (self.middlewares.items) |mw| {
            if (mw.destroy) |destroy| destroy(mw.state);
        }
        self.middlewares.deinit(self.allocator);

        self.router.deinit();
        self.allocator.destroy(self.router);
        self.server.deinit();
        self.allocator.destroy(self.server);
    }

    /// Installs a middleware. Accepts either a `Middleware` created by a
    /// module's `init` function or a plain `MiddlewareFn`.
    pub fn use(self: *App, mw: anytype) !void {
        if (@TypeOf(mw) == Middleware) {
            return self.addMiddleware(mw);
        }
        const func: MiddlewareFn = mw;
        return self.addMiddleware(try self.adopt(func));
    }

    fn addMiddleware(self: *App, mw: Middleware) !void {
        try self.middlewares.append(self.allocator, mw);
        try self.server.use(mw);
    }

    const Adopted = struct {
        allocator: std.mem.Allocator,
        func: MiddlewareFn,
    };

    /// Wraps a stateless function so it can live in the middleware list.
    fn adopt(self: *App, func: MiddlewareFn) !Middleware {
        const held = try self.allocator.create(Adopted);
        held.* = .{ .allocator = self.allocator, .func = func };
        return .{
            .state = held,
            .call = struct {
                fn call(state: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
                    const inner: *const Adopted = @ptrCast(@alignCast(state.?));
                    return inner.func(ctx, next);
                }
            }.call,
            .destroy = struct {
                fn destroy(state: ?*anyopaque) void {
                    const inner: *Adopted = @ptrCast(@alignCast(state.?));
                    const allocator = inner.allocator;
                    allocator.destroy(inner);
                }
            }.destroy,
        };
    }

    /// Handler used when no route matches.
    pub fn notFound(self: *App, handler: Handler) void {
        self.server.not_found = handler;
    }

    /// Handler used when a route returns an error.
    pub fn onError(self: *App, handler: Handler) void {
        self.server.error_handler = handler;
    }

    pub fn get(self: *App, path: []const u8, handler: Handler) !void {
        try self.router.add(.GET, path, handler);
    }

    pub fn post(self: *App, path: []const u8, handler: Handler) !void {
        try self.router.add(.POST, path, handler);
    }

    pub fn put(self: *App, path: []const u8, handler: Handler) !void {
        try self.router.add(.PUT, path, handler);
    }

    pub fn patch(self: *App, path: []const u8, handler: Handler) !void {
        try self.router.add(.PATCH, path, handler);
    }

    pub fn delete(self: *App, path: []const u8, handler: Handler) !void {
        try self.router.add(.DELETE, path, handler);
    }

    /// Registers a route with middleware that runs only for that route.
    pub fn getWith(self: *App, middlewares: []const Middleware, path: []const u8, handler: Handler) !void {
        try self.router.addWith(.GET, path, middlewares, handler);
    }

    pub fn postWith(self: *App, middlewares: []const Middleware, path: []const u8, handler: Handler) !void {
        try self.router.addWith(.POST, path, middlewares, handler);
    }

    pub fn putWith(self: *App, middlewares: []const Middleware, path: []const u8, handler: Handler) !void {
        try self.router.addWith(.PUT, path, middlewares, handler);
    }

    pub fn patchWith(self: *App, middlewares: []const Middleware, path: []const u8, handler: Handler) !void {
        try self.router.addWith(.PATCH, path, middlewares, handler);
    }

    pub fn deleteWith(self: *App, middlewares: []const Middleware, path: []const u8, handler: Handler) !void {
        try self.router.addWith(.DELETE, path, middlewares, handler);
    }

    /// Registers a named GET route for `App.url` / `Context.url`.
    pub fn getNamed(self: *App, name: []const u8, path: []const u8, handler: Handler) !void {
        try self.router.addNamed(.GET, path, handler, name);
    }

    pub fn postNamed(self: *App, name: []const u8, path: []const u8, handler: Handler) !void {
        try self.router.addNamed(.POST, path, handler, name);
    }

    pub fn putNamed(self: *App, name: []const u8, path: []const u8, handler: Handler) !void {
        try self.router.addNamed(.PUT, path, handler, name);
    }

    pub fn patchNamed(self: *App, name: []const u8, path: []const u8, handler: Handler) !void {
        try self.router.addNamed(.PATCH, path, handler, name);
    }

    pub fn deleteNamed(self: *App, name: []const u8, path: []const u8, handler: Handler) !void {
        try self.router.addNamed(.DELETE, path, handler, name);
    }

    /// Builds a URL for a named route. The caller owns the returned string.
    pub fn url(self: *const App, allocator: std.mem.Allocator, name: []const u8, params: []const context.RouteParam) ![]const u8 {
        return self.router.url(allocator, name, params);
    }

    pub fn listen(self: *App, port: u16) !void {
        try self.server.listen(port);
    }

    pub fn listenOn(self: *App, host: []const u8, port: u16) !void {
        try self.server.listenOn(host, port);
    }

    /// Listens on the host and port from the app config.
    pub fn listenWithConfig(self: *App) !void {
        try self.server.listenOn(self.config.host, self.config.port);
    }

    pub fn stop(self: *App) void {
        self.server.stop();
    }

    pub fn group(self: *App, prefix: []const u8) Group {
        return Group.init(self, prefix);
    }
};

pub const Group = struct {
    app: *App,
    prefix: []const u8,

    fn init(app: *App, prefix: []const u8) Group {
        return .{ .app = app, .prefix = prefix };
    }

    fn join(self: Group, path: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.app.allocator, "{s}{s}", .{ self.prefix, path });
    }

    pub fn get(self: Group, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.get(full, handler);
    }

    pub fn post(self: Group, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.post(full, handler);
    }

    pub fn put(self: Group, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.put(full, handler);
    }

    pub fn patch(self: Group, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.patch(full, handler);
    }

    pub fn delete(self: Group, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.delete(full, handler);
    }

    pub fn getWith(self: Group, middlewares: []const Middleware, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.getWith(middlewares, full, handler);
    }

    pub fn getNamed(self: Group, name: []const u8, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.getNamed(name, full, handler);
    }

    pub fn postNamed(self: Group, name: []const u8, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.postNamed(name, full, handler);
    }

    pub fn putNamed(self: Group, name: []const u8, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.putNamed(name, full, handler);
    }

    pub fn patchNamed(self: Group, name: []const u8, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.patchNamed(name, full, handler);
    }

    pub fn deleteNamed(self: Group, name: []const u8, path: []const u8, handler: Handler) !void {
        const full = try self.join(path);
        defer self.app.allocator.free(full);
        try self.app.deleteNamed(name, full, handler);
    }
};
