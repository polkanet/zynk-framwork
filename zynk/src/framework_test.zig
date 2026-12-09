//! Unit tests for the framework modules that are not covered elsewhere.

const std = @import("std");
const context = @import("core/context.zig");
const app_mod = @import("app.zig");
const router_mod = @import("router/router.zig");
const template = @import("render/template.zig");
const auth = @import("auth/auth.zig");
const db = @import("db/db.zig");
const metrics = @import("middleware/metrics.zig");
const cors = @import("middleware/cors.zig");
const ratelimit = @import("middleware/ratelimit.zig");

const Context = context.Context;
const Handler = context.Handler;
const Response = context.Response;

fn newCtx(allocator: std.mem.Allocator) Context {
    var ctx = Context.init(allocator);
    ctx.request = .{
        .method = .GET,
        .path = "/",
        .target = "/",
        .version = "HTTP/1.1",
        .headers = context.Headers.init(allocator),
        .query = context.Query.init(allocator),
        .params = context.Params.init(allocator),
        .body = "",
        .allocator = allocator,
    };
    ctx.response = Response.init(allocator);
    return ctx;
}

fn freeCtx(ctx: *Context) void {
    ctx.request.headers.deinit();
    ctx.request.query.deinit();
    ctx.request.params.deinit();
    ctx.locals.deinit();
    ctx.response.deinit();
    ctx.deinit();
}

const noop = struct {
    fn handle(_: *Context) !void {}
}.handle;

test "json writes real JSON" {
    const allocator = std.testing.allocator;
    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);

    try ctx.json(.{ .app = "Zynk", .version = "0.1.0", .ok = true });
    try std.testing.expectEqualStrings(
        "{\"app\":\"Zynk\",\"version\":\"0.1.0\",\"ok\":true}",
        ctx.response.body.items,
    );
    try std.testing.expectEqualStrings(
        "application/json; charset=utf-8",
        ctx.response.headers.get("content-type").?,
    );
}

test "jsonStatus sets the status code" {
    const allocator = std.testing.allocator;
    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);

    try ctx.jsonStatus(201, .{ .created = true });
    try std.testing.expectEqual(@as(u16, 201), ctx.response.status_code);
    try std.testing.expectEqualStrings("{\"created\":true}", ctx.response.body.items);
}

test "urlDecode handles percent escapes and plus" {
    const allocator = std.testing.allocator;
    const decoded = try context.urlDecode(allocator, "hello+world%21%2F");
    defer allocator.free(decoded);
    try std.testing.expectEqualStrings("hello world!/", decoded);
}

test "urlDecode keeps malformed escapes" {
    const allocator = std.testing.allocator;
    const decoded = try context.urlDecode(allocator, "100%zz");
    defer allocator.free(decoded);
    try std.testing.expectEqualStrings("100%zz", decoded);
}

test "template escapes interpolated HTML" {
    const allocator = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);

    try template.Engine.escapeHtml(allocator, &out, "<a href='x'>&\"");
    try std.testing.expectEqualStrings("&lt;a href=&#39;x&#39;&gt;&amp;&quot;", out.items);
}

test "jwt roundtrip" {
    const allocator = std.testing.allocator;
    const jwt = auth.JWT.init("top-secret");

    const token = try jwt.encode(.{ .sub = "alice", .exp = 1_900_000_000 }, allocator);
    defer allocator.free(token);

    const claims = try jwt.decode(token, allocator);
    defer allocator.free(claims.sub);

    try std.testing.expectEqualStrings("alice", claims.sub);
    try std.testing.expectEqual(@as(i64, 1_900_000_000), claims.exp);
}

test "jwt rejects expired tokens" {
    const allocator = std.testing.allocator;
    const jwt = auth.JWT.init("top-secret");

    const token = try jwt.encode(.{ .sub = "bob", .exp = 1 }, allocator);
    defer allocator.free(token);

    try std.testing.expectError(error.TokenExpired, jwt.decode(token, allocator));
}

test "jwt rejects a tampered signature" {
    const allocator = std.testing.allocator;
    const jwt = auth.JWT.init("top-secret");

    const token = try jwt.encode(.{ .sub = "alice", .exp = 1_900_000_000 }, allocator);
    defer allocator.free(token);

    const tampered = try allocator.dupe(u8, token);
    defer allocator.free(tampered);
    tampered[tampered.len - 1] = if (tampered[tampered.len - 1] == 'A') 'B' else 'A';

    try std.testing.expectError(error.InvalidSignature, jwt.decode(tampered, allocator));
}

