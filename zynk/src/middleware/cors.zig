const std = @import("std");
const context = @import("../core/context.zig");

const Context = context.Context;
const Handler = context.Handler;

pub const Config = struct {
    origins: []const []const u8 = &.{"*"},
    methods: []const []const u8 = &.{ "GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS" },
    headers: []const []const u8 = &.{ "Content-Type", "Authorization", "X-Requested-With", "X-CSRF-Token" },
    credentials: bool = false,
    max_age: u64 = 86400,
};

const Cors = struct {
    allocator: std.mem.Allocator,
    config: Config,
};

/// Creates a CORS middleware owned by the app that installs it.
pub fn init(allocator: std.mem.Allocator, config: Config) !context.Middleware {
    const self = try allocator.create(Cors);
    self.* = .{ .allocator = allocator, .config = config };
    return .{ .state = self, .call = call, .destroy = destroy };
}

fn call(state: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
    const self: *const Cors = @ptrCast(@alignCast(state.?));

    if (resolveOrigin(self.config, ctx.header("origin"))) |origin| {
        _ = try ctx.response.setHeader("access-control-allow-origin", origin);
        _ = try ctx.response.setHeader("vary", "Origin");

        const methods = try join(ctx, self.config.methods, ", ");
        _ = try ctx.response.setHeader("access-control-allow-methods", methods);
        const headers = try join(ctx, self.config.headers, ", ");
        _ = try ctx.response.setHeader("access-control-allow-headers", headers);
        if (self.config.credentials) {
            _ = try ctx.response.setHeader("access-control-allow-credentials", "true");
        }
        const max_age = try std.fmt.allocPrint(ctx.arenaAllocator(), "{d}", .{self.config.max_age});
        _ = try ctx.response.setHeader("access-control-max-age", max_age);
    }

    if (ctx.request.method == .OPTIONS) {
        ctx.response.status_code = 204;
        return;
    }

    try next(ctx);
}

fn destroy(state: ?*anyopaque) void {
    const self: *Cors = @ptrCast(@alignCast(state.?));
    const allocator = self.allocator;
    allocator.destroy(self);
}

/// Returns the value to echo in `access-control-allow-origin`, or null when the
/// request origin is not allowed.
fn resolveOrigin(config: Config, request_origin: ?[]const u8) ?[]const u8 {
    if (config.origins.len == 1 and std.mem.eql(u8, config.origins[0], "*")) {
        return "*";
    }
    const origin = request_origin orelse return null;
    for (config.origins) |allowed| {
        if (std.mem.eql(u8, allowed, origin)) return origin;
    }
    return null;
}

fn join(ctx: *Context, items: []const []const u8, separator: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (items, 0..) |item, i| {
        if (i > 0) try out.appendSlice(ctx.arenaAllocator(), separator);
        try out.appendSlice(ctx.arenaAllocator(), item);
    }
    return out.items;
}
