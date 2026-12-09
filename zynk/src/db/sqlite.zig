//! SQLite driver.
//!
//! The driver does not link against SQLite at build time. It loads the system
//! SQLite shared library when the first database is opened, so a Zynk binary
//! keeps working without a C toolchain and only needs SQLite installed when the
//! `sqlite://` backend is actually used.
//!
//! Windows ships `winsqlite3.dll`; Linux and macOS use the usual
//! `libsqlite3` names.

const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;

const SQLITE_OK: c_int = 0;
const SQLITE_ROW: c_int = 100;
const SQLITE_DONE: c_int = 101;

const SQLITE_OPEN_READWRITE: c_int = 0x0000_0002;
const SQLITE_OPEN_CREATE: c_int = 0x0000_0004;
const SQLITE_OPEN_URI: c_int = 0x0000_0040;
const SQLITE_OPEN_NOMUTEX: c_int = 0x0000_8000;

const OPEN_FLAGS = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX;

/// The SQLite C ABI, resolved at runtime.
const Api = struct {
    const OpenV2Fn = *const fn ([*:0]const u8, *?*anyopaque, c_int, ?[*:0]const u8) callconv(.c) c_int;
    const CloseFn = *const fn (?*anyopaque) callconv(.c) c_int;
    const ErrorMsgFn = *const fn (?*anyopaque) callconv(.c) [*:0]const u8;
    const PrepareFn = *const fn (?*anyopaque, [*:0]const u8, c_int, *?*anyopaque, ?*?[*:0]const u8) callconv(.c) c_int;
    const StepFn = *const fn (?*anyopaque) callconv(.c) c_int;
    const FinalizeFn = *const fn (?*anyopaque) callconv(.c) c_int;
    const ColumnCountFn = *const fn (?*anyopaque) callconv(.c) c_int;
    const ColumnNameFn = *const fn (?*anyopaque, c_int) callconv(.c) [*:0]const u8;
    const ColumnTextFn = *const fn (?*anyopaque, c_int) callconv(.c) ?[*]const u8;
    const ColumnBytesFn = *const fn (?*anyopaque, c_int) callconv(.c) c_int;
    const VersionFn = *const fn () callconv(.c) [*:0]const u8;

    open_v2: OpenV2Fn,
    close_v2: CloseFn,
    errmsg: ErrorMsgFn,
    prepare_v2: PrepareFn,
    step: StepFn,
    finalize: FinalizeFn,
    column_count: ColumnCountFn,
    column_name: ColumnNameFn,
    column_text: ColumnTextFn,
    column_bytes: ColumnBytesFn,
    libversion: VersionFn,

    fn load(library: *Library) !Api {
        return .{
            .open_v2 = library.lookup(OpenV2Fn, "sqlite3_open_v2") orelse return error.SqliteSymbolMissing,
            .close_v2 = library.lookup(CloseFn, "sqlite3_close_v2") orelse return error.SqliteSymbolMissing,
            .errmsg = library.lookup(ErrorMsgFn, "sqlite3_errmsg") orelse return error.SqliteSymbolMissing,
            .prepare_v2 = library.lookup(PrepareFn, "sqlite3_prepare_v2") orelse return error.SqliteSymbolMissing,
            .step = library.lookup(StepFn, "sqlite3_step") orelse return error.SqliteSymbolMissing,
            .finalize = library.lookup(FinalizeFn, "sqlite3_finalize") orelse return error.SqliteSymbolMissing,
            .column_count = library.lookup(ColumnCountFn, "sqlite3_column_count") orelse return error.SqliteSymbolMissing,
            .column_name = library.lookup(ColumnNameFn, "sqlite3_column_name") orelse return error.SqliteSymbolMissing,
            .column_text = library.lookup(ColumnTextFn, "sqlite3_column_text") orelse return error.SqliteSymbolMissing,
            .column_bytes = library.lookup(ColumnBytesFn, "sqlite3_column_bytes") orelse return error.SqliteSymbolMissing,
            .libversion = library.lookup(VersionFn, "sqlite3_libversion") orelse return error.SqliteSymbolMissing,
        };
    }
};