test "auth guard rejects a missing header" {
    const allocator = std.testing.allocator;
    const guard = try auth.require(allocator, .{ .secret = "s" });
    defer if (guard.destroy) |destroy| destroy(guard.state);

    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);

    try guard.run(&ctx, noop);
    try std.testing.expectEqual(@as(u16, 401), ctx.response.status_code);
}

test "auth guard accepts a valid token" {
    const allocator = std.testing.allocator;
    const guard = try auth.require(allocator, .{ .secret = "top-secret" });
    defer if (guard.destroy) |destroy| destroy(guard.state);

    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);

    const token = try auth.JWT.init("top-secret").encode(.{ .sub = "alice", .exp = 1_900_000_000 }, allocator);
    defer allocator.free(token);

    const key = try allocator.dupe(u8, "authorization");
    const value = try std.fmt.allocPrint(allocator, "Bearer {s}", .{token});
    defer allocator.free(key);
    defer allocator.free(value);
    try ctx.request.headers.put(key, value);

    try guard.run(&ctx, noop);
    try std.testing.expectEqual(@as(u16, 200), ctx.response.status_code);
    try std.testing.expectEqualStrings("alice", ctx.auth_subject.?);
}

test "app and group generate named urls" {
    const allocator = std.testing.allocator;
    var app = try app_mod.App.init(allocator);
    defer app.deinit();

    const handler = struct {
        fn handle(_: *Context) !void {}
    }.handle;

    try app.getNamed("home", "/", handler);
    try app.getNamed("user", "/users/:id", handler);

    const home = try app.url(allocator, "home", &.{});
    defer allocator.free(home);
    try std.testing.expectEqualStrings("/", home);

    const user = try app.url(allocator, "user", &.{
        .{ .name = "id", .value = "a b" },
    });
    defer allocator.free(user);
    try std.testing.expectEqualStrings("/users/a%20b", user);

    var api = app.group("/api/v1");
    try api.getNamed("status", "/status", handler);
    const status = try app.url(allocator, "status", &.{});
    defer allocator.free(status);
    try std.testing.expectEqualStrings("/api/v1/status", status);
}

test "router stores per-route middleware" {
    const allocator = std.testing.allocator;
    var router = try router_mod.Router.init(allocator);
    defer router.deinit();

    const handler = struct {
        fn handle(_: *Context) !void {}
    }.handle;

    const guard = context.Middleware{ .call = struct {
        fn call(_: ?*anyopaque, ctx: *Context, next: Handler) anyerror!void {
            try next(ctx);
        }
    }.call };

    try router.addWith(.GET, "/private", &.{guard}, handler);

    const match = router.match(.GET, "/private") orelse return error.NoMatch;
    var params = match.params;
    defer params.deinit();

    try std.testing.expectEqual(@as(usize, 1), match.middlewares.len);
    try std.testing.expectEqual(@as(usize, 1), router.middlewaresFor(handler).len);
}

test "select builder renders SQL" {
    const allocator = std.testing.allocator;
    var builder = db.QueryBuilder.init(allocator, "users");
    var query = builder.select(&.{ "id", "name" });
    defer query.deinit();

    try query.where("id", "=", "1");
    try query.orderBy("name", "desc");
    query.limit(10);

    const sql = try query.build();
    defer allocator.free(sql);

    try std.testing.expectEqualStrings(
        "SELECT id, name FROM users WHERE id = 1 ORDER BY name DESC LIMIT 10",
        sql,
    );
}

test "insert builder renders SQL" {
    const allocator = std.testing.allocator;
    var builder = db.QueryBuilder.init(allocator, "users");
    var query = builder.insert();
    defer query.deinit();

    try query.set(&.{ "name", "email" }, &.{ "'Ada'", "'ada@example.com'" });
    _ = query.returning(&.{"id"});

    const sql = try query.build();
    defer allocator.free(sql);

    try std.testing.expectEqualStrings(
        "INSERT INTO users (name, email) VALUES ('Ada', 'ada@example.com') RETURNING id",
        sql,
    );
}

