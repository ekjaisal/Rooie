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
const operation_control = @import("operation_control.zig");

pub fn check(io: std.Io, control: Control) error{ Cancelled, McpRequestTimedOut }!void {
    if (control.cancellation().cancelled()) return error.Cancelled;
    if (control.deadline) |deadline| {
        if (!std.Io.Clock.Timestamp.compare(std.Io.Clock.Timestamp.now(io, .awake), .lt, deadline)) return error.McpRequestTimedOut;
    }
}

pub const Control = struct {
    deadline: ?std.Io.Clock.Timestamp = null,
    startup_span_ms: ?u32 = null,
    cancel_flag: ?*std.atomic.Value(bool) = null,
    lifecycle_cancel_flag: ?*const std.atomic.Value(bool) = null,
    pub fn cancellation(self: Control) operation_control.CancellationSources {
        return .{ .caller = self.cancel_flag, .runtime = self.lifecycle_cancel_flag };
    }
    pub fn discoveryProbeAt(self: Control, now: std.Io.Clock.Timestamp) Control {
        const end = self.deadline orelse return self;
        const remaining = std.math.sub(i96, end.raw.nanoseconds, now.raw.nanoseconds) catch std.math.maxInt(i96);
        if (remaining <= 0) return self;
        var probe = self;
        probe.deadline = .{ .clock = end.clock, .raw = .{ .nanoseconds = now.raw.nanoseconds +| @divFloor(@max(remaining, 0), 2) } };
        return probe;
    }
    pub fn startAt(self: Control, now: std.Io.Clock.Timestamp, timeout_ms: u32) Control {
        var started = self.withStartupSpan(now, timeout_ms);
        if (started.deadline == null) started.deadline = startupDeadline(now, timeout_ms, null);
        return started;
    }
    pub fn withStartupSpan(self: Control, now: std.Io.Clock.Timestamp, timeout_ms: u32) Control {
        if (self.startup_span_ms != null) return self;
        var spanned = self;
        spanned.startup_span_ms = if (self.deadline) |deadline| millisUntil(now, deadline) else timeout_ms;
        return spanned;
    }
};

fn millisUntil(now: std.Io.Clock.Timestamp, deadline: std.Io.Clock.Timestamp) u32 {
    const remaining = std.math.sub(i96, deadline.raw.nanoseconds, now.raw.nanoseconds) catch
        return std.math.maxInt(u32);
    if (remaining <= 0) return 0;
    const millis = @divFloor(remaining +| (std.time.ns_per_ms - 1), std.time.ns_per_ms);
    return std.math.cast(u32, millis) orelse std.math.maxInt(u32);
}

pub fn startupTimeout(configured_timeout_ms: u32, override: ?std.Io.Duration) std.Io.Duration {
    return override orelse .{ .nanoseconds = @as(i96, configured_timeout_ms) * std.time.ns_per_ms };
}

pub fn startupDeadline(
    now: std.Io.Clock.Timestamp,
    configured_timeout_ms: u32,
    override: ?std.Io.Duration,
) std.Io.Clock.Timestamp {
    const duration = startupTimeout(configured_timeout_ms, override);
    const nanoseconds = std.math.add(i96, now.raw.nanoseconds, duration.nanoseconds) catch std.math.maxInt(i96);
    return .{ .clock = now.clock, .raw = .{ .nanoseconds = nanoseconds } };
}
