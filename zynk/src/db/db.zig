const std = @import("std");
const sqlite_mod = @import("sqlite.zig");

pub const Error = error{
    UnsupportedScheme,
    NotConnected,
    DriverNotImplemented,
    InvalidUrl,
    SqliteUnavailable,
};

/// Compatibility wrapper around an allocating writer, so the query builders can
/// append fragments and hand back an owned slice.
const SqlBuffer = struct {
    aw: std.Io.Writer.Allocating,

    fn init(allocator: std.mem.Allocator) SqlBuffer {
        return .{ .aw = .init(allocator) };
    }

    fn deinit(self: *SqlBuffer) void {
        self.aw.deinit();
    }

    fn appendSlice(self: *SqlBuffer, text: []const u8) !void {
        try self.aw.writer.writeAll(text);
    }

    fn writer(self: *SqlBuffer) *std.Io.Writer {
        return &self.aw.writer;
    }

    fn toOwnedSlice(self: *SqlBuffer) ![]u8 {
        return self.aw.toOwnedSlice();
    }
};

pub const Database = struct {
    allocator: std.mem.Allocator,
    connection: Connection,
    url: ?[]const u8 = null,
    connection_error: ?[]u8 = null,

    pub const Connection = union(enum) {
        none: void,
        sqlite: *sqlite_mod.Sqlite,
        postgres: void,
        mysql: void,
    };

    pub fn init(allocator: std.mem.Allocator) Database {
        return .{
            .allocator = allocator,
            .connection = .{ .none = {} },
        };
    }

    pub fn deinit(self: *Database) void {
        self.disconnect();
    }

    pub fn isConnected(self: *const Database) bool {
        return self.url != null;
    }

    /// Connects to `url`.
    ///
    /// `sqlite://` (and `file://`) open an embedded SQLite database through
    /// the system library. `postgres://` and `mysql://` are recognised but
    /// their drivers are not implemented yet; `query` and `exec` on them
    /// return `Error.DriverNotImplemented`.
    pub fn connect(self: *Database, url: []const u8) Error!void {
        const scheme = if (std.mem.indexOfScalar(u8, url, ':')) |i| url[0..i] else url;
        const kind: enum { sqlite, postgres, mysql } = if (std.mem.eql(u8, scheme, "sqlite") or std.mem.eql(u8, scheme, "file"))
            .sqlite
        else if (std.mem.eql(u8, scheme, "postgres") or std.mem.eql(u8, scheme, "postgresql"))
            .postgres
        else if (std.mem.eql(u8, scheme, "mysql"))
            .mysql
        else
            return Error.UnsupportedScheme;

        self.disconnect();

        const owned_url = std.fmt.allocPrint(self.allocator, "{s}", .{url}) catch return Error.NotConnected;
        errdefer self.allocator.free(owned_url);

        switch (kind) {
            .sqlite => {
                const path = sqlitePath(url);
                if (path.len == 0) return Error.InvalidUrl;
                const driver = sqlite_mod.Sqlite.open(self.allocator, path) catch |err| {
                    self.connection_error = std.fmt.allocPrint(self.allocator, "sqlite: {s}", .{@errorName(err)}) catch null;
                    return Error.SqliteUnavailable;
                };
                self.connection = .{ .sqlite = driver };
            },
            .postgres => self.connection = .{ .postgres = {} },
            .mysql => self.connection = .{ .mysql = {} },
        }

        self.url = owned_url;
    }

    /// Runs the first statement in `sql` and returns its rows.
    pub fn query(self: *Database, sql: []const u8) !QueryResult {
        switch (self.connection) {
            .none => return Error.NotConnected,
            .sqlite => |driver| return driver.query(sql),
            .postgres, .mysql => return Error.DriverNotImplemented,
        }
    }

    /// Runs one or more statements, discarding any rows.
    pub fn exec(self: *Database, sql: []const u8) !void {
        switch (self.connection) {
            .none => return Error.NotConnected,
            .sqlite => |driver| return driver.exec(sql),
            .postgres, .mysql => return Error.DriverNotImplemented,
        }
    }

    /// The last driver error, when the driver exposes one.
    pub fn lastErrorMessage(self: *const Database) ?[]const u8 {
        switch (self.connection) {
            .sqlite => |driver| if (driver.errorMessage()) |message| return message,
            else => {},
        }
        return self.connection_error;
    }

    fn disconnect(self: *Database) void {
        switch (self.connection) {
            .sqlite => |driver| driver.close(),
            else => {},
        }
        self.connection = .{ .none = {} };

        if (self.url) |url| self.allocator.free(url);
        self.url = null;
        if (self.connection_error) |message| self.allocator.free(message);
        self.connection_error = null;
    }
};

/// Extracts the filesystem path (or `:memory:`) from a sqlite URL.
fn sqlitePath(url: []const u8) []const u8 {
    const colon = std.mem.indexOfScalar(u8, url, ':') orelse return "";
    var rest = url[colon + 1 ..];
    if (std.mem.startsWith(u8, rest, "//")) rest = rest[2..];
    if (std.mem.indexOfScalar(u8, rest, '?')) |query_start| rest = rest[0..query_start];

    // `sqlite:///C:/data.db` means `C:/data.db` on Windows.
    if (rest.len >= 3 and rest[0] == '/' and std.ascii.isAlphabetic(rest[1]) and rest[2] == ':')
        rest = rest[1..];

    return rest;
}

