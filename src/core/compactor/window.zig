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
const settings = @import("settings.zig");
const history_range = @import("../shared/history_range.zig");
const token_estimate = @import("../shared/token_estimate.zig");
const model_capabilities = @import("../config/model_capabilities.zig");
const model_provider = @import("../config/model_provider.zig");
const trace = @import("trace.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const types = @import("../shared/types.zig");

const Allocator = std.mem.Allocator;
const HistoryTurn = types.HistoryTurn;

const after_percent: usize = 20;

const max_kept_turns: usize = 4;

const no_progress_percent: usize = 90;
const regrowth_percent: usize = 10;
const max_no_progress_compactions: usize = 3;

pub const Size = struct {
    compact_at_tokens: ?usize,
    usable_tokens: ?usize,
    request_tokens: ?usize = null,
    fixed_tokens: ?usize = null,
    correction: ?Correction = null,
    overflow: bool = false,
    pub const Correction = struct { estimated: usize, measured: usize };
    fn estimate(self: Size, tokens: usize) usize {
        const correction = self.correction orelse return tokens;
        if (correction.estimated == 0 or correction.measured == 0 or tokens == std.math.maxInt(usize)) return tokens;
        return std.math.cast(usize, @as(u128, tokens) * correction.estimated / correction.measured) orelse std.math.maxInt(usize);
    }
    pub fn of(capabilities: model_capabilities.Capabilities, percent: u8) Size {
        return .{
            .compact_at_tokens = compactAtTokens(capabilities, percent),
            .usable_tokens = usableInputTokens(capabilities),
        };
    }
    pub fn summaryRequestTokens(self: Size) usize {
        var room = self.usable_tokens orelse std.math.maxInt(usize);
        if (self.overflow) if (self.request_tokens) |rejected| {
            room = @min(room, rejected / 4 * 3);
        };
        return self.estimate(room);
    }
    pub fn roomAfterConversation(self: Size) ?usize {
        const usable = self.usable_tokens orelse return null;
        const conversation = self.request_tokens orelse return null;
        if (self.overflow or conversation >= usable) return null;
        return self.estimate(usable - conversation);
    }
    pub fn afterTokens(self: Size) usize {
        const point = self.compact_at_tokens orelse self.request_tokens orelse return std.math.maxInt(usize);
        var after = point / 2;
        if (self.usable_tokens) |usable| after = @min(after, percentOf(usable, after_percent));
        if (self.overflow) if (self.request_tokens) |rejected| {
            after = @min(after, percentOf(rejected, after_percent));
        };
        return after;
    }
    fn conversationTokens(self: Size) usize {
        const after = self.afterTokens();
        if (after == std.math.maxInt(usize)) return after;
        const fixed = self.fixed_tokens orelse after / 2;
        return self.estimate(@max(after -| fixed, after / 4));
    }
    pub fn compactedTokens(self: Size, kept_used: usize) usize {
        return self.compactedTextTokens() -| kept_used;
    }
    pub fn compactedTextTokens(self: Size) usize {
        const limit = self.afterLimit();
        if (limit == std.math.maxInt(usize)) return limit;
        return self.estimate(self.compactedRoom(limit));
    }
    pub fn duePoint(self: Size) ?usize {
        const at = self.compact_at_tokens orelse return null;
        const usable = self.usable_tokens orelse return at;
        const fixed = self.fixed_tokens orelse return at;
        if (fixed >= usable) return at;
        const share = (@as(u128, at) * (usable - fixed) + usable - 1) / usable;
        return std.math.cast(usize, fixed + share) orelse std.math.maxInt(usize);
    }
    fn afterLimit(self: Size) usize {
        var limit = self.duePoint() orelse self.request_tokens orelse return std.math.maxInt(usize);
        if (self.overflow) if (self.request_tokens) |rejected| {
            limit = @min(limit, rejected);
        };
        return limit;
    }
    fn compactedRoom(self: Size, limit: usize) usize {
        const half = limit / 2;
        const fixed = self.fixed_tokens orelse half / 4;
        return @max(half -| fixed, half / 4);
    }
    pub fn keptTokens(self: Size) usize {
        if (self.overflow) return self.conversationTokens();
        const limit = self.afterLimit();
        if (limit == std.math.maxInt(usize)) return limit;
        const fixed = self.fixed_tokens orelse limit / 8;
        return self.estimate(limit -| fixed -| self.compactedRoom(limit));
    }
    pub fn due(self: Size) bool {
        const point = self.duePoint() orelse return false;
        const request = self.request_tokens orelse return false;
        return request >= point;
    }
    fn required(self: Size) bool {
        const request = self.request_tokens orelse return self.overflow;
        return self.overflow or request > (self.usable_tokens orelse std.math.maxInt(usize));
    }
    fn windowKnown(self: Size) bool {
        return self.compact_at_tokens != null or self.usable_tokens != null or self.request_tokens != null or self.overflow;
    }
};

pub const Next = enum {
    send,
    compact,
    hold,
    stop,
};

pub const Headway = struct {
    no_progress: usize = 0,
    before_tokens: ?usize = null,
    hold_until_tokens: ?usize = null,
    sent_tokens: ?usize = null,

    pub fn sent(self: Headway, request_tokens: usize) Headway {
        var after = self;
        after.sent_tokens = request_tokens;
        return after;
    }

    pub fn compacted(self: Headway, request_tokens: usize) Headway {
        var after = self;
        after.before_tokens = self.sent_tokens orelse request_tokens;
        return after;
    }

    pub fn measured(self: Headway, after_tokens: usize, size: Size) Headway {
        const before = self.before_tokens orelse return self;
        var after = self;
        after.before_tokens = null;
        if (@as(u128, after_tokens) * 100 < @as(u128, before) * no_progress_percent) {
            after.hold_until_tokens = null;
            return after;
        }
        after.no_progress += 1;
        const regrowth = if (size.usable_tokens) |usable| size.estimate(percentOf(usable, regrowth_percent)) else 0;
        after.hold_until_tokens = after_tokens +| regrowth;
        return after;
    }

    pub fn next(self: Headway, size: Size, request_tokens: usize, forced: bool) Next {
        if (forced) return .compact;
        if (!size.due()) return .send;
        if (self.hold_until_tokens) |until| {
            if (request_tokens < until and !size.required()) return .hold;
        }
        if (self.no_progress >= max_no_progress_compactions) return .stop;
        return .compact;
    }
};

fn compactAtTokens(capabilities: model_capabilities.Capabilities, percent: u8) ?usize {
    const usable = usableInputTokens(capabilities) orelse return null;
    return percentOf(usable, @min(settings.max_percent, @max(settings.min_percent, percent)));
}

fn percentOf(tokens: usize, percent: usize) usize {
    return tokens / 100 * percent + tokens % 100 * percent / 100;
}

fn usableInputTokens(capabilities: model_capabilities.Capabilities) ?usize {
    const context_window = capabilities.context_window orelse return null;
    const context_tokens: usize = @intCast(context_window);
    const output_tokens: usize = model_capabilities.requestOutputTokens(capabilities) orelse
        replyRoomWithoutOutputLimit(context_window);
    return context_tokens - output_tokens;
}

fn replyRoomWithoutOutputLimit(context_window: u32) usize {
    return @min(65_536, @as(usize, context_window / 8));
}

const textTokens = token_estimate.textTokens;

const Recent = struct { cut: types.ContextHistoryCut, tokens: usize = 0 };

fn selectRecentContext(
    history: []const HistoryTurn,
    target: usize,
    input_capacity: ?usize,
    provider: ?model_provider.ProviderSelection,
    max_turns: usize,
) Recent {
    var raw_count = history_range.rawHistoryTurnCount(history);
    var selected = Recent{ .cut = .{ .turns = raw_count } };
    var total: usize = 0;
    var selected_any = false;
    var turns_used: usize = 0;
    var index = history.len;
    history_scan: while (index > 0) {
        index -= 1;
        const turn = history[index];
        if (turn == .compacted_summary) continue;
        if (selected_any and turns_used >= max_turns) break;
        raw_count -= 1;
        const user = switch (turn) {
            .assistant => |entry| entry.user.text,
            .interrupted => |entry| entry.user.text,
            .compacted_summary => unreachable,
        };
        const reply = switch (turn) {
            .assistant => |entry| entry.assistant,
            .interrupted => |entry| entry.assistant orelse "",
            .compacted_summary => unreachable,
        };
        const execution = switch (turn) {
            .assistant => |entry| entry.execution,
            .interrupted => |entry| entry.execution,
            .compacted_summary => unreachable,
        };
        const replay = switch (turn) {
            .assistant => |entry| entry.provider_replay,
            .interrupted => null,
            .compacted_summary => unreachable,
        };
        var base = textTokens(user) +| textTokens(reply) +| replay_tokens(replay, provider) +| 8;
        var steering_index = execution.steering.len;
        var step_index = execution.tool_steps.len;
        if (step_index == 0) {
            for (execution.steering) |entry| {
                base +|= textTokens(entry.text);
                if (entry.assistant_prefix) |prefix| base +|= textTokens(prefix);
            }
            if (input_capacity) |capacity| {
                if (!selected_any and base >= capacity) break :history_scan;
            }
            if (selected_any and (raw_count == 0 or total +| base > target)) break;
            total +|= base;
            selected = .{ .cut = .{ .turns = raw_count }, .tokens = total };
            selected_any = true;
            turns_used += 1;
            continue;
        }
        var turn_counted = false;
        while (step_index > 0) {
            step_index -= 1;
            var cost = base +| executionStepTokens(execution.tool_steps[step_index], provider);
            var next_steering = steering_index;
            while (next_steering > 0 and execution.steering[next_steering - 1].after_tool_step_count >= step_index) {
                next_steering -= 1;
                cost +|= textTokens(execution.steering[next_steering].text);
                if (execution.steering[next_steering].assistant_prefix) |prefix| cost +|= textTokens(prefix);
            }
            if (!selected_any and cost > target) break :history_scan;
            if (input_capacity) |capacity| {
                if (!selected_any and cost >= capacity) break :history_scan;
            }
            if (selected_any and ((raw_count == 0 and step_index == 0) or total +| cost > target)) return selected;
            total +|= cost;
            selected = .{ .cut = .{ .turns = raw_count, .tool_steps = step_index, .steering = next_steering }, .tokens = total };
            selected_any = true;
            if (!turn_counted) turns_used += 1;
            turn_counted = true;
            steering_index = next_steering;
            base = 0;
        }
    }
    return selected;
}

fn replay_tokens(replay: ?types.ProviderReplay, provider: ?model_provider.ProviderSelection) usize {
    const value = replay orelse return 0;
    if (provider) |route| if (!value.matches(route)) return 0;
    return textTokens(value.parts_json);
}

fn executionStepTokens(step: types.ToolExecutionStep, provider: ?model_provider.ProviderSelection) usize {
    var total: usize = 8 +| replay_tokens(step.provider_replay, provider);
    if (step.assistant) |text| total +|= textTokens(text);
    for (step.tool_calls) |call| {
        total +|= textTokens(call.id) +| textTokens(call.name) +| textTokens(call.arguments_json) +| 8;
    }
    for (step.tool_results) |result| {
        total +|= textTokens(result.tool_call_id) +| textTokens(result.tool_name) +| textTokens(result.output) +| 8;
    }
    return total;
}

pub const Window = struct {
    earlier: ?[]const u8,
    older: []HistoryTurn,
    retained_history: []HistoryTurn,
    kept: []HistoryTurn,
    cut: types.ContextHistoryCut,
    kept_tokens: usize,
    kept_used: usize = 0,
    pub fn splitsLastTurn(self: Window) bool {
        return self.older.len > 0 and (self.cut.tool_steps > 0 or self.cut.steering > 0);
    }
};

pub fn choose(
    arena: Allocator,
    history: []const HistoryTurn,
    active: ?types.AssistantHistoryTurn,
    size: Size,
    route: model_provider.ProviderSelection,
    trace_ctx: debug_trace.TraceContext,
) !?Window {
    var kept = if (size.windowKnown())
        size.keptTokens()
    else
        try historyKeptTokens(arena, history, active, route);
    while (true) {
        const window = try split(arena, history, active, kept, size.usable_tokens, route);
        if (window.older.len > 0) return window;
        if (!size.required()) return null;
        if (kept == 0) {
            trace.failure(trace_ctx, .retention_exhausted, "estimated_tokens={d}", .{size.request_tokens orelse 0});
            return error.ContextCapacityExceeded;
        }
        trace.failure(trace_ctx, .retention_forced_zero, "estimated_tokens={d} kept_tokens={d}", .{ size.request_tokens orelse 0, kept });
        kept = 0;
    }
}

fn historyKeptTokens(
    arena: Allocator,
    history: []const HistoryTurn,
    active: ?types.AssistantHistoryTurn,
    route: model_provider.ProviderSelection,
) !usize {
    var combined: std.ArrayList(HistoryTurn) = .empty;
    try combined.appendSlice(arena, history);
    if (active) |turn| try combined.append(arena, .{ .assistant = turn });
    const recent = selectRecentContext(combined.items, std.math.maxInt(usize), null, route, std.math.maxInt(usize));
    return recent.tokens / 2;
}

fn split(
    arena: Allocator,
    history: []const HistoryTurn,
    active: ?types.AssistantHistoryTurn,
    kept_tokens: usize,
    input_capacity: ?usize,
    route: model_provider.ProviderSelection,
) !Window {
    var combined: std.ArrayList(HistoryTurn) = .empty;
    try combined.appendSlice(arena, history);
    if (active) |turn| try combined.append(arena, .{ .assistant = turn });
    const recent: Recent = if (kept_tokens == 0)
        .{ .cut = .{ .turns = history_range.rawHistoryTurnCount(combined.items) } }
    else
        selectRecentContext(combined.items, kept_tokens, input_capacity, route, max_kept_turns);
    var cut = recent.cut;
    if (active) |turn| {
        const active_index = history_range.rawHistoryTurnCount(history);
        if (cut.turns > active_index) cut = .{
            .turns = active_index,
            .tool_steps = turn.execution.tool_steps.len,
            .steering = turn.execution.steering.len,
        };
    }
    var earlier: ?[]const u8 = null;
    for (history) |turn| {
        if (turn == .compacted_summary) earlier = turn.compacted_summary.summary;
    }
    return .{
        .earlier = earlier,
        .older = try history_range.contextHistoryRange(arena, combined.items, .{}, cut),
        .retained_history = try history_range.contextHistoryRange(arena, history, cut, null),
        .kept = try history_range.contextHistoryRange(arena, combined.items, cut, null),
        .cut = cut,
        .kept_tokens = kept_tokens,
        .kept_used = recent.tokens,
    };
}

test "automatic compaction starts when the conversation fills the set share of the room the fixed part leaves" {
    const crowded: Size = .{ .compact_at_tokens = 6_080, .usable_tokens = 7_600, .fixed_tokens = 5_850, .request_tokens = 6_186 };
    try testing.expect(!crowded.due());
    var full = crowded;
    full.request_tokens = 5_850 + 1_400;
    try testing.expect(full.due());
    full.request_tokens = 5_850 + 1_399;
    try testing.expect(!full.due());
    full.request_tokens = 7_601;
    try testing.expect(full.due());
    const large: Size = .{ .compact_at_tokens = 318_361, .usable_tokens = 397_952, .fixed_tokens = 6_000, .request_tokens = 318_361 };
    try testing.expect(!large.due());
    var later = large;
    later.request_tokens = 319_562;
    try testing.expect(later.due());
    later.request_tokens = 319_561;
    try testing.expect(!later.due());
    const unmeasured: Size = .{ .compact_at_tokens = 6_080, .usable_tokens = 7_600, .request_tokens = 6_080 };
    try testing.expect(unmeasured.due());
    const overfull: Size = .{ .compact_at_tokens = 6_080, .usable_tokens = 7_600, .fixed_tokens = 7_600, .request_tokens = 6_080 };
    try testing.expect(overfull.due());
    const unknown: Size = .{ .compact_at_tokens = null, .usable_tokens = null, .request_tokens = 1_000_000 };
    try testing.expect(!unknown.due());
}

test "compacted text and kept turns leave room for fixed content in the due point" {
    const size: Size = .{ .compact_at_tokens = 100_000, .usable_tokens = 125_000, .fixed_tokens = 10_000 };
    try testing.expectEqual(@as(?usize, 102_000), size.duePoint());
    try testing.expectEqual(@as(usize, 41_000), size.compactedTextTokens());
    try testing.expectEqual(@as(usize, 51_000), size.keptTokens());
    const crowded: Size = .{ .compact_at_tokens = 100_000, .usable_tokens = 125_000, .fixed_tokens = 60_000 };
    try testing.expectEqual(@as(?usize, 112_000), crowded.duePoint());
    try testing.expectEqual(@as(usize, 14_000), crowded.compactedTextTokens());
    try testing.expectEqual(@as(usize, 38_000), crowded.keptTokens());
    const full: Size = .{ .compact_at_tokens = 100_000, .usable_tokens = 125_000, .fixed_tokens = 100_000 };
    try testing.expectEqual(@as(usize, 5_000), full.keptTokens());
    const rejected: Size = .{ .compact_at_tokens = 100_000, .usable_tokens = 125_000, .fixed_tokens = 10_000, .request_tokens = 60_000, .overflow = true };
    try testing.expectEqual(@as(usize, 20_000), rejected.compactedTextTokens());
    try testing.expectEqual(@as(usize, 3_000), rejected.keptTokens());
    try testing.expectEqual(rejected.conversationTokens(), rejected.keptTokens());
    const unknown: Size = .{ .compact_at_tokens = null, .usable_tokens = null };
    try testing.expectEqual(std.math.maxInt(usize), unknown.compactedTextTokens());
    try testing.expectEqual(std.math.maxInt(usize), unknown.compactedTokens(0));
    try testing.expectEqual(std.math.maxInt(usize), unknown.keptTokens());
}

test "an unknown context window still compacts raw history when a shrink is possible" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var history: [3]HistoryTurn = undefined;
    for (&history) |*turn| {
        turn.* = .{ .assistant = .{ .user = .{ .text = @constCast("question") }, .assistant = @constCast("answer") } };
    }
    const unknown: Size = .{ .compact_at_tokens = null, .usable_tokens = null };
    const window = (try choose(arena, &history, null, unknown, selection, .{})).?;
    try testing.expect(window.older.len > 0);
    try testing.expect(window.kept.len > 0);
    try testing.expect((try choose(arena, &.{}, null, unknown, selection, .{})) == null);
    try testing.expect((try choose(arena, history[0..1], null, unknown, selection, .{})) == null);
    const known_single: Size = .{ .compact_at_tokens = 800_000, .usable_tokens = 1_000_000 };
    try testing.expect((try choose(arena, history[0..1], null, known_single, selection, .{})) == null);
}

