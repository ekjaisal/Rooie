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
const types = @import("../shared/types.zig");

pub const StreamState = types.StreamState;
const compaction_activity = @import("compaction_activity.zig");
const ActivityProjection = @import("activity_runtime.zig").ActivityProjection;

pub fn compactionClock(stream: StreamState, operation: compaction_activity.Operation) StreamState {
    return if (operation.origin == .manual)
        .{ .turn_started_ms = operation.started_at_ms }
    else
        stream;
}

pub fn compactionProjection(
    buf: []u8,
    snapshot: compaction_activity.Snapshot,
    stream: StreamState,
    now_ms: i64,
) ActivityProjection {
    const op = snapshot.operation orelse return .none;
    if (!op.visible(now_ms)) return .none;
    const label: []const u8 = switch (op.phase) {
        .preparing => "• Preparing compaction",
        .running => |stage| if (stage == .preparation) "• Preparing compaction" else "• Compacting",
        .stopping => "• Stopping compaction",
        .terminal => |feedback| return .{ .turn_thinking = .{
            .label = compactionFeedbackLabel(feedback),
            .tone = switch (feedback.outcome) {
                .failed => .danger,
                .busy => .warning,
                .succeeded, .no_op, .cancelled => .neutral,
            },
        } },
    };
    var out: std.Io.Writer = .fixed(buf);
    out.writeAll(label) catch return .{ .turn_thinking = .{ .label = label } };
    appendTurnElapsedSuffix(&out, compactionClock(stream, op), now_ms) catch {};
    return .{ .turn_thinking = .{ .label = out.buffered() } };
}

fn compactionFeedbackLabel(feedback: compaction_activity.Feedback) []const u8 {
    if (feedback.publication == .uncertain)
        return "Compaction could not confirm saved context. Reopen the session before retrying.";
    if (feedback.publication == .committed)
        return "Compaction saved context, but could not finish. Reopen the session before retrying.";
    if (feedback.outcome == .failed) {
        if (feedback.err) |err| {
            switch (err) {
                error.CompactionAuthenticationRejected => return "Compaction was not started. Check authentication and try /compact again.",
                error.ContextCapacityExceeded => return "Context is too large to compact. Choose a model with a larger context window.",
                else => {},
            }
        }
    }
    return switch (feedback.outcome) {
        .succeeded => "",
        .no_op => "No context to compact.",
        .busy => "Wait for the active work to finish before compacting context.",
        .cancelled => "Compaction cancelled. Try /compact again when ready.",
        .failed => if (feedback.stage == .preparation)
            "Compaction was not started. Try /compact again."
        else
            "Compaction failed. Try /compact again.",
    };
}

const ActivityPart = struct {
    count: usize,
    singular: []const u8,
    plural: []const u8,
    verb: []const u8,
};

fn streamStatusVerb(stream: StreamState) []const u8 {
    return switch (stream.last_activity_kind orelse return "thinking") {
        .list => "listing",
        .read => "reading",
        .write => "writing",
        .edit => "editing",
        .command => "running",
        .subagent => "delegating",
        .open => "opening",
        .ask => "asking",
    };
}

fn markedTurnPhaseLabel(phase: types.TurnPhase) []const u8 {
    return switch (phase) {
        .thinking => "• Thinking",
        .generating => "• Generating",
        .running, .waiting_for_subagent => "• Running",
    };
}

pub fn buildTurnLabel(buf: []u8, stream: StreamState, now_ms: i64) ?[]const u8 {
    if (stream.last_activity_kind != null) return null;
    var out: std.Io.Writer = .fixed(buf);
    const marked_phase = markedTurnPhaseLabel(stream.phase);
    out.writeAll(marked_phase) catch return marked_phase;
    appendTurnElapsedSuffix(&out, stream, now_ms) catch return out.buffered();
    appendTurnTokenSuffix(&out, stream) catch return out.buffered();
    return out.buffered();
}

pub const activity_blink_half_period_ms: i64 = 500;

fn turnClockNow(stream: StreamState, now_ms: i64) i64 {
    if (stream.waiting_since_ms > 0 and stream.waiting_since_ms < now_ms) {
        return stream.waiting_since_ms;
    }
    return now_ms;
}

pub fn activityBlinkVisible(stream: StreamState, now_ms: i64) ?bool {
    if (stream.turn_started_ms <= 0 or now_ms < stream.turn_started_ms) return null;
    if (stream.waiting_since_ms > 0) return true;
    const half_periods = @divTrunc(now_ms - stream.turn_started_ms, activity_blink_half_period_ms);
    return @mod(half_periods, 2) == 0;
}

fn appendTurnElapsedSuffix(writer: *std.Io.Writer, stream: StreamState, now_ms: i64) !void {
    if (stream.turn_started_ms <= 0 or now_ms < stream.turn_started_ms) return;
    const ms_per_second = 2 * activity_blink_half_period_ms;
    const seconds = @divTrunc(turnClockNow(stream, now_ms) - stream.turn_started_ms, ms_per_second);
    try writer.writeAll(" (");
    try writeElapsed(writer, seconds);
    try writer.writeByte(')');
}

