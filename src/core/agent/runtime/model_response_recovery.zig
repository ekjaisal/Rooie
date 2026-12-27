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

pub const default_max_provider_attempts: usize = 10;
pub const max_retry_after_seconds: u64 = 30;

const billable_retry_window_ns: u64 = 15 * 60 * std.time.ns_per_s;
const throttled_retry_delay_ns: u64 = 60 * std.time.ns_per_s;

pub const FailureCause = enum {
    connectivity_lost,
    transport_interrupted,
    response_interrupted,
    provider_stream_timeout,
    provider_unavailable,
    rate_limited,
    system_resumed,
    compaction_prepared,
    authentication,
    request_limit_reached,
    content_filter,
};

pub const Delivery = enum {
    definitely_unsent,
    possibly_sent,
};

pub const OutputEvidence = enum {
    none,
    partial,
};

pub const ToolEvidence = enum {
    none,
    proven_unexecuted,
    confirmed,
    uncertain,
};

pub const Progress = enum {
    unknown,
    advancing,
    stalled,
};

pub const AttemptState = struct {
    consumed: usize,
    limit: usize = default_max_provider_attempts,
};

pub const RetryPacingState = union(enum) {
    idle,
    implicit: struct {
        cause: FailureCause,
        attempt: usize,
    },
    fn afterFailure(
        self: RetryPacingState,
        cause: FailureCause,
        retry_after_seconds: ?u64,
    ) RetryPacingState {
        if (retry_after_seconds != null and retry_after_seconds.? > 0) return .idle;
        return switch (self) {
            .idle => .{ .implicit = .{ .cause = cause, .attempt = 1 } },
            .implicit => |previous| if (previous.cause == cause)
                .{ .implicit = .{
                    .cause = cause,
                    .attempt = previous.attempt +| 1,
                } }
            else
                .{ .implicit = .{ .cause = cause, .attempt = 1 } },
        };
    }
};

pub const Strategy = enum {
    retry_request,
    continue_response,
    regenerate_tool,
    continue_after_confirmed_tool,
    reconcile_tool,
    wait_for_connectivity,
    probe_liveness,
    pause,
    stop,
};

pub const RequiredAction = enum {
    none,
    continue_later,
    inspect_uncertain_tool,
    change_request,
    surface_stall,
};

pub const Evidence = struct {
    cause: FailureCause,
    delivery: Delivery,
    attempts: AttemptState,
    output: OutputEvidence = .none,
    tool: ToolEvidence = .none,
    pacing: RetryPacingState = .idle,
    retry_after_seconds: ?u64 = null,
    cancelled: bool = false,
    progress: Progress = .unknown,
    recovery_elapsed_ns: ?u64 = null,
};

pub const Decision = struct {
    strategy: Strategy,
    delay_ns: u64 = 0,
    next_pacing: RetryPacingState = .idle,
    reserve_provider_attempt: bool = false,
    required_action: RequiredAction = .none,
    throttled: bool = false,
    pub fn autoRecovers(self: Decision) bool {
        return self.reserve_provider_attempt or
            self.strategy == .wait_for_connectivity or
            self.strategy == .probe_liveness;
    }
};

pub noinline fn decide(evidence: Evidence) Decision {
    if (evidence.cancelled) return .{ .strategy = .stop };
    switch (evidence.cause) {
        .content_filter => return .{
            .strategy = .stop,
            .required_action = .change_request,
        },
        .request_limit_reached => return .{
            .strategy = .stop,
            .required_action = .continue_later,
        },
        else => {},
    }
    if (evidence.cause == .connectivity_lost) {
        const next_pacing = evidence.pacing.afterFailure(.connectivity_lost, null);
        const probe_attempt = switch (next_pacing) {
            .idle => 1,
            .implicit => |pacing| pacing.attempt,
        };
        return .{
            .strategy = .wait_for_connectivity,
            .delay_ns = connectivityProbeDelayNs(probe_attempt),
            .next_pacing = next_pacing,
            .required_action = .none,
        };
    }
    if (evidence.progress == .stalled) {
        return .{
            .strategy = .stop,
            .required_action = .surface_stall,
        };
    }
    if (evidence.cause == .provider_stream_timeout) {
        const next_pacing = evidence.pacing.afterFailure(.provider_stream_timeout, null);
        const probe_attempt = switch (next_pacing) {
            .idle => 1,
            .implicit => |pacing| pacing.attempt,
        };
        return .{
            .strategy = .probe_liveness,
            .delay_ns = retryDelayNs(probe_attempt),
            .next_pacing = next_pacing,
            .required_action = if (evidence.tool == .uncertain)
                .inspect_uncertain_tool
            else
                .none,
        };
    }
    const strategy: Strategy = if (evidence.delivery == .definitely_unsent)
        .retry_request
    else switch (evidence.tool) {
        .proven_unexecuted => .regenerate_tool,
        .confirmed => .continue_after_confirmed_tool,
        .uncertain => .reconcile_tool,
        .none => if (evidence.output == .partial)
            .continue_response
        else
            .retry_request,
    };
    const next_pacing = evidence.pacing.afterFailure(
        evidence.cause,
        evidence.retry_after_seconds,
    );
    const throttled = evidence.recovery_elapsed_ns orelse 0 > billable_retry_window_ns;
    const delay_ns = if (evidence.retry_after_seconds) |seconds| blk: {
        if (seconds == 0) break :blk switch (next_pacing) {
            .idle => unreachable,
            .implicit => |pacing| retryDelayNs(pacing.attempt),
        };
        const bounded_seconds: u64 = @min(seconds, max_retry_after_seconds);
        const hinted_ns = bounded_seconds * std.time.ns_per_s;
        break :blk if (throttled) @max(hinted_ns, throttled_retry_delay_ns) else hinted_ns;
    } else if (throttled)
        throttled_retry_delay_ns
    else switch (next_pacing) {
        .idle => unreachable,
        .implicit => |pacing| retryDelayNs(pacing.attempt),
    };
    return .{
        .strategy = strategy,
        .delay_ns = delay_ns,
        .next_pacing = next_pacing,
        .reserve_provider_attempt = true,
        .throttled = throttled,
    };
}

fn connectivityProbeDelayNs(attempt: usize) u64 {
    if (attempt <= 1) return std.time.ns_per_s;
    if (attempt == 2) return 2 * std.time.ns_per_s;
    return 5 * std.time.ns_per_s;
}

pub fn retryDelayNs(attempt: usize) u64 {
    if (attempt == 0) return 0;
    if (attempt == 1) return 250 * std.time.ns_per_ms;
    var seconds: u64 = 1;
    var current: usize = 2;
    while (current < attempt and seconds < max_retry_after_seconds) : (current += 1) {
        seconds = @min(seconds * 2, max_retry_after_seconds);
    }
    return seconds * std.time.ns_per_s;
}

pub fn shouldDisableFastRoute(
    fast_mode: bool,
    cause: FailureCause,
    replay_safe: bool,
) bool {
    return fast_mode and cause == .provider_unavailable and replay_safe;
}
