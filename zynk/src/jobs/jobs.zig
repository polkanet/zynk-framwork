//! Background and scheduled jobs.
//!
//! A `Scheduler` owns one worker thread. Jobs are registered with `every` or
//! `after`, then `start` begins running them. The worker sleeps in short
//! intervals, so `stop` returns within `Config.poll_interval_ms` (100 ms by
//! default) even when no jobs are due.
//!
//! The allocator passed to `init` is used from the worker thread; it must be
//! thread-safe (for example `std.heap.smp_allocator`).

const std = @import("std");
const sync = @import("../core/sync.zig");

/// State handed to a job on each run.
pub const JobContext = struct {
    name: []const u8,
    allocator: std.mem.Allocator,
    /// Number of completed runs before this one, starting at 0.
    runs: u64,
};

pub const JobFn = *const fn (*JobContext) anyerror!void;

const Job = struct {
    name: []u8,
    function: JobFn,
    interval_ms: i64,
    next_due_ms: i64,
    runs: u64 = 0,
};

pub const Config = struct {
    /// Longest idle sleep. Also bounds `stop` latency.
    poll_interval_ms: u64 = 100,
};

pub const Stats = struct {
    /// Completed runs, including jobs that returned an error.
    runs: u64,
    /// Runs that returned an error.
    errors: u64,
};

pub const Scheduler = struct {
    allocator: std.mem.Allocator,
    config: Config,
    jobs: std.ArrayList(Job),
    lock: sync.SpinLock = .{},
    running: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    run_count: std.atomic.Value(u64) = .init(0),
    error_count: std.atomic.Value(u64) = .init(0),

    pub fn init(allocator: std.mem.Allocator, config: Config) Scheduler {
        return .{
            .allocator = allocator,
            .config = config,
            .jobs = .empty,
        };
    }

    /// Stops the worker (if started) and frees all jobs.
    pub fn deinit(self: *Scheduler) void {
        self.stop();
        for (self.jobs.items) |job| self.allocator.free(job.name);
        self.jobs.deinit(self.allocator);
    }

    /// Runs `function` every `interval_ms` milliseconds, starting one interval
    /// from now.
    pub fn every(self: *Scheduler, name: []const u8, interval_ms: u64, function: JobFn) !void {
        if (interval_ms == 0) return error.InvalidInterval;
        try self.add(name, interval_ms, interval_ms, function);
    }

    /// Runs `function` once after `delay_ms` milliseconds.
    pub fn after(self: *Scheduler, name: []const u8, delay_ms: u64, function: JobFn) !void {
        try self.add(name, delay_ms, 0, function);
    }

    fn add(self: *Scheduler, name: []const u8, delay_ms: u64, interval_ms: u64, function: JobFn) !void {
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);

        const job: Job = .{
            .name = owned_name,
            .function = function,
            .interval_ms = @intCast(interval_ms),
            .next_due_ms = nowMs() + @as(i64, @intCast(delay_ms)),
        };

        self.lock.acquire();
        defer self.lock.release();
        try self.jobs.append(self.allocator, job);
    }

    pub fn start(self: *Scheduler) !void {
        if (self.running.load(.acquire)) return error.AlreadyStarted;

        self.running.store(true, .release);
        self.thread = std.Thread.spawn(.{}, worker, .{self}) catch |err| {
            self.running.store(false, .release);
            return err;
        };
    }

    /// Signals the worker and waits for the current job, if any, to finish.
    /// Must not be called from inside a job.
    pub fn stop(self: *Scheduler) void {
        if (!self.running.swap(false, .acq_rel)) return;
        if (self.thread) |thread| {
            thread.join();
            self.thread = null;
        }
    }

    pub fn isRunning(self: *const Scheduler) bool {
        return self.running.load(.acquire);
    }

    pub fn stats(self: *const Scheduler) Stats {
        return .{
            .runs = self.run_count.load(.monotonic),
            .errors = self.error_count.load(.monotonic),
        };
    }

    fn worker(self: *Scheduler) void {
        var threaded = std.Io.Threaded.init(self.allocator, .{});
        defer threaded.deinit();
        const io = threaded.io();

        while (self.running.load(.acquire)) {
            const now = nowMs();
            const due = self.nextDue();
            if (due) |next| {
                if (next <= now) {
                    self.runDue(now);
                    continue;
                }
                const wait_ms = @min(next - now, @as(i64, @intCast(self.config.poll_interval_ms)));
                sleepMs(io, @intCast(@max(wait_ms, 1)));
            } else {
                sleepMs(io, self.config.poll_interval_ms);
            }
        }
    }

    fn nextDue(self: *Scheduler) ?i64 {
        self.lock.acquire();
        defer self.lock.release();

        var next: ?i64 = null;
        for (self.jobs.items) |job| {
            if (next == null or job.next_due_ms < next.?) next = job.next_due_ms;
        }
        return next;
    }

    fn runDue(self: *Scheduler, now: i64) void {
        var selected: ?Job = null;
        var selected_index: usize = 0;

        self.lock.acquire();
        for (self.jobs.items, 0..) |job, index| {
            if (job.next_due_ms <= now and (selected == null or job.next_due_ms < selected.?.next_due_ms)) {
                selected = job;
                selected_index = index;
            }
        }

        if (selected) |job| {
            if (job.interval_ms > 0) {
                self.jobs.items[selected_index].next_due_ms = now + job.interval_ms;
                self.jobs.items[selected_index].runs += 1;
            } else {
                selected = self.jobs.orderedRemove(selected_index);
            }
        }
        self.lock.release();

        const job = selected orelse return;

        var context: JobContext = .{
            .name = job.name,
            .allocator = self.allocator,
            .runs = job.runs,
        };
        job.function(&context) catch |err| {
            _ = self.error_count.fetchAdd(1, .monotonic);
            std.debug.print("Background job '{s}' failed: {}\n", .{ job.name, err });
        };
        _ = self.run_count.fetchAdd(1, .monotonic);

        // A one-shot job was removed from the list above, so this task owns
        // its name. Recurring jobs keep theirs in the list.
        if (job.interval_ms == 0) self.allocator.free(job.name);
    }
};

