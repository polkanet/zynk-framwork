const std = @import("std");
const context = @import("../core/context.zig");
const sync = @import("../core/sync.zig");

const Context = context.Context;
const Handler = context.Handler;

pub const Config = struct {
    requests: u32 = 100,
    window_ms: u64 = 60_000,
    ip_header: []const u8 = "x-forwarded-for",
};

fn epochMs() u64 {
    return @intCast(std.Io.Clock.real.now(std.Io.Threaded.global_single_threaded.io()).toMilliseconds());
}

const Bucket = std.ArrayList(u64);

pub const Limiter = struct {
    allocator: std.mem.Allocator,
    config: Config,
    lock: sync.SpinLock = .{},
    clients: std.StringHashMap(Bucket),

    pub fn handle(self: *Limiter, ctx: *Context, next: Handler) !void {
        const client = ctx.header(self.config.ip_header) orelse ctx.header("x-real-ip") orelse "unknown";
        const now = epochMs();

        self.lock.acquire();
        const allowed = self.checkAndRecord(client, now);
        self.lock.release();

        if (!allowed) {
            ctx.response.status_code = 429;
            _ = try ctx.response.contentType("text/plain; charset=utf-8");
            _ = try ctx.response.setHeader("retry-after", "1");
            try ctx.response.body.appendSlice(ctx.allocator, "Rate limit exceeded");
            return;
        }

        try next(ctx);
    }

    fn checkAndRecord(self: *Limiter, client: []const u8, now: u64) bool {
        var bucket: *Bucket = undefined;
        if (self.clients.getEntry(client)) |entry| {
            bucket = entry.value_ptr;
        } else {
            const owned = self.allocator.dupe(u8, client) catch return true;
            self.clients.put(owned, Bucket.empty) catch {
                self.allocator.free(owned);
                return true;
            };
            bucket = self.clients.getEntry(owned).?.value_ptr;
        }

        const cutoff = now -% self.config.window_ms;
        while (bucket.items.len > 0 and bucket.items[0] <= cutoff) {
            _ = bucket.orderedRemove(0);
        }

        if (bucket.items.len >= self.config.requests) return false;

        bucket.append(self.allocator, now) catch return true;
        return true;
    }

    pub fn deinit(self: *Limiter) void {
        var it = self.clients.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
            self.allocator.free(entry.key_ptr.*);
        }
        self.clients.deinit();
    }
};

/// Creates a rate limiter owned by the app that installs it.
pub fn init(allocator: std.mem.Allocator, config: Config) !context.Middleware {
    const self = try allocator.create(Limiter);
    self.* = .{
        .allocator = allocator,
        .config = config,
        .clients = std.StringHashMap(Bucket).init(allocator),
    };
    return .{ .state = self, .call = call, .destroy = destroy };
}

fn call(state: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
    const self: *Limiter = @ptrCast(@alignCast(state.?));
    return self.handle(ctx, next);
}

fn destroy(state: ?*anyopaque) void {
    const self: *Limiter = @ptrCast(@alignCast(state.?));
    const allocator = self.allocator;
    self.deinit();
    allocator.destroy(self);
}