test "delete builder renders SQL" {
    const allocator = std.testing.allocator;
    var builder = db.QueryBuilder.init(allocator, "sessions");
    var query = builder.delete();
    defer query.deinit();

    try query.where("expired", "=", "true");

    const sql = try query.build();
    defer allocator.free(sql);

    try std.testing.expectEqualStrings("DELETE FROM sessions WHERE expired = true", sql);
}

test "database rejects unknown schemes and missing paths" {
    const allocator = std.testing.allocator;
    var database = db.Database.init(allocator);
    defer database.deinit();

    try std.testing.expectError(error.UnsupportedScheme, database.connect("oracle://localhost/db"));
    try std.testing.expectError(error.InvalidUrl, database.connect("sqlite://"));

    // Recognised, but the network drivers are still stubs.
    try database.connect("postgres://localhost/app");
    try std.testing.expect(database.isConnected());
    try std.testing.expectError(error.DriverNotImplemented, database.query("SELECT 1"));
}

test "sqlite driver executes SQL and returns rows" {
    const allocator = std.testing.allocator;
    var database = db.Database.init(allocator);
    defer database.deinit();

    try database.connect("sqlite://:memory:");
    try std.testing.expect(database.isConnected());

    try database.exec(
        \\CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT);
        \\INSERT INTO users (name) VALUES ('Ada'), ('Grace');
    );

    var result = try database.query("SELECT id, name FROM users ORDER BY id");
    defer result.deinit();

    try std.testing.expectEqual(@as(usize, 2), result.columns.len);
    try std.testing.expectEqualStrings("id", result.columns[0]);
    try std.testing.expectEqualStrings("name", result.columns[1]);

    try std.testing.expectEqual(@as(usize, 2), result.rows.len);
    try std.testing.expectEqualStrings("1", result.rows[0][0]);
    try std.testing.expectEqualStrings("Ada", result.rows[0][1]);
    try std.testing.expectEqualStrings("2", result.rows[1][0]);
    try std.testing.expectEqualStrings("Grace", result.rows[1][1]);
}

test "sqlite driver updates rows and reports failures" {
    const allocator = std.testing.allocator;
    var database = db.Database.init(allocator);
    defer database.deinit();

    try database.connect("sqlite://:memory:");
    try database.exec("CREATE TABLE counters (value INTEGER); INSERT INTO counters VALUES (1);");
    try database.exec("UPDATE counters SET value = 2;");

    var result = try database.query("SELECT value FROM counters");
    defer result.deinit();
    try std.testing.expectEqualStrings("2", result.rows[0][0]);

    try std.testing.expectError(error.SqliteQueryFailed, database.query("SELECT * FROM missing_table"));
    try std.testing.expect(database.lastErrorMessage() != null);
}

test "metrics render prometheus text" {
    const allocator = std.testing.allocator;
    var instance = metrics.Metrics.init();

    const text = try instance.render(allocator);
    defer allocator.free(text);

    try std.testing.expect(std.mem.indexOf(u8, text, "zynk_http_requests_total 0") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "zynk_uptime_seconds") != null);
}

test "rate limiters keep separate state" {
    const allocator = std.testing.allocator;

    const strict = try ratelimit.init(allocator, .{ .requests = 1 });
    defer if (strict.destroy) |destroy| destroy(strict.state);
    const loose = try ratelimit.init(allocator, .{ .requests = 5 });
    defer if (loose.destroy) |destroy| destroy(loose.state);

    var first = newCtx(allocator);
    defer freeCtx(&first);
    try strict.run(&first, noop);
    try std.testing.expectEqual(@as(u16, 200), first.response.status_code);

    var second = newCtx(allocator);
    defer freeCtx(&second);
    try strict.run(&second, noop);
    try std.testing.expectEqual(@as(u16, 429), second.response.status_code);

    // The second limiter is unaware of the first one's bucket.
    var third = newCtx(allocator);
    defer freeCtx(&third);
    try loose.run(&third, noop);
    try std.testing.expectEqual(@as(u16, 200), third.response.status_code);
}

test "metrics instances keep separate counters" {
    const allocator = std.testing.allocator;
    var first = metrics.Metrics.init();
    var second = metrics.Metrics.init();

    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);

    try first.middleware().run(&ctx, noop);

    try std.testing.expectEqual(@as(u64, 1), first.snapshot().request_count);
    try std.testing.expectEqual(@as(u64, 0), second.snapshot().request_count);
}

