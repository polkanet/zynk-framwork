const std = @import("std");

pub const Error = error{
    UnsupportedScheme,
    NotConnected,
    DriverNotImplemented,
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

    pub const Connection = union(enum) {
        none: void,
        sqlite: void,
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
        if (self.url) |url| self.allocator.free(url);
        self.url = null;
    }

    pub fn isConnected(self: *const Database) bool {
        return self.url != null;
    }

    /// Records a connection URL. The SQL drivers themselves are not shipped
    /// yet, so `query` and `exec` report `Error.DriverNotImplemented`.
    pub fn connect(self: *Database, url: []const u8) Error!void {
        const scheme = if (std.mem.indexOfScalar(u8, url, ':')) |i| url[0..i] else url;
        self.connection = if (std.mem.eql(u8, scheme, "sqlite") or std.mem.eql(u8, scheme, "file"))
            .{ .sqlite = {} }
        else if (std.mem.eql(u8, scheme, "postgres") or std.mem.eql(u8, scheme, "postgresql"))
            .{ .postgres = {} }
        else if (std.mem.eql(u8, scheme, "mysql"))
            .{ .mysql = {} }
        else
            return Error.UnsupportedScheme;

        if (self.url) |old| self.allocator.free(old);
        self.url = std.fmt.allocPrint(self.allocator, "{s}", .{url}) catch return Error.NotConnected;
    }

    pub fn query(self: *Database, sql: []const u8) !QueryResult {
        _ = sql;
        if (!self.isConnected()) return Error.NotConnected;
        return Error.DriverNotImplemented;
    }

    pub fn exec(self: *Database, sql: []const u8) !void {
        _ = sql;
        if (!self.isConnected()) return Error.NotConnected;
        return Error.DriverNotImplemented;
    }
};

pub const QueryResult = struct {
    rows: [][]const u8 = &.{},
    columns: [][]const u8 = &.{},

    pub fn deinit(self: *QueryResult) void {
        _ = self;
    }
};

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
