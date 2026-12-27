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
const atomic_value = @import("atomic_value.zig");

pub fn monotonicMillis(io: std.Io) u64 {
    const now = std.Io.Clock.Timestamp.now(io, .awake);
    if (now.raw.nanoseconds <= 0) return 0;
    const milliseconds = @divFloor(now.raw.nanoseconds, std.time.ns_per_ms);
    return std.math.cast(u64, milliseconds) orelse std.math.maxInt(u64);
}

pub const CancellationState = enum {
    active,
    caller_cancelled,
    runtime_retired,
    caller_cancelled_and_runtime_retired,
    pub fn cancelled(self: CancellationState) bool {
        return self != .active;
    }
};

pub fn cancellationState(
    caller_cancelled: bool,
    runtime_retired: bool,
) CancellationState {
    if (caller_cancelled and runtime_retired) {
        return .caller_cancelled_and_runtime_retired;
    }
    if (caller_cancelled) return .caller_cancelled;
    if (runtime_retired) return .runtime_retired;
    return .active;
}

pub const CancellationSources = struct {
    caller: ?*const std.atomic.Value(bool) = null,
    runtime: ?*const std.atomic.Value(bool) = null,
    pub fn state(self: CancellationSources) CancellationState {
        return cancellationState(
            if (self.caller) |flag| flag.load(.acquire) else false,
            if (self.runtime) |flag| flag.load(.acquire) else false,
        );
    }
    pub fn cancelled(self: CancellationSources) bool {
        return self.state().cancelled();
    }
};

pub const DeadlineGate = struct {
    deadline_ms: atomic_value.Value(i64),
    pub fn init(deadline_ms: i64) DeadlineGate {
        return .{ .deadline_ms = .init(deadline_ms) };
    }
    pub fn pauseUntil(self: *DeadlineGate, deadline_ms: i64) void {
        self.deadline_ms.store(deadline_ms, .release);
    }
    pub fn resumeAt(self: *DeadlineGate, now_ms: i64, timeout_ms: u32) void {
        self.deadline_ms.store(resumedDeadlineMs(now_ms, timeout_ms), .release);
    }
    pub fn expired(self: *const DeadlineGate, now_ms: i64) bool {
        return now_ms >= self.deadline_ms.load(.acquire);
    }
    pub fn currentDeadlineMs(self: *const DeadlineGate) i64 {
        return self.deadline_ms.load(.acquire);
    }
};

fn resumedDeadlineMs(now_ms: i64, timeout_ms: u32) i64 {
    return std.math.add(i64, now_ms, timeout_ms) catch std.math.maxInt(i64);
}

pub fn timestampMillis(timestamp: std.Io.Clock.Timestamp) i64 {
    const milliseconds = @divFloor(timestamp.raw.nanoseconds, std.time.ns_per_ms);
    return std.math.cast(i64, milliseconds) orelse if (milliseconds < 0) std.math.minInt(i64) else std.math.maxInt(i64);
}

pub fn awakeMillis(io: std.Io) i64 {
    return timestampMillis(std.Io.Clock.Timestamp.now(io, .awake));
}

pub fn elicitationDeadline(io: std.Io) std.Io.Clock.Timestamp {
    return std.Io.Clock.Timestamp.fromNow(io, .{
        .clock = .awake,
        .raw = .fromMilliseconds(@import("mcp_contract.zig").default_elicitation_timeout_ms),
    });
}