/// A loaded SQLite shared library.
const Library = struct {
    const Windows = struct {
        module: std.os.windows.HMODULE,

        extern "kernel32" fn LoadLibraryW(lpLibFileName: std.os.windows.LPCWSTR) callconv(.winapi) ?std.os.windows.HMODULE;
        extern "kernel32" fn GetProcAddress(hModule: std.os.windows.HMODULE, lpProcName: std.os.windows.LPCSTR) callconv(.winapi) ?std.os.windows.FARPROC;
        extern "kernel32" fn FreeLibrary(hLibModule: std.os.windows.HMODULE) callconv(.winapi) std.os.windows.BOOL;

        fn open(allocator: Allocator, name: []const u8) !Windows {
            const name_z = try std.unicode.utf8ToUtf16LeAllocZ(allocator, name);
            defer allocator.free(name_z);
            const module = LoadLibraryW(name_z.ptr) orelse return error.LibraryNotFound;
            return .{ .module = module };
        }

        fn lookup(self: *Windows, comptime T: type, name: [:0]const u8) ?T {
            const proc = GetProcAddress(self.module, name) orelse return null;
            return @ptrCast(proc);
        }

        fn close(self: *Windows) void {
            _ = FreeLibrary(self.module);
        }
    };

    inner: if (builtin.os.tag == .windows) Windows else std.DynLib,

    fn openAny(allocator: Allocator) !Library {
        const candidates: []const []const u8 = if (builtin.os.tag == .windows)
            &.{ "winsqlite3.dll", "sqlite3.dll" }
        else if (builtin.os.tag == .macos)
            &.{ "libsqlite3.dylib", "/usr/lib/libsqlite3.dylib" }
        else
            &.{ "libsqlite3.so.0", "libsqlite3.so", "sqlite3" };

        for (candidates) |name| {
            if (open(allocator, name)) |library| return library else |_| {}
        }
        return error.SqliteNotAvailable;
    }

    fn open(allocator: Allocator, name: []const u8) !Library {
        if (builtin.os.tag == .windows) {
            return .{ .inner = try Windows.open(allocator, name) };
        }
        return .{ .inner = std.DynLib.open(name) catch return error.LibraryNotFound };
    }

    fn lookup(self: *Library, comptime T: type, name: [:0]const u8) ?T {
        return self.inner.lookup(T, name);
    }

    fn close(self: *Library) void {
        self.inner.close();
    }
};