test "fixed content larger than the compaction share still leaves kept turns room after compaction" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var history: [4]HistoryTurn = undefined;
    for (&history) |*turn| {
        turn.* = .{ .assistant = .{ .user = .{ .text = @constCast("TURN: continue") }, .assistant = @constCast("Done.") } };
    }
    const crowded: Size = .{ .compact_at_tokens = 3_680, .usable_tokens = 36_800, .fixed_tokens = 4_659, .request_tokens = 9_959 };
    try testing.expect(crowded.due());
    try testing.expect(crowded.keptTokens() > 2_000);
    const window = (try choose(arena, &history, null, crowded, selection, .{})).?;
    try testing.expectEqual(crowded.keptTokens(), window.kept_tokens);
    try testing.expect(window.older.len > 0);
    try testing.expect(window.kept.len > 0);
}

test "a model without an output limit keeps room for the reply" {
    try testing.expectEqual(@as(?usize, 32_000 - 4_000), usableInputTokens(.{ .context_window = 32_000 }));
    try testing.expectEqual(@as(?usize, 131_072 - 16_384), usableInputTokens(.{ .context_window = 131_072 }));
    try testing.expectEqual(@as(?usize, 1_000_000 - 65_536), usableInputTokens(.{ .context_window = 1_000_000 }));
    var previous: usize = 0;
    var window: u32 = 8_000;
    while (window <= 2_000_000) : (window += 8_000) {
        const usable = usableInputTokens(.{ .context_window = window }).?;
        try testing.expect(usable >= previous);
        try testing.expect(usable < window);
        previous = usable;
    }
    var size = Size.of(.{ .context_window = 131_072 }, 80);
    size.request_tokens = 110_000;
    try testing.expectEqual(@as(?usize, 131_072 - 16_384), size.usable_tokens);
    const room = size.roomAfterConversation() orelse 0;
    try testing.expect(131_072 - 110_000 - room >= 16_384);
    try testing.expect(size.summaryRequestTokens() <= 131_072 - 16_384);
}

