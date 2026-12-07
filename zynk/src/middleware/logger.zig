const std = @import("std");
const context = @import("../core/context.zig");

const Context = context.Context;
const Handler = context.Handler;

fn nowMs() i64 {
    return std.Io.Clock.real.now(std.Io.Threaded.global_single_threaded.io()).toMilliseconds();
}

pub fn middleware(ctx: *Context, next: Handler) !void {
    const start = nowMs();
    try next(ctx);
    const elapsed = nowMs() - start;
    const status = ctx.response.status_code;
    const color = colorForStatus(status);
    const reset = "\x1b[0m";

    std.debug.print("  {s}{s:<7}{s} {s}{d}{s} {s} {d}ms\n", .{
        color, @tagName(ctx.request.method), reset,
        color, status, reset,
        ctx.request.path,
        elapsed,
    });
}

fn colorForStatus(status: u16) []const u8 {
    return if (status < 200) "\x1b[37m"
    else if (status < 300) "\x1b[32m"
    else if (status < 400) "\x1b[36m"
    else if (status < 500) "\x1b[33m"
    else "\x1b[31m";
}
