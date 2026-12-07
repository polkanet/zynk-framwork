const std = @import("std");
const context = @import("../core/context.zig");
const sync = @import("../core/sync.zig");

const Context = context.Context;
const Handler = context.Handler;

pub const Claims = struct {
    sub: []const u8,
    exp: i64,
};

pub const Session = struct {
    id: []const u8,
    data: std.StringHashMap([]const u8),
    expires_at: i64,
};

fn epochSec() i64 {
    return std.Io.Clock.real.now(std.Io.Threaded.global_single_threaded.io()).toSeconds();
}

pub const Config = struct {
    secret: []const u8,
    /// Tolerance in seconds when checking `exp`.
    leeway_sec: i64 = 0,
};

const Guard = struct {
    allocator: std.mem.Allocator,
    config: Config,
};

pub const JWT = struct {
    secret: []const u8,
    /// Tolerance in seconds when checking `exp`.
    leeway_sec: i64 = 0,

    pub fn init(secret: []const u8) JWT {
        return .{ .secret = secret };
    }

    pub fn encode(self: *const JWT, payload: struct { sub: []const u8, exp: i64 }, allocator: std.mem.Allocator) ![]const u8 {
        const header = "{\"alg\":\"HS256\",\"typ\":\"JWT\"}";
        const payload_obj = try std.fmt.allocPrint(allocator,
            "{{\"sub\":\"{s}\",\"exp\":{d}}}",
            .{ payload.sub, payload.exp },
        );
        defer allocator.free(payload_obj);

        const b64_header = try encodeBase64(allocator, header);
        defer allocator.free(b64_header);
        const b64_payload = try encodeBase64(allocator, payload_obj);
        defer allocator.free(b64_payload);

        const signing_input = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ b64_header, b64_payload });
        defer allocator.free(signing_input);

        var sig: [32]u8 = undefined;
        std.crypto.auth.hmac.Hmac(std.crypto.hash.sha2.Sha256).create(&sig, signing_input, self.secret);

        const b64_sig = try encodeBase64(allocator, &sig);
        defer allocator.free(b64_sig);

        return try std.fmt.allocPrint(allocator, "{s}.{s}.{s}", .{ b64_header, b64_payload, b64_sig });
    }

    pub fn decode(self: *const JWT, token: []const u8, allocator: std.mem.Allocator) !Claims {
        var it = std.mem.splitScalar(u8, token, '.');
        const b64_header = it.next() orelse return error.InvalidToken;
        const b64_payload = it.next() orelse return error.InvalidToken;
        const b64_sig = it.next() orelse return error.InvalidToken;
        if (it.next() != null) return error.InvalidToken;

        try self.checkAlgorithm(b64_header, allocator);

        const signing_input = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ b64_header, b64_payload });
        defer allocator.free(signing_input);

        var expected: [32]u8 = undefined;
        std.crypto.auth.hmac.Hmac(std.crypto.hash.sha2.Sha256).create(&expected, signing_input, self.secret);

        var provided: [32]u8 = undefined;
        const sig_len = std.base64.standard.Decoder.calcSizeForSlice(b64_sig) catch return error.InvalidSignature;
        if (sig_len != expected.len) return error.InvalidSignature;
        std.base64.standard.Decoder.decode(&provided, b64_sig) catch return error.InvalidSignature;

        if (!std.crypto.timing_safe.eql([32]u8, expected, provided)) return error.InvalidSignature;

        const payload_len = std.base64.standard.Decoder.calcSizeForSlice(b64_payload) catch return error.InvalidToken;
        const payload_raw = try allocator.alloc(u8, payload_len);
        defer allocator.free(payload_raw);
        std.base64.standard.Decoder.decode(payload_raw, b64_payload) catch return error.InvalidToken;

        return parsePayload(payload_raw, allocator, self.leeway_sec);
    }

    fn checkAlgorithm(self: *const JWT, b64_header: []const u8, allocator: std.mem.Allocator) !void {
        _ = self;
        const len = std.base64.standard.Decoder.calcSizeForSlice(b64_header) catch return error.InvalidToken;
        const raw = try allocator.alloc(u8, len);
        defer allocator.free(raw);
        std.base64.standard.Decoder.decode(raw, b64_header) catch return error.InvalidToken;

        const Header = struct { alg: []const u8 = "", typ: []const u8 = "" };
        const parsed = std.json.parseFromSlice(Header, allocator, raw, .{ .ignore_unknown_fields = true }) catch return error.InvalidToken;
        defer parsed.deinit();

        if (!std.mem.eql(u8, parsed.value.alg, "HS256")) return error.UnsupportedAlgorithm;
    }

    fn parsePayload(raw: []const u8, allocator: std.mem.Allocator, leeway_sec: i64) !Claims {
        const Payload = struct {
            sub: []const u8 = "",
            exp: i64 = 0,
        };
        const parsed = std.json.parseFromSlice(Payload, allocator, raw, .{ .ignore_unknown_fields = true }) catch return error.InvalidToken;
        defer parsed.deinit();

        const exp = parsed.value.exp;
        if (exp != 0) {
            if (exp + leeway_sec < epochSec()) return error.TokenExpired;
        }

        return .{
            .sub = try allocator.dupe(u8, parsed.value.sub),
            .exp = exp,
        };
    }

    fn encodeBase64(allocator: std.mem.Allocator, data: []const u8) ![]const u8 {
        const b64 = try allocator.alloc(u8, std.base64.standard.Encoder.calcSize(data.len));
        _ = std.base64.standard.Encoder.encode(b64, data);
        return b64;
    }
};