test "a model with an output limit keeps its reserved limit" {
    try testing.expectEqual(@as(?usize, 202_800 - 131_100), usableInputTokens(.{ .context_window = 202_800, .max_output_tokens = 131_100 }));
    try testing.expectEqual(@as(?usize, 200_000 - 128_000), usableInputTokens(.{ .context_window = 200_000, .max_output_tokens = 128_000 }));
    try testing.expectEqual(@as(?usize, 128_000 - 16_000), usableInputTokens(.{ .context_window = 128_000, .max_output_tokens = 128_000 }));
    try testing.expectEqual(@as(?usize, 1_000_000 - 128_000), usableInputTokens(.{ .context_window = 1_000_000, .max_output_tokens = 128_000 }));
}

test "an automatic compaction that left the request at 90% of its size or more holds the next until the request grows by a tenth of the usable input" {
    const size: Size = .{ .compact_at_tokens = 80_000, .usable_tokens = 100_000 };
    var due = size;
    due.request_tokens = 90_000;
    const fresh: Headway = .{};
    try testing.expectEqual(Next.compact, fresh.next(due, 90_000, false));
    var below = size;
    below.request_tokens = 79_999;
    try testing.expectEqual(Next.send, fresh.next(below, 79_999, false));
    const shrank = fresh.compacted(100_000).measured(89_999, size);
    try testing.expectEqual(@as(usize, 0), shrank.no_progress);
    try testing.expectEqual(@as(?usize, null), shrank.hold_until_tokens);
    try testing.expectEqual(@as(?usize, null), shrank.before_tokens);
    const stuck = fresh.compacted(100_000).measured(90_000, size);
    try testing.expectEqual(@as(usize, 1), stuck.no_progress);
    try testing.expectEqual(@as(?usize, 100_000), stuck.hold_until_tokens);
    try testing.expectEqual(Next.hold, stuck.next(due, 99_999, false));
    var grown = size;
    grown.request_tokens = 100_000;
    try testing.expectEqual(Next.compact, stuck.next(grown, 100_000, false));
    try testing.expectEqual(Next.send, stuck.next(below, 79_999, false));
    try testing.expectEqual(Next.compact, stuck.compacted(100_000).measured(50_000, size).next(due, 90_000, false));
    try testing.expectEqual(stuck, stuck.measured(10, size));
}

