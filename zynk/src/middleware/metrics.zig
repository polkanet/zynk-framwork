const std = @import("std");
const context = @import("../core/context.zig");

const Context = context.Context;
const Handler = context.Handler;

pub const Metrics = struct {
    request_count: std.atomic.Value(u64) = .init(0),
    active_requests: std.atomic.Value(u64) = .init(0),
    total_response_bytes: std.atomic.Value(u64) = .init(0),
    status_counts: [600]std.atomic.Value(u64) = zeroedCounts(),
    start_time: i64 = 0,

    fn zeroedCounts() [600]std.atomic.Value(u64) {
        @setEvalBranchQuota(2_000);
        var counts: [600]std.atomic.Value(u64) = undefined;
        for (&counts) |*count| count.* = .init(0);
        return counts;
    }

    fn epochSec() i64 {
        return std.Io.Clock.real.now(std.Io.Threaded.global_single_threaded.io()).toSeconds();
    }

    pub fn init() Metrics {
        return .{ .start_time = epochSec() };
    }

    /// Middleware for this instance. The caller keeps ownership.
    pub fn middleware(self: *Metrics) context.Middleware {
        return .{ .state = self, .call = call };
    }

    pub fn snapshot(self: *const Metrics) Snapshot {
        const uptime: i64 = if (self.start_time == 0) 0 else epochSec() - self.start_time;
        return .{
            .request_count = self.request_count.load(.monotonic),
            .active_requests = self.active_requests.load(.monotonic),
            .total_response_bytes = self.total_response_bytes.load(.monotonic),
            .uptime_sec = uptime,
        };
    }

    pub fn handle(self: *Metrics, ctx: *Context, next: Handler) !void {
        _ = self.request_count.fetchAdd(1, .monotonic);
        _ = self.active_requests.fetchAdd(1, .monotonic);
        defer _ = self.active_requests.fetchSub(1, .monotonic);

        try next(ctx);

        _ = self.total_response_bytes.fetchAdd(ctx.response.body.items.len, .monotonic);
        const status = ctx.response.status_code;
        if (status < 600) _ = self.status_counts[status].fetchAdd(1, .monotonic);
    }

    /// Renders the counters in Prometheus text exposition format.
    /// The caller owns the returned slice.
    pub fn render(self: *const Metrics, allocator: std.mem.Allocator) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();
        const w = &out.writer;

        const snapshot_value = self.snapshot();
        try w.print(
            \\# HELP zynk_http_requests_total Total requests handled.
            \\# TYPE zynk_http_requests_total counter
            \\zynk_http_requests_total {d}
            \\# HELP zynk_http_active_requests Requests currently being handled.
            \\# TYPE zynk_http_active_requests gauge
            \\zynk_http_active_requests {d}
            \\# HELP zynk_http_response_bytes_total Total response bytes written.
            \\# TYPE zynk_http_response_bytes_total counter
            \\zynk_http_response_bytes_total {d}
            \\# HELP zynk_uptime_seconds Seconds since the process started.
            \\# TYPE zynk_uptime_seconds gauge
            \\zynk_uptime_seconds {d}
            \\# HELP zynk_http_responses_total Responses by status code.
            \\# TYPE zynk_http_responses_total counter
            \\
        , .{
            snapshot_value.request_count,
            snapshot_value.active_requests,
            snapshot_value.total_response_bytes,
            snapshot_value.uptime_sec,
        });

        for (self.status_counts, 0..) |count, status| {
            const value = count.load(.monotonic);
            if (value == 0) continue;
            try w.print("zynk_http_responses_total{{status=\"{d}\"}} {d}\n", .{ status, value });
        }

        return out.toOwnedSlice();
    }
};

fn call(state: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
    const self: *Metrics = @ptrCast(@alignCast(state.?));
    return self.handle(ctx, next);
}

pub const MetricsSnapshot = Snapshot;

pub const Snapshot = struct {
    request_count: u64,
    active_requests: u64,
    total_response_bytes: u64,
    uptime_sec: i64,
};
