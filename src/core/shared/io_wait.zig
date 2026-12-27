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

const std = @import("std");

pub const CancelFlags = struct {
    primary: ?*const std.atomic.Value(bool) = null,
    secondary: ?*const std.atomic.Value(bool) = null,
    pub fn cancelled(self: CancelFlags) bool {
        if (self.primary) |flag| if (flag.load(.acquire)) return true;
        if (self.secondary) |flag| if (flag.load(.acquire)) return true;
        return false;
    }
};

pub const AcceptResult = struct {
    index: usize,
    stream: std.Io.net.Stream,
};

pub const AcceptFailure = struct {
    index: usize,
    err: anyerror,
};

pub const AcceptWait = union(enum) {
    accepted: AcceptResult,
    failed: AcceptFailure,
    timeout,
    cancelled,
};

const State = struct {
    streams: [2]?std.Io.net.Stream = .{ null, null },
};

const RawAccept = union(enum) {
    accepted: usize,
    failed: AcceptFailure,
};

const TimerOutcome = enum { timeout, cancelled };

const WaitResult = union(enum) {
    accept: RawAccept,
    timer: TimerOutcome,
};

fn acceptTask(
    io: std.Io,
    listener: *std.Io.net.Server,
    index: usize,
    state: *State,
) RawAccept {
    if (listener.accept(io)) |stream| {
        state.streams[index] = stream;
        return .{ .accepted = index };
    } else |err| {
        return .{ .failed = .{ .index = index, .err = err } };
    }
}

fn timerTask(io: std.Io, timeout_ms: u64, cancel: CancelFlags) TimerOutcome {
    var remaining: u64 = timeout_ms;
    while (remaining > 0) {
        if (cancel.cancelled()) return .cancelled;
        const chunk: u64 = @min(remaining, 25);
        std.Io.sleep(io, .{ .nanoseconds = chunk * std.time.ns_per_ms }, .awake) catch return .cancelled;
        remaining -= chunk;
    }
    if (cancel.cancelled()) return .cancelled;
    return .timeout;
}

pub fn acceptAny(
    io: std.Io,
    listeners: []const *std.Io.net.Server,
    timeout_ms: u64,
    cancel: CancelFlags,
) !AcceptWait {
    std.debug.assert(listeners.len >= 1 and listeners.len <= 2);
    if (cancel.cancelled()) return .cancelled;
    var state: State = .{};
    var buffer: [4]WaitResult = undefined;
    var select = std.Io.Select(WaitResult).init(io, &buffer);
    for (listeners, 0..) |listener, index| {
        try select.concurrent(.accept, acceptTask, .{ io, listener, index, &state });
    }
    try select.concurrent(.timer, timerTask, .{ io, timeout_ms, cancel });
    const first = select.await() catch |err| {
        select.cancelDiscard();
        closeSockets(io, &state, null);
        return err;
    };
    select.cancelDiscard();
    switch (first) {
        .timer => |outcome| {
            closeSockets(io, &state, null);
            return switch (outcome) {
                .timeout => .timeout,
                .cancelled => .cancelled,
            };
        },
        .accept => |raw| switch (raw) {
            .accepted => |index| {
                const stream = state.streams[index] orelse {
                    closeSockets(io, &state, null);
                    return .{ .failed = .{ .index = index, .err = error.ConnectionAborted } };
                };
                closeSockets(io, &state, index);
                state.streams[index] = null;
                return .{ .accepted = .{ .index = index, .stream = stream } };
            },
            .failed => |failure| {
                closeSockets(io, &state, null);
                return .{ .failed = failure };
            },
        },
    }
}

fn closeSockets(io: std.Io, state: *State, keep: ?usize) void {
    for (&state.streams, 0..) |*slot, index| {
        if (keep != null and keep.? == index) continue;
        if (slot.*) |*stream| {
            stream.close(io);
        }
        slot.* = null;
    }
}
