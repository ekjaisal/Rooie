//! Copyright © 2026 Jaisal E. K.
//!
//! This program is free software: you can redistribute it and/or modify it
//! under the terms of the GNU Affero General Public License as published
//! by the Free Software Foundation, either version 3 of the License, or
//! (at your option) any later version.
//!
//! This program is distributed in the hope that it will be useful,
//! but WITHOUT ANY WARRANTY; without even the implied warranty of
//! MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//! GNU Affero General Public License for more details.
//!
//! You should have received a copy of the GNU Affero General Public License
//! along with this program. If not, see <https://www.gnu.org/licenses/>.
//!
//! Portions derived from fx (https://github.com/vercel-labs/fx) are under
//! the Apache License, Version 2.0.
//! Copyright © 2025 Vercel, Inc. and fx contributors
//! Modified in 2026 by Jaisal E. K. for Rooie

const std = @import("std");
const io_mod = @import("../shared/io.zig");
const streamable_http = @import("streamable_http.zig");

const operation_poll_ns: u64 = std.time.ns_per_ms;

pub fn rwSharedUntil(
    lock: *std.Io.RwLock,
    deadline: std.Io.Clock.Timestamp,
    cancel_flag: ?*std.atomic.Value(bool),
) !void {
    return lockControlled(.rw_shared, lock, OperationControl.init(deadline, cancel_flag));
}

pub fn rwUntil(
    lock: *std.Io.RwLock,
    deadline: std.Io.Clock.Timestamp,
    cancel_flag: ?*std.atomic.Value(bool),
) !void {
    return lockControlled(.rw_exclusive, lock, OperationControl.init(deadline, cancel_flag));
}

pub fn mutexUntil(
    mutex: *std.Io.Mutex,
    deadline: std.Io.Clock.Timestamp,
    cancel_flag: ?*std.atomic.Value(bool),
) !void {
    return lockControlled(.mutex, mutex, OperationControl.init(deadline, cancel_flag));
}

pub fn rwSharedWithControl(lock: *std.Io.RwLock, control: streamable_http.Control) !void {
    return lockControlled(.rw_shared, lock, TransportControl{ .value = control });
}

pub fn mutexWithControl(mutex: *std.Io.Mutex, control: streamable_http.Control) !void {
    return lockControlled(.mutex, mutex, TransportControl{ .value = control });
}

pub fn checkOperation(
    io: std.Io,
    deadline: std.Io.Clock.Timestamp,
    cancel_flag: ?*std.atomic.Value(bool),
) !void {
    return (OperationControl{ .io = io, .deadline = deadline, .cancel_flag = cancel_flag }).check();
}

const LockKind = enum { rw_shared, rw_exclusive, mutex };

const OperationControl = struct {
    io: std.Io,
    deadline: std.Io.Clock.Timestamp,
    cancel_flag: ?*std.atomic.Value(bool),
    fn init(
        deadline: std.Io.Clock.Timestamp,
        cancel_flag: ?*std.atomic.Value(bool),
    ) OperationControl {
        return .{ .io = io_mod.getIo(), .deadline = deadline, .cancel_flag = cancel_flag };
    }
    fn check(self: OperationControl) !void {
        if (self.cancel_flag) |flag| {
            if (flag.load(.acquire)) return error.Cancelled;
        }
        const now = std.Io.Clock.Timestamp.now(self.io, .awake);
        if (!std.Io.Clock.Timestamp.compare(now, .lt, self.deadline)) {
            return error.McpRequestTimedOut;
        }
    }
};

const TransportControl = struct {
    value: streamable_http.Control,
    fn check(self: TransportControl) !void {
        if (self.value.cancellation().cancelled()) return error.Cancelled;
        const now = std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake);
        if (!std.Io.Clock.Timestamp.compare(now, .lt, self.value.deadline)) {
            return error.McpRequestTimedOut;
        }
    }
};

fn lockControlled(comptime kind: LockKind, lock: anytype, control: anytype) !void {
    const io = io_mod.getIo();
    while (!tryLock(kind, lock, io)) {
        try control.check();
        io_mod.sleep(operation_poll_ns);
    }
    control.check() catch |err| {
        unlock(kind, lock, io);
        return err;
    };
}

fn tryLock(comptime kind: LockKind, lock: anytype, io: std.Io) bool {
    if (kind == .rw_shared) return lock.tryLockShared(io);
    if (kind == .rw_exclusive) return lock.tryLock(io);
    return lock.tryLock();
}

fn unlock(comptime kind: LockKind, lock: anytype, io: std.Io) void {
    if (kind == .rw_shared) return lock.unlockShared(io);
    return lock.unlock(io);
}
