const std = @import("std");
const context = @import("../core/context.zig");

const Context = context.Context;
const Handler = context.Handler;

pub const Config = struct {
    root: []const u8 = "public",
    prefix: []const u8 = "/static",
    index_files: []const []const u8 = &.{"index.html"},
    cache_control: []const u8 = "public, max-age=3600",
    max_body: usize = 10 * 1024 * 1024,
};

const Static = struct {
    allocator: std.mem.Allocator,
    cfg: Config,

    pub fn handle(self: *Static, ctx: *Context, next: Handler) !void {
        if (!std.mem.startsWith(u8, ctx.request.path, self.cfg.prefix)) {
            return try next(ctx);
        }

        const relative = ctx.request.path[self.cfg.prefix.len..];
        if (relative.len == 0 or std.mem.eql(u8, relative, "/")) {
            for (self.cfg.index_files) |index| {
                if (serveFile(ctx, self.cfg.root, index, self.cfg.max_body)) return;
            }
            ctx.response.status_code = 404;
            return;
        }

        const sanitized = sanitizePath(ctx.allocator, relative) catch {
            ctx.response.status_code = 400;
            return;
        };
        defer ctx.allocator.free(sanitized);

        if (sanitized.len == 0 or std.mem.eql(u8, sanitized, "/")) {
            for (self.cfg.index_files) |index| {
                if (serveFile(ctx, self.cfg.root, index, self.cfg.max_body)) return;
            }
            ctx.response.status_code = 404;
            return;
        }

        if (serveFile(ctx, self.cfg.root, sanitized, self.cfg.max_body)) {
            _ = try ctx.response.setHeader("cache-control", self.cfg.cache_control);
        } else {
            return try next(ctx);
        }
    }
};

/// Creates a static-file middleware owned by the app that installs it.
pub fn init(allocator: std.mem.Allocator, cfg: Config) !context.Middleware {
    const self = try allocator.create(Static);
    self.* = .{ .allocator = allocator, .cfg = cfg };
    return .{ .state = self, .call = call, .destroy = destroy };
}

fn call(state: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
    const self: *Static = @ptrCast(@alignCast(state.?));
    return self.handle(ctx, next);
}

fn destroy(state: ?*anyopaque) void {
    const self: *Static = @ptrCast(@alignCast(state.?));
    const allocator = self.allocator;
    allocator.destroy(self);
}

fn serveFile(ctx: *Context, root: []const u8, rel: []const u8, max_body: usize) bool {
    const io = ctx.io orelse return false;
    const path = std.fs.path.join(ctx.allocator, &.{ root, rel }) catch return false;
    defer ctx.allocator.free(path);

    const dir = std.Io.Dir.cwd();
    const stat = dir.statFile(io, path, .{}) catch return false;
    if (stat.kind != .file) return false;
    if (stat.size > max_body) return false;

    const content = dir.readFileAlloc(io, path, ctx.allocator, .limited64(stat.size +| 1)) catch return false;
    defer ctx.allocator.free(content);

    const ext = std.fs.path.extension(path);
    _ = ctx.response.contentType(mimeType(ext)) catch return false;
    ctx.response.body.appendSlice(ctx.allocator, content) catch return false;
    return true;
}

fn sanitizePath(allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(allocator);

    var it = std.mem.splitScalar(u8, path, '/');
    var first = true;
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (result.items.len > 0) {
                const last = std.mem.lastIndexOfScalar(u8, result.items, '/') orelse 0;
                result.shrinkRetainingCapacity(last);
            }
            continue;
        }
        if (!first) try result.append(allocator, '/');
        try result.appendSlice(allocator, seg);
        first = false;
    }
    return result.toOwnedSlice(allocator);
}

fn mimeType(ext: []const u8) []const u8 {
    if (std.mem.eql(u8, ext, ".html")) return "text/html; charset=utf-8";
    if (std.mem.eql(u8, ext, ".css")) return "text/css; charset=utf-8";
    if (std.mem.eql(u8, ext, ".js")) return "application/javascript; charset=utf-8";
    if (std.mem.eql(u8, ext, ".mjs")) return "application/javascript; charset=utf-8";
    if (std.mem.eql(u8, ext, ".json")) return "application/json";
    if (std.mem.eql(u8, ext, ".png")) return "image/png";
    if (std.mem.eql(u8, ext, ".jpg") or std.mem.eql(u8, ext, ".jpeg")) return "image/jpeg";
    if (std.mem.eql(u8, ext, ".gif")) return "image/gif";
    if (std.mem.eql(u8, ext, ".svg")) return "image/svg+xml";
    if (std.mem.eql(u8, ext, ".ico")) return "image/x-icon";
    if (std.mem.eql(u8, ext, ".woff")) return "font/woff";
    if (std.mem.eql(u8, ext, ".woff2")) return "font/woff2";
    if (std.mem.eql(u8, ext, ".ttf")) return "font/ttf";
    if (std.mem.eql(u8, ext, ".otf")) return "font/otf";
    if (std.mem.eql(u8, ext, ".eot")) return "application/vnd.ms-fontobject";
    if (std.mem.eql(u8, ext, ".txt")) return "text/plain; charset=utf-8";
    if (std.mem.eql(u8, ext, ".pdf")) return "application/pdf";
    if (std.mem.eql(u8, ext, ".xml")) return "application/xml";
    if (std.mem.eql(u8, ext, ".webp")) return "image/webp";
    if (std.mem.eql(u8, ext, ".wasm")) return "application/wasm";
    if (std.mem.eql(u8, ext, ".map")) return "application/json";
    return "application/octet-stream";
}
