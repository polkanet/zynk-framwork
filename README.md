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
    realtime/websocket.zig
    cli/cli.zig         project scaffolding
    framework_test.zig  unit tests for the modules above
  example/src/main.zig  the site you get with `zig build run`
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

## What works

- Radix-tree routing with `:` parameters, groups and per-route middleware (`app.getWith`)
- Middleware pipeline: logger, CORS, gzip, rate limiting, metrics, CSRF, panic recovery, static files
- Middleware is per-app: stateless functions go straight to `app.use`, while stateful modules are
  created with the app's allocator and freed by `App.deinit`
- Custom `notFound` and `onError` handlers
- JSON responses (`ctx.json`) and JSON/form request bodies
- SSR template engine with `{% if %}`, `{% for %}`, `{% include %}`, `{% block %}` and HTML escaping
- WebSocket upgrade
- JWT signing/verification, sessions and `requireAuth`
- SQL query builders (select/insert/update/delete)
- Operational endpoints in the example: `/health`, `/metrics`, `/robots.txt`, `/sitemap.xml`

## Known limitations

- No database driver yet: `Database.connect` records a URL, `query`/`exec` return
  `error.DriverNotImplemented`.
- File helpers (`ctx.sendFile`, the static middleware and the template engine's loader) still use
  the pre-0.17 `std.fs` API and need porting to `std.Io.Dir` before they can be used.
- WebSocket sessions are detached threads and are not tracked for shutdown.
- `app.stop()` closes the listening socket, but no signal handler is installed, so Ctrl+C ends the
  process without draining in-flight requests.
- Compression supports gzip only.
- Pages served by the example have their version string written into the HTML; only the JSON API
  reads it from the `version` constant.

## License

MIT — see [LICENSE](LICENSE).