pub const QueryResult = sqlite_mod.QueryResult;

pub const WhereClause = struct {
    column: []const u8,
    op: []const u8,
    value: []const u8,
};

pub const Direction = enum { asc, desc };

pub const OrderByField = struct {
    column: []const u8,
    direction: Direction,
};

pub const SelectQuery = struct {
    table: []const u8,
    fields: []const []const u8,
    allocator: std.mem.Allocator,
    where_clauses: std.ArrayList(WhereClause),
    order_by_fields: std.ArrayList(OrderByField),
    limit_val: ?u64 = null,

    fn init(allocator: std.mem.Allocator, table: []const u8, fields: []const []const u8) SelectQuery {
        return .{
            .table = table,
            .fields = fields,
            .allocator = allocator,
            .where_clauses = .empty,
            .order_by_fields = .empty,
        };
    }

    pub fn deinit(self: *SelectQuery) void {
        self.where_clauses.deinit(self.allocator);
        self.order_by_fields.deinit(self.allocator);
    }

    pub fn where(self: *SelectQuery, column: []const u8, op: []const u8, value: []const u8) !void {
        try self.where_clauses.append(self.allocator, .{ .column = column, .op = op, .value = value });
    }

    pub fn orderBy(self: *SelectQuery, column: []const u8, direction: []const u8) !void {
        const dir: Direction = if (std.ascii.eqlIgnoreCase(direction, "desc")) .desc else .asc;
        try self.order_by_fields.append(self.allocator, .{ .column = column, .direction = dir });
    }

    pub fn limit(self: *SelectQuery, val: u64) void {
        self.limit_val = val;
    }

    pub fn build(self: *const SelectQuery) ![]const u8 {
        var sql = SqlBuffer.init(self.allocator);
        defer sql.deinit();
        try sql.appendSlice("SELECT ");
        if (self.fields.len == 0) {
            try sql.appendSlice("*");
        } else {
            for (self.fields, 0..) |field, i| {
                if (i > 0) try sql.appendSlice(", ");
                try sql.appendSlice(field);
            }
        }
        try sql.appendSlice(" FROM ");
        try sql.appendSlice(self.table);

        if (self.where_clauses.items.len > 0) {
            try sql.appendSlice(" WHERE ");
            for (self.where_clauses.items, 0..) |clause, i| {
                if (i > 0) try sql.appendSlice(" AND ");
                try sql.appendSlice(clause.column);
                try sql.appendSlice(" ");
                try sql.appendSlice(clause.op);
                try sql.appendSlice(" ");
                try sql.appendSlice(clause.value);
            }
        }

        if (self.order_by_fields.items.len > 0) {
            try sql.appendSlice(" ORDER BY ");
            for (self.order_by_fields.items, 0..) |ob, i| {
                if (i > 0) try sql.appendSlice(", ");
                try sql.appendSlice(ob.column);
                try sql.appendSlice(if (ob.direction == .asc) " ASC" else " DESC");
            }
        }

        if (self.limit_val) |l| {
            try sql.appendSlice(" LIMIT ");
            try sql.writer().print("{d}", .{l});
        }

        return sql.toOwnedSlice();
    }
};

pub const InsertQuery = struct {
    table: []const u8,
    allocator: std.mem.Allocator,
    columns: std.ArrayList([]const u8),
    values: std.ArrayList([]const u8),
    returning_fields: []const []const u8 = &.{},

    fn init(allocator: std.mem.Allocator, table: []const u8) InsertQuery {
        return .{
            .table = table,
            .allocator = allocator,
            .columns = .empty,
            .values = .empty,
        };
    }

    pub fn deinit(self: *InsertQuery) void {
        self.columns.deinit(self.allocator);
        self.values.deinit(self.allocator);
    }

    pub fn set(self: *InsertQuery, columns: []const []const u8, vals: []const []const u8) !void {
        for (columns) |c| try self.columns.append(self.allocator, c);
        for (vals) |v| try self.values.append(self.allocator, v);
    }

    pub fn returning(self: *InsertQuery, fields: []const []const u8) *InsertQuery {
        self.returning_fields = fields;
        return self;
    }

    pub fn build(self: *const InsertQuery) ![]const u8 {
        var sql = SqlBuffer.init(self.allocator);
        defer sql.deinit();
        try sql.appendSlice("INSERT INTO ");
        try sql.appendSlice(self.table);

        if (self.columns.items.len > 0) {
            try sql.appendSlice(" (");
            for (self.columns.items, 0..) |col, i| {
                if (i > 0) try sql.appendSlice(", ");
                try sql.appendSlice(col);
            }
            try sql.appendSlice(") VALUES (");
            for (self.values.items, 0..) |val, i| {
                if (i > 0) try sql.appendSlice(", ");
                try sql.appendSlice(val);
            }
            try sql.appendSlice(")");
        } else {
            try sql.appendSlice(" DEFAULT VALUES");
        }

        if (self.returning_fields.len > 0) {
            try sql.appendSlice(" RETURNING ");
            for (self.returning_fields, 0..) |field, i| {
                if (i > 0) try sql.appendSlice(", ");
                try sql.appendSlice(field);
            }
        }

        return sql.toOwnedSlice();
    }
};