/// An open SQLite database.
///
/// A `Sqlite` handle (and the `Database` that owns it) is intended for one
/// thread at a time.
pub const Sqlite = struct {
    allocator: Allocator,
    library: Library,
    api: Api,
    db: *anyopaque,
    last_error: ?[]u8 = null,

    /// Opens (or creates) the database at `path`. `":memory:"` gives an
    /// ephemeral private database.
    pub fn open(allocator: Allocator, path: []const u8) !*Sqlite {
        var library = try Library.openAny(allocator);
        const api = Api.load(&library) catch {
            library.close();
            return error.SqliteSymbolMissing;
        };
        errdefer library.close();

        const path_z = try allocator.dupeSentinel(u8, path, 0);
        defer allocator.free(path_z);

        var db: ?*anyopaque = null;
        const rc = api.open_v2(path_z.ptr, &db, OPEN_FLAGS, null);
        if (rc != SQLITE_OK or db == null) {
            if (db) |handle| _ = api.close_v2(handle);
            return error.SqliteOpenFailed;
        }

        const self = allocator.create(Sqlite) catch |err| {
            _ = api.close_v2(db.?);
            return err;
        };
        self.* = .{
            .allocator = allocator,
            .library = library,
            .api = api,
            .db = db.?,
        };
        return self;
    }

    pub fn close(self: *Sqlite) void {
        const allocator = self.allocator;
        _ = self.api.close_v2(self.db);
        self.library.close();
        self.freeLastError();
        allocator.destroy(self);
    }

    /// The most recent SQLite error message, or null.
    pub fn errorMessage(self: *const Sqlite) ?[]const u8 {
        return self.last_error;
    }

    pub fn version(self: *const Sqlite) []const u8 {
        return std.mem.span(self.api.libversion());
    }

    /// Runs one or more statements and discards any rows they return.
    pub fn exec(self: *Sqlite, sql: []const u8) !void {
        const allocator = self.allocator;
        const sql_z = try allocator.dupeSentinel(u8, sql, 0);
        defer allocator.free(sql_z);

        var cursor: [*:0]const u8 = sql_z.ptr;
        while (true) {
            var stmt: ?*anyopaque = null;
            var tail: ?[*:0]const u8 = null;
            const rc = self.api.prepare_v2(self.db, cursor, -1, &stmt, &tail);
            if (rc != SQLITE_OK) {
                self.setError();
                return error.SqliteQueryFailed;
            }
            if (stmt == null) break;

            while (true) {
                const step_rc = self.api.step(stmt);
                if (step_rc == SQLITE_DONE) break;
                if (step_rc != SQLITE_ROW) {
                    _ = self.api.finalize(stmt);
                    self.setError();
                    return error.SqliteQueryFailed;
                }
            }
            _ = self.api.finalize(stmt);

            if (tail == null) break;
            const consumed = @intFromPtr(tail.?) - @intFromPtr(sql_z.ptr);
            if (consumed >= sql.len) break;
            cursor = tail.?;
        }
    }

    /// Runs the first statement in `sql` and collects its rows as text.
    pub fn query(self: *Sqlite, sql: []const u8) !QueryResult {
        const allocator = self.allocator;
        const sql_z = try allocator.dupeSentinel(u8, sql, 0);
        defer allocator.free(sql_z);

        var stmt: ?*anyopaque = null;
        var tail: ?[*:0]const u8 = null;
        const rc = self.api.prepare_v2(self.db, sql_z.ptr, -1, &stmt, &tail);
        if (rc != SQLITE_OK) {
            self.setError();
            return error.SqliteQueryFailed;
        }
        if (stmt == null) return .{};
        defer _ = self.api.finalize(stmt);

        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const arena_allocator = arena.allocator();

        const column_count: usize = @intCast(@max(self.api.column_count(stmt), 0));
        const columns = try arena_allocator.alloc([]const u8, column_count);
        for (columns, 0..) |*column, i| {
            const name = self.api.column_name(stmt, @intCast(i));
            column.* = try arena_allocator.dupe(u8, std.mem.span(name));
        }

        var rows: std.ArrayList([][]const u8) = .empty;
        while (true) {
            const step_rc = self.api.step(stmt);
            if (step_rc == SQLITE_DONE) break;
            if (step_rc != SQLITE_ROW) {
                self.setError();
                return error.SqliteQueryFailed;
            }

            const row = try arena_allocator.alloc([]const u8, column_count);
            for (row, 0..) |*value, i| {
                const text = self.api.column_text(stmt, @intCast(i));
                const len: usize = @intCast(@max(self.api.column_bytes(stmt, @intCast(i)), 0));
                value.* = if (text) |bytes| try arena_allocator.dupe(u8, bytes[0..len]) else try arena_allocator.dupe(u8, "");
            }
            try rows.append(arena_allocator, row);
        }

        return .{
            .arena = arena,
            .columns = columns,
            .rows = try rows.toOwnedSlice(arena_allocator),
        };
    }

    fn setError(self: *Sqlite) void {
        self.freeLastError();
        const message = std.mem.span(self.api.errmsg(self.db));
        self.last_error = self.allocator.dupe(u8, message) catch null;
    }

    fn freeLastError(self: *Sqlite) void {
        if (self.last_error) |message| {
            self.allocator.free(message);
            self.last_error = null;
        }
    }
};

/// Rows are returned row-major as text; SQL `NULL` becomes an empty string.
pub const QueryResult = struct {
    arena: ?std.heap.ArenaAllocator = null,
    /// `rows[row][column]`.
    rows: [][][]const u8 = &.{},
    columns: [][]const u8 = &.{},

    pub fn deinit(self: *QueryResult) void {
        if (self.arena) |*arena| arena.deinit();
        self.* = .{};
    }
};