test "overflow recovery, a manual compaction and a refold are never held or stopped" {
    const size: Size = .{ .compact_at_tokens = 80_000, .usable_tokens = 100_000, .request_tokens = 90_000 };
    const held: Headway = .{ .no_progress = 1, .hold_until_tokens = 100_000 };
    try testing.expectEqual(Next.hold, held.next(size, 90_000, false));
    try testing.expectEqual(Next.compact, held.next(size, 90_000, true));
    const spent: Headway = .{ .no_progress = 3 };
    try testing.expectEqual(Next.stop, spent.next(size, 90_000, false));
    try testing.expectEqual(Next.compact, spent.next(size, 90_000, true));
    try testing.expectEqual(Next.compact, (Headway{}).next(.{ .compact_at_tokens = 80_000, .usable_tokens = 100_000, .request_tokens = 10 }, 10, true));
}

test "the third automatic compaction without progress in a turn stops the turn at the next one due" {
    const size: Size = .{ .compact_at_tokens = 50_000, .usable_tokens = 1_000_000 };
    var headway: Headway = .{};
    var request: usize = 50_000;
    for (0..3) |_| {
        var due = size;
        due.request_tokens = request;
        try testing.expectEqual(Next.compact, headway.next(due, request, false));
        headway = headway.compacted(request).measured(request, size);
        request += 100_000;
    }
    try testing.expectEqual(@as(usize, 3), headway.no_progress);
    var held = size;
    held.request_tokens = request - 1;
    try testing.expectEqual(Next.hold, headway.next(held, request - 1, false));
    var due = size;
    due.request_tokens = request;
    try testing.expectEqual(Next.stop, headway.next(due, request, false));
    const two: Headway = .{ .no_progress = 2 };
    try testing.expectEqual(Next.compact, two.next(due, request, false));
}

