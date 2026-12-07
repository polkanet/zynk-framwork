const std = @import("std");
const context = @import("../core/context.zig");

const Context = context.Context;
const Handler = context.Handler;

pub const Config = struct {
    /// Bodies smaller than this are left uncompressed.
    min_size: usize = 256,
};

pub const Compressor = struct {
    allocator: std.mem.Allocator,
    config: Config,

    pub fn handle(self: *Compressor, ctx: *Context, next: Handler) !void {
        try next(ctx);

        if (ctx.response.status_code < 200 or ctx.response.status_code >= 300) return;
        if (ctx.response.headers.contains("content-encoding")) return;
        if (ctx.request.method == .HEAD) return;

        const accept = ctx.header("accept-encoding") orelse return;
        if (!acceptsGzip(accept)) return;

        const body = ctx.response.body.items;
        if (body.len < self.config.min_size) return;

        const compressed = self.compressGzip(body) catch return;
        defer self.allocator.free(compressed);

        ctx.response.body.deinit(self.allocator);
        ctx.response.body = .empty;
        try ctx.response.body.appendSlice(self.allocator, compressed);
        _ = try ctx.response.setHeader("content-encoding", "gzip");
        _ = try ctx.response.setHeader("vary", "Accept-Encoding");
    }

    fn compressGzip(self: *Compressor, data: []const u8) ![]const u8 {
        const out = try self.allocator.alloc(u8, data.len + data.len / 4 + 128);
        errdefer self.allocator.free(out);

        var writer = std.Io.Writer.fixed(out);
        const window = try self.allocator.alloc(u8, std.compress.flate.max_window_len);
        defer self.allocator.free(window);

        var comp = try std.compress.flate.Compress.init(&writer, window, .gzip, .default);
        try comp.writer.writeAll(data);
        try comp.finish();

        const written = writer.buffered();
        const result = try self.allocator.alloc(u8, written.len);
        @memcpy(result, written);
        self.allocator.free(out);
        return result;
    }
};

/// Creates a gzip middleware owned by the app that installs it.
pub fn init(allocator: std.mem.Allocator, config: Config) !context.Middleware {
    const self = try allocator.create(Compressor);
    self.* = .{ .allocator = allocator, .config = config };
    return .{ .state = self, .call = call, .destroy = destroy };
}

fn call(state: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
    const self: *Compressor = @ptrCast(@alignCast(state.?));
    return self.handle(ctx, next);
}

fn destroy(state: ?*anyopaque) void {
    const self: *Compressor = @ptrCast(@alignCast(state.?));
    const allocator = self.allocator;
    allocator.destroy(self);
}

fn acceptsGzip(accept: []const u8) bool {
    var it = std.mem.splitScalar(u8, accept, ',');
    while (it.next()) |part| {
        const token = std.mem.trim(u8, part, " \t");
        if (token.len == 0) continue;
        const semi = std.mem.indexOfScalar(u8, token, ';') orelse token.len;
        const name = std.mem.trim(u8, token[0..semi], " \t");
        if (!std.mem.eql(u8, name, "gzip") and !std.mem.eql(u8, name, "*")) continue;
        // `q=0` explicitly opts out.
        if (std.mem.indexOf(u8, token[semi..], "q=0") != null) continue;
        return true;
    }
    return false;
}