pub const UpdateQuery = struct {
    table: []const u8,
    allocator: std.mem.Allocator,
    sets: std.ArrayList(SetClause),
    where_clauses: std.ArrayList(WhereClause),
    returning_fields: []const []const u8 = &.{},

    pub const SetClause = struct {
        column: []const u8,
        value: []const u8,
    };

    fn init(allocator: std.mem.Allocator, table: []const u8) UpdateQuery {
        return .{
            .table = table,
            .allocator = allocator,
            .sets = .empty,
            .where_clauses = .empty,
        };
    }

    pub fn deinit(self: *UpdateQuery) void {
        self.sets.deinit(self.allocator);
        self.where_clauses.deinit(self.allocator);
    }

    pub fn set(self: *UpdateQuery, column: []const u8, value: []const u8) !void {
        try self.sets.append(self.allocator, .{ .column = column, .value = value });
    }

    pub fn where(self: *UpdateQuery, column: []const u8, op: []const u8, value: []const u8) !void {
        try self.where_clauses.append(self.allocator, .{ .column = column, .op = op, .value = value });
    }

    pub fn returning(self: *UpdateQuery, fields: []const []const u8) *UpdateQuery {
        self.returning_fields = fields;
        return self;
    }

    pub fn build(self: *const UpdateQuery) ![]const u8 {
        var sql = SqlBuffer.init(self.allocator);
        defer sql.deinit();
        try sql.appendSlice("UPDATE ");
        try sql.appendSlice(self.table);
        try sql.appendSlice(" SET ");

        for (self.sets.items, 0..) |s, i| {
            if (i > 0) try sql.appendSlice(", ");
            try sql.appendSlice(s.column);
            try sql.appendSlice(" = ");
            try sql.appendSlice(s.value);
        }

        if (self.where_clauses.items.len > 0) {
            try sql.appendSlice(" WHERE ");
            for (self.where_clauses.items, 0..) |clause, i| {
                if (i > 0) try sql.appendSlice(" AND ");
                try sql.appendSlice(clause.column);
                try sql.appendSlice(" ");
                try sql.appendSlice(clause.op);
                try sql.appendSlice(" ");
                try sql.appendSlice(clause.value);
            }
        }

        if (self.returning_fields.len > 0) {
            try sql.appendSlice(" RETURNING ");
            for (self.returning_fields, 0..) |field, i| {
                if (i > 0) try sql.appendSlice(", ");
                try sql.appendSlice(field);
            }
        }

        return sql.toOwnedSlice();
    }
};

pub const DeleteQuery = struct {
    table: []const u8,
    allocator: std.mem.Allocator,
    where_clauses: std.ArrayList(WhereClause),

    fn init(allocator: std.mem.Allocator, table: []const u8) DeleteQuery {
        return .{
            .table = table,
            .allocator = allocator,
            .where_clauses = .empty,
        };
    }

    pub fn deinit(self: *DeleteQuery) void {
        self.where_clauses.deinit(self.allocator);
    }

    pub fn where(self: *DeleteQuery, column: []const u8, op: []const u8, value: []const u8) !void {
        try self.where_clauses.append(self.allocator, .{ .column = column, .op = op, .value = value });
    }

    pub fn build(self: *const DeleteQuery) ![]const u8 {
        var sql = SqlBuffer.init(self.allocator);
        defer sql.deinit();
        try sql.appendSlice("DELETE FROM ");
        try sql.appendSlice(self.table);

        if (self.where_clauses.items.len > 0) {
            try sql.appendSlice(" WHERE ");
            for (self.where_clauses.items, 0..) |clause, i| {
                if (i > 0) try sql.appendSlice(" AND ");
                try sql.appendSlice(clause.column);
                try sql.appendSlice(" ");
                try sql.appendSlice(clause.op);
                try sql.appendSlice(" ");
                try sql.appendSlice(clause.value);
            }
        }

        return sql.toOwnedSlice();
    }
};

pub const QueryBuilder = struct {
    table: []const u8,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, table: []const u8) QueryBuilder {
        return .{ .table = table, .allocator = allocator };
    }

    pub fn deinit(self: *QueryBuilder) void {
        _ = self;
    }

    pub fn select(self: *const QueryBuilder, fields: []const []const u8) SelectQuery {
        return SelectQuery.init(self.allocator, self.table, fields);
    }

    pub fn insert(self: *const QueryBuilder) InsertQuery {
        return InsertQuery.init(self.allocator, self.table);
    }

    pub fn update(self: *const QueryBuilder) UpdateQuery {
        return UpdateQuery.init(self.allocator, self.table);
    }

    pub fn delete(self: *const QueryBuilder) DeleteQuery {
        return DeleteQuery.init(self.allocator, self.table);
    }
};
