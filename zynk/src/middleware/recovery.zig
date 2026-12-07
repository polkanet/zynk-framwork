const std = @import("std");
const context = @import("../core/context.zig");

const Context = context.Context;
const Handler = context.Handler;

pub const Config = struct {
    print_stack: bool = true,
    response_body: []const u8 = "Internal Server Error",
    content_type: []const u8 = "text/plain; charset=utf-8",
};

const Recovery = struct {
    allocator: std.mem.Allocator,
    config: Config,
};

/// Creates a recovery middleware owned by the app that installs it.
pub fn init(allocator: std.mem.Allocator, config: Config) !context.Middleware {
    const self = try allocator.create(Recovery);
    self.* = .{ .allocator = allocator, .config = config };
    return .{ .state = self, .call = call, .destroy = destroy };
}

fn call(state: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
    const self: *const Recovery = @ptrCast(@alignCast(state.?));

    next(ctx) catch |err| {
        if (self.config.print_stack) {
            std.debug.print("\n\x1b[31mRecovery caught error:\x1b[0m {}\n", .{err});
            if (@errorReturnTrace()) |trace| {
                std.debug.dumpStackTrace(trace.*);
            }
        }
        if (ctx.response.status_code < 400) {
            ctx.response.status_code = 500;
        }
        ctx.response.body.deinit(ctx.allocator);
        ctx.response.body = .empty;
        try ctx.response.body.appendSlice(ctx.allocator, self.config.response_body);
        _ = try ctx.response.contentType(self.config.content_type);
    };
}

fn destroy(state: ?*anyopaque) void {
    const self: *Recovery = @ptrCast(@alignCast(state.?));
    const allocator = self.allocator;
    allocator.destroy(self);
}