fn sleepMs(io: std.Io, ms: u64) void {
    io.sleep(std.Io.Duration.fromMilliseconds(@intCast(ms)), .awake) catch {};
}

fn nowMs() i64 {
    return std.Io.Clock.awake.now(std.Io.Threaded.global_single_threaded.io()).toMilliseconds();
}

var test_runs: std.atomic.Value(u64) = .init(0);
var test_errors: std.atomic.Value(u64) = .init(0);

fn bumpRuns(_: *JobContext) !void {
    _ = test_runs.fetchAdd(1, .monotonic);
}

fn failOnce(_: *JobContext) !void {
    _ = test_errors.fetchAdd(1, .monotonic);
    return error.Boom;
}

fn waitFor(counter: *std.atomic.Value(u64), target: u64) void {
    var waited: usize = 0;
    while (counter.load(.acquire) < target and waited < 300) : (waited += 1) {
        std.testing.io.sleep(std.Io.Duration.fromMilliseconds(5), .awake) catch {};
    }
}

fn waitForRuns(scheduler: *const Scheduler, target: u64) void {
    var waited: usize = 0;
    while (scheduler.stats().runs < target and waited < 300) : (waited += 1) {
        std.testing.io.sleep(std.Io.Duration.fromMilliseconds(5), .awake) catch {};
    }
}

test "scheduler runs one-shot jobs" {
    const allocator = std.testing.allocator;
    test_runs.store(0, .monotonic);

    var scheduler = Scheduler.init(allocator, .{});
    defer scheduler.deinit();

    try scheduler.after("once", 0, bumpRuns);
    try scheduler.start();
    waitForRuns(&scheduler, 1);

    try std.testing.expectEqual(@as(u64, 1), test_runs.load(.acquire));
    try std.testing.expectEqual(@as(u64, 1), scheduler.stats().runs);
    try std.testing.expect(scheduler.isRunning());
}

test "scheduler runs recurring jobs and stops" {
    const allocator = std.testing.allocator;
    test_runs.store(0, .monotonic);

    var scheduler = Scheduler.init(allocator, .{ .poll_interval_ms = 20 });
    defer scheduler.deinit();

    try scheduler.every("tick", 10, bumpRuns);
    try scheduler.start();
    waitFor(&test_runs, 2);
    scheduler.stop();

    try std.testing.expect(test_runs.load(.acquire) >= 2);
    try std.testing.expect(!scheduler.isRunning());
}

test "scheduler records job errors and keeps running" {
    const allocator = std.testing.allocator;
    test_errors.store(0, .monotonic);

    var scheduler = Scheduler.init(allocator, .{});
    defer scheduler.deinit();

    try scheduler.after("bad", 0, failOnce);
    try scheduler.start();

    var waited: usize = 0;
    while (scheduler.stats().errors == 0 and waited < 300) : (waited += 1) {
        std.testing.io.sleep(std.Io.Duration.fromMilliseconds(5), .awake) catch {};
    }

    try std.testing.expectEqual(@as(u64, 1), test_errors.load(.acquire));
    try std.testing.expectEqual(@as(u64, 1), scheduler.stats().errors);
    try std.testing.expect(scheduler.isRunning());
}

test "scheduler rejects a zero interval" {
    var scheduler = Scheduler.init(std.testing.allocator, .{});
    defer scheduler.deinit();

    try std.testing.expectError(error.InvalidInterval, scheduler.every("never", 0, bumpRuns));
}