fn writeElapsed(writer: *std.Io.Writer, seconds: i64) !void {
    const secs = @mod(seconds, 60);
    const total_minutes = @divTrunc(seconds, 60);
    const mins = @mod(total_minutes, 60);
    const hours = @divTrunc(total_minutes, 60);
    if (hours > 0) {
        try writer.print("{d}h{d}m{d}s", .{ hours, mins, secs });
    } else if (mins > 0) {
        try writer.print("{d}m{d}s", .{ mins, secs });
    } else {
        try writer.print("{d}s", .{secs});
    }
}

pub fn syncWaitingClock(stream: *StreamState, waiting: bool, now_ms: i64) void {
    if (waiting) {
        if (stream.active and stream.waiting_since_ms == 0) {
            stream.waiting_since_ms = now_ms;
        }
        return;
    }
    if (stream.waiting_since_ms == 0) return;
    const waited = now_ms - stream.waiting_since_ms;
    if (waited > 0 and stream.turn_started_ms > 0) {
        stream.turn_started_ms += waited;
    }
    stream.waiting_since_ms = 0;
}

const marker_indent = "  ";

pub fn buildCompletedTurnLabel(buf: []u8, stream: StreamState) []const u8 {
    const progress = stream.token_progress;
    if (progress.input_tokens == 0 and progress.output_tokens == 0) return marker_indent;
    var out: std.Io.Writer = .fixed(buf);
    out.writeAll(marker_indent) catch return marker_indent;
    writeTokenProgress(&out, progress) catch return out.buffered();
    return out.buffered();
}

pub fn buildProgressLabel(buf: []u8, stream: StreamState) ?[]const u8 {
    if (!stream.active) return null;
    return buildThinkingLabelFull(buf, stream);
}

fn buildThinkingLabelFull(buf: []u8, stream: StreamState) []const u8 {
    var out: std.Io.Writer = .fixed(buf);
    out.writeAll(streamStatusVerb(stream)) catch return streamStatusVerb(stream);
    const parts = activityParts(stream);
    if (!hasActivityParts(&parts)) {
        appendTurnTokenSuffix(&out, stream) catch return out.buffered();
        return out.buffered();
    }
    out.writeAll(" | ") catch return out.buffered();
    var first = true;
    for (parts) |part| {
        if (part.count == 0) continue;
        writeActivityPart(&out, &first, part) catch return out.buffered();
    }
    appendTurnTokenSuffix(&out, stream) catch return out.buffered();
    return out.buffered();
}

fn activityParts(stream: StreamState) [7]ActivityPart {
    return .{
        .{ .count = stream.read_count, .singular = "file", .plural = "files", .verb = "read" },
        .{ .count = stream.list_count, .singular = "directory", .plural = "directories", .verb = "listed" },
        .{ .count = stream.write_count, .singular = "file", .plural = "files", .verb = "wrote" },
        .{ .count = stream.edit_count, .singular = "file", .plural = "files", .verb = "edited" },
        .{ .count = stream.command_count, .singular = "command", .plural = "commands", .verb = "started" },
        .{ .count = stream.subagent_count, .singular = "subagent", .plural = "subagents", .verb = "created" },
        .{ .count = stream.open_count, .singular = "file", .plural = "files", .verb = "opened" },
    };
}

fn hasActivityParts(parts: []const ActivityPart) bool {
    for (parts) |part| {
        if (part.count > 0) return true;
    }
    return false;
}

fn writeActivityPart(writer: *std.Io.Writer, first: *bool, part: ActivityPart) !void {
    if (!first.*) try writer.writeAll(", ");
    first.* = false;
    try writer.print("{d} {s} {s}", .{ part.count, if (part.count == 1) part.singular else part.plural, part.verb });
}

pub fn formatTokenCountCompact(buf: []u8, tokens: u64) []const u8 {
    if (tokens < 1000) return std.fmt.bufPrint(buf, "{d}", .{tokens}) catch "0";
    const whole = tokens / 1000;
    const tenths = (tokens % 1000) / 100;
    if (whole < 10 and tenths > 0) {
        return std.fmt.bufPrint(buf, "{d}.{d}k", .{ whole, tenths }) catch "1k";
    }
    return std.fmt.bufPrint(buf, "{d}k", .{whole}) catch "1k";
}

fn writeTokenProgress(writer: *std.Io.Writer, progress: types.TurnTokenProgress) !void {
    var input_buf: [24]u8 = undefined;
    var output_buf: [24]u8 = undefined;
    try writer.print("(↑{s} ↓{s})", .{
        formatTokenCountCompact(&input_buf, progress.input_tokens),
        formatTokenCountCompact(&output_buf, progress.output_tokens),
    });
}

pub fn appendTokenProgressSuffix(writer: *std.Io.Writer, progress: types.TurnTokenProgress) !void {
    if (progress.input_tokens == 0 and progress.output_tokens == 0) return;
    try writer.writeByte(' ');
    try writeTokenProgress(writer, progress);
}

pub fn appendTurnTokenSuffix(writer: *std.Io.Writer, stream: StreamState) !void {
    try appendTokenProgressSuffix(writer, stream.token_progress);
}