test "an automatic compaction made progress only against the last request sent" {
    const size: Size = .{ .compact_at_tokens = 80_000, .usable_tokens = 100_000 };
    const stuck = (Headway{}).sent(85_000).compacted(95_000).measured(85_000, size);
    try testing.expectEqual(@as(usize, 1), stuck.no_progress);
    const shrank = (Headway{}).sent(85_000).compacted(95_000).measured(76_499, size);
    try testing.expectEqual(@as(usize, 0), shrank.no_progress);
    try testing.expectEqual(@as(usize, 0), (Headway{}).compacted(95_000).measured(85_000, size).no_progress);
}

test "a request that cannot be sent is not held" {
    const held: Headway = .{ .no_progress = 1, .hold_until_tokens = 200_000 };
    const over: Size = .{ .compact_at_tokens = 80_000, .usable_tokens = 100_000, .request_tokens = 100_001 };
    try testing.expectEqual(Next.compact, held.next(over, 100_001, false));
    const at: Size = .{ .compact_at_tokens = 80_000, .usable_tokens = 100_000, .request_tokens = 100_000 };
    try testing.expectEqual(Next.hold, held.next(at, 100_000, false));
}

test "the regrowth a hold waits for is in Rooie's estimate when the provider counts more" {
    const size: Size = .{ .compact_at_tokens = 96_000, .usable_tokens = 120_000, .correction = .{ .estimated = 30_000, .measured = 40_000 } };
    const stuck = (Headway{}).compacted(80_000).measured(80_000, size);
    try testing.expectEqual(@as(?usize, 89_000), stuck.hold_until_tokens);
    const unknown = (Headway{}).compacted(80_000).measured(80_000, .{ .compact_at_tokens = null, .usable_tokens = null });
    try testing.expectEqual(@as(?usize, 80_000), unknown.hold_until_tokens);
}

const testing = std.testing;
const selection: model_provider.ProviderSelection = .{ .provider = model_provider.ProviderId{}, .model = "fixture-model" };