pub const SessionStore = struct {
    sessions: std.StringHashMap(Session),
    allocator: std.mem.Allocator,
    lock: sync.SpinLock = .{},

    pub fn init(allocator: std.mem.Allocator) SessionStore {
        return .{
            .sessions = std.StringHashMap(Session).init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *SessionStore) void {
        self.lock.acquire();
        defer self.lock.release();

        var it = self.sessions.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.data.deinit();
            self.allocator.free(entry.key_ptr.*);
        }
        self.sessions.deinit();
    }

    pub fn create(self: *SessionStore) ![]const u8 {
        var buf: [16]u8 = undefined;
        std.crypto.random.bytes(&buf);
        const id = try std.fmt.allocPrint(self.allocator, "{s}", .{std.fmt.bytesToHex(buf, .lower)});
        errdefer self.allocator.free(id);

        self.lock.acquire();
        defer self.lock.release();

        try self.sessions.put(id, .{
            .id = id,
            .data = std.StringHashMap([]const u8).init(self.allocator),
            .expires_at = epochSec() + 86400,
        });
        return id;
    }

    pub fn get(self: *SessionStore, id: []const u8) ?Session {
        self.lock.acquire();
        defer self.lock.release();

        const entry = self.sessions.get(id) orelse return null;
        if (entry.expires_at < epochSec()) {
            _ = self.sessions.remove(id);
            return null;
        }
        return entry;
    }

    pub fn destroy(self: *SessionStore, id: []const u8) void {
        self.lock.acquire();
        defer self.lock.release();

        if (self.sessions.fetchRemove(id)) |removed| {
            removed.value.data.deinit();
            self.allocator.free(removed.key);
        }
    }
};

/// Loads `session=<id>` from the cookie header into `ctx.session_id`.
/// The store is owned by the caller and must outlive the app.
pub fn session(store: *SessionStore) context.Middleware {
    return .{ .state = store, .call = sessionCall };
}

fn sessionCall(state: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
    const store: *SessionStore = @ptrCast(@alignCast(state.?));

    const cookie = ctx.header("cookie") orelse return next(ctx);
    var it = std.mem.splitScalar(u8, cookie, ';');
    while (it.next()) |part| {
        const trimmed = std.mem.trim(u8, part, " ");
        if (!std.mem.startsWith(u8, trimmed, "session=")) continue;
        const sid = trimmed["session=".len..];
        if (store.get(sid)) |session_value| ctx.session_id = session_value.id;
        break;
    }
    try next(ctx);
}

fn unauthorized(ctx: *Context) !void {
    ctx.response.status_code = 401;
    _ = try ctx.response.contentType("text/plain; charset=utf-8");
    _ = try ctx.response.setHeader("www-authenticate", "Bearer");
    try ctx.response.body.appendSlice(ctx.allocator, "Unauthorized");
}

/// Creates a guard that requires a valid `Authorization: Bearer <jwt>` header.
/// The middleware is owned by the app that installs it.
pub fn require(allocator: std.mem.Allocator, config: Config) !context.Middleware {
    const self = try allocator.create(Guard);
    self.* = .{ .allocator = allocator, .config = config };
    return .{ .state = self, .call = requireCall, .destroy = destroyGuard };
}

fn requireCall(state: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
    const self: *const Guard = @ptrCast(@alignCast(state.?));

    const header = ctx.header("authorization") orelse return unauthorized(ctx);
    if (!std.ascii.startsWithIgnoreCase(header, "bearer ")) return unauthorized(ctx);

    const token = std.mem.trim(u8, header["bearer ".len..], " ");
    if (token.len == 0) return unauthorized(ctx);

    const jwt = JWT{ .secret = self.config.secret, .leeway_sec = self.config.leeway_sec };
    const claims = jwt.decode(token, ctx.arenaAllocator()) catch return unauthorized(ctx);
    ctx.auth_subject = claims.sub;

    try next(ctx);
}

fn destroyGuard(state: ?*anyopaque) void {
    const self: *Guard = @ptrCast(@alignCast(state.?));
    const allocator = self.allocator;
    allocator.destroy(self);
}