test "cors lists configured methods" {
    const allocator = std.testing.allocator;
    const middleware = try cors.init(allocator, .{});
    defer if (middleware.destroy) |destroy| destroy(middleware.state);

    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);

    try middleware.run(&ctx, noop);

    const origin = ctx.response.headers.get("access-control-allow-origin").?;
    try std.testing.expectEqualStrings("*", origin);

    const methods = ctx.response.headers.get("access-control-allow-methods").?;
    try std.testing.expect(std.mem.indexOf(u8, methods, "GET") != null);
    try std.testing.expect(std.mem.indexOf(u8, methods, "DELETE") != null);
}

test "sendFile reads a file and infers its content type" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "note.txt", .data = "file helper works" });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_len = try tmp.dir.realPath(io, &path_buf);
    const path = try std.fmt.allocPrint(std.testing.allocator, "{s}{c}note.txt", .{ path_buf[0..path_len], std.fs.path.sep });
    defer std.testing.allocator.free(path);

    var ctx = newCtx(std.testing.allocator);
    defer freeCtx(&ctx);
    ctx.io = io;

    try ctx.sendFile(path);
    try std.testing.expectEqualStrings("file helper works", ctx.response.body.items);
    try std.testing.expectEqualStrings(
        "text/plain; charset=utf-8",
        ctx.response.headers.get("content-type").?,
    );
}

test "sendFile reports a missing file" {
    var ctx = newCtx(std.testing.allocator);
    defer freeCtx(&ctx);
    ctx.io = std.testing.io;

    try std.testing.expectError(error.FileNotFound, ctx.sendFile("zynk-missing-file.txt"));
}

test "sendFile needs an Io implementation" {
    var ctx = newCtx(std.testing.allocator);
    defer freeCtx(&ctx);

    try std.testing.expectError(error.IoNotAvailable, ctx.sendFile("build.zig"));
}

test "static middleware serves files from its root" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "app.js", .data = "console.log('zynk');" });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(io, &path_buf);
    const root = try allocator.dupe(u8, path_buf[0..root_len]);
    defer allocator.free(root);

    const middleware = try @import("middleware/static.zig").init(allocator, .{ .root = root });
    defer if (middleware.destroy) |destroy| destroy(middleware.state);

    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);
    ctx.io = io;
    ctx.request.path = "/static/app.js";

    try middleware.run(&ctx, noop);
    try std.testing.expectEqualStrings("console.log('zynk');", ctx.response.body.items);
    try std.testing.expectEqualStrings(
        "application/javascript; charset=utf-8",
        ctx.response.headers.get("content-type").?,
    );
}

test "template renders a file using the request Io" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "greet.html", .data = "Hello {{ name }}" });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(io, &path_buf);
    const root = try allocator.dupe(u8, path_buf[0..root_len]);
    defer allocator.free(root);

    var engine = template.Engine.init(allocator, root);
    defer engine.deinit();

    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);
    ctx.io = io;
    try ctx.setLocal("name", "Ada");

    try engine.render(&ctx, "greet.html");
    try std.testing.expectEqualStrings("Hello Ada", ctx.response.body.items);
}

test "template conditions read locals" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{
        .sub_path = "cond.html",
        .data = "{% if admin %}yes{% else %}no{% endif %}",
    });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(io, &path_buf);
    const root = try allocator.dupe(u8, path_buf[0..root_len]);
    defer allocator.free(root);

    var engine = template.Engine.init(allocator, root);
    defer engine.deinit();

    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);
    ctx.io = io;
    try ctx.setLocal("admin", "true");

    try engine.render(&ctx, "cond.html");
    try std.testing.expectEqualStrings("yes", ctx.response.body.items);
}

test "cors omits unknown origins" {
    const allocator = std.testing.allocator;
    const middleware = try cors.init(allocator, .{ .origins = &.{"https://example.com"} });
    defer if (middleware.destroy) |destroy| destroy(middleware.state);

    var ctx = newCtx(allocator);
    defer freeCtx(&ctx);

    try middleware.run(&ctx, noop);
    try std.testing.expect(ctx.response.headers.get("access-control-allow-origin") == null);
}
