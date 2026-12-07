//! Minimal synchronization primitives that do not require an `Io` instance.
//!
//! `std.Io.Mutex` needs the `Io` interface to wait on, which middleware does
//! not receive, so small critical sections use a spinlock instead.

const std = @import("std");

pub const SpinLock = struct {
    locked: std.atomic.Value(bool) = .init(false),

    pub fn acquire(self: *SpinLock) void {
        while (self.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    pub fn release(self: *SpinLock) void {
        self.locked.store(false, .release);
    }
};
