# Zynk

A web framework for the [Zig](https://ziglang.org) programming language. Routing, middleware,
server-rendered HTML, JSON APIs and realtime on top of the standard library — no third-party
dependencies, one binary to deploy.

This repository contains the framework and the example application that also serves the project
website.

## Requirements

Zig **0.17.0**. No C toolchain or libc is required.

## Build and run

From the repository root:

```sh
zig build          # framework library + example binary
zig build run      # build and serve the example on http://localhost:3000
zig build test     # unit tests
```

The example binary can also be run directly: `./zig-out/bin/zynk-example.exe` (Windows) or
`./zig-out/bin/zynk-example` elsewhere. Pass `--port=8080` or set `PORT` to change the port.

The framework also keeps its own build file for working inside `zynk/`:

```sh
cd zynk
zig build run      # same example
zig build test-router
```

## Layout

```
build.zig               root build: library, example, tests
build.zig.zon           package manifest
zynk/
  build.zig             framework-only build (lib, tests, example)
  src/
    zynk.zig            public exports
    app.zig             App, Group
    core/
      context.zig       Request, Response, Context
      server.zig        accept loop, HTTP handling, WebSocket upgrade
      sync.zig          spinlock helper
    router/router.zig   radix-tree router
    middleware/         logger, cors, compression, ratelimit, metrics, csrf, recovery, static
    render/template.zig SSR template engine
    auth/auth.zig       JWT, sessions, requireAuth
    db/db.zig           SQL query builders
    jobs/jobs.zig       recurring and one-shot background jobs
    realtime/websocket.zig
    cli/cli.zig         project scaffolding
    framework_test.zig  unit tests for the modules above
  example/
    src/main.zig        routes and handlers for the site you get with `zig build run`
    views/              HTML pages rendered by the template engine
    public/             CSS, JS and image assets served from disk
```

## A minimal app

```zig
const std = @import("std");
const zynk = @import("zynk");

pub fn main(init: std.process.Init) !void {
    var app = try zynk.App.init(init.gpa);
    defer app.deinit();

    try app.use(zynk.logger);
    try app.get("/", index);
    try app.listen(3000);
}

fn index(ctx: *zynk.Context) !void {
    try ctx.html("<h1>Hello from Zynk</h1>");
}
```

## Scheduled jobs

```zig
var scheduler = zynk.Scheduler.init(std.heap.smp_allocator, .{});
defer scheduler.deinit();

try scheduler.every("cleanup", 60_000, cleanup);
try scheduler.after("warmup", 500, warmup);
try scheduler.start();
```

Jobs run on one background thread, so the scheduler's allocator must be thread-safe. `stop` waits
for the current job, and scheduled work is not persisted across restarts.

## What works

- Radix-tree routing with `:` parameters, groups and per-route middleware (`app.getWith`)
- Named routes and URL generation: register with `app.getNamed("user", "/users/:id", handler)`
  and build paths with `ctx.url("user", &.{.{ .name = "id", .value = id }})`
- Middleware pipeline: logger, CORS, gzip, rate limiting, metrics, CSRF, panic recovery, static files
- Middleware is per-app: stateless functions go straight to `app.use`, while stateful modules are
  created with the app's allocator and freed by `App.deinit`
- Custom `notFound` and `onError` handlers
- JSON responses (`ctx.json`) and JSON/form request bodies
- File helpers on `std.Io.Dir`: `ctx.sendFile`, the static-file middleware and the template
  loader (the server supplies the `Io` implementation through `Context.io`)
- SSR template engine with `{% if %}`, `{% for %}`, `{% include %}`, `{% block %}` and HTML escaping
- WebSocket upgrade
- JWT signing/verification, sessions and `requireAuth`
- SQL query builders (select/insert/update/delete)
- Background job scheduler (`zynk.Scheduler`) for recurring and one-shot jobs with clean stop
- Embedded SQLite driver: `Database.connect("sqlite://app.db")` loads the system
  `sqlite3` library at runtime and executes `query`/`exec` on it
- Operational endpoints in the example: `/health`, `/metrics`, `/robots.txt`, `/sitemap.xml`

## Known limitations

- The PostgreSQL and MySQL drivers are not implemented: connecting records the URL and
  `query`/`exec` return `error.DriverNotImplemented`.
- The SQLite driver needs a system `sqlite3` library at runtime (`winsqlite3.dll` on Windows);
  it is loaded when a `sqlite://` database is opened.
- WebSocket sessions are detached threads and are not tracked for shutdown.
- Background jobs run in-process on a single worker and are not persisted; a restart loses the
  schedule.
- `app.stop()` closes the listening socket, but no signal handler is installed, so Ctrl+C ends the
  process without draining in-flight requests.
- Compression supports gzip only.
- Pages served by the example have their version string written into the HTML; only the JSON API
  reads it from the `version` constant.

## License

MIT — see [LICENSE](LICENSE).
