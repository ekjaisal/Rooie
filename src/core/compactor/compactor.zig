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
const window = @import("window.zig");
const summarize = @import("summarize.zig");
const ledger = @import("ledger.zig");
const model = @import("model.zig");
const checkpoint = @import("checkpoint.zig");
const records = @import("records.zig");
const settings = @import("settings.zig");
const trace = @import("trace.zig");
const model_provider = @import("../config/model_provider.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const types = @import("../shared/types.zig");

const Allocator = std.mem.Allocator;

pub const Size = window.Size;
pub const Headway = window.Headway;

pub const ModelCaller = model.ModelCaller;
pub const Call = model.Call;
pub const CallError = model.CallError;
pub const Reply = model.Reply;

pub const traceEvent = trace.info;
pub const traceFailure = trace.failure;
pub const traceEventIf = trace.infoIf;
pub const traceLog = trace.log;
pub const TraceEvent = trace.Event;
pub const trace_ring_capacity = trace.ring_capacity;
pub const snapshotTrace = trace.snapshot;
pub const resetTrace = trace.reset;

pub const default_percent = settings.default_percent;
pub const isValidPercent = settings.isValidPercent;
pub const resolvePercent = settings.resolvePercent;

pub const modelText = checkpoint.modelText;
pub const replacesPriorContext = checkpoint.replacesPriorContext;

pub const Store = records.Store;
pub const max_search_phrases = records.max_search_phrases;
pub const RecordFileBuffer = [records.max_file_name_bytes]u8;

pub fn recordFile(buffer: *RecordFileBuffer, text: []const u8) ?[]const u8 {
    return records.fileName(buffer, records.parseId(text) orelse return null);
}

pub fn search(alloc: Allocator, store: Store, phrases: []const []const u8) ![]u8 {
    return records.search(alloc, store, phrases, records.search_result_limit);
}

pub const Step = enum {
    chosen,
    summarizing,
};

pub const Progress = struct {
    context: *anyopaque,
    report_fn: *const fn (context: *anyopaque, step: Step) anyerror!void,
    fn report(self: ?Progress, step: Step) !void {
        if (self) |progress| try progress.report_fn(progress.context, step);
    }
};

const AppendMessages = *const fn (
    alloc: Allocator,
    messages: *std.ArrayList(types.ChatMessage),
    history: []const types.HistoryTurn,
) AppendMessagesError!void;

const AppendMessagesError = Allocator.Error || error{InvalidReplayHandle};

pub const Request = struct {
    history: []const types.HistoryTurn,
    append_messages: AppendMessages,
    active: ?types.AssistantHistoryTurn = null,
    size: Size,
    caller: ModelCaller,
    records: ?Store,
    cancel_flag: *std.atomic.Value(bool),
    trace_ctx: debug_trace.TraceContext,
    progress: ?Progress = null,
};

pub const Result = struct {
    arena: *std.heap.ArenaAllocator,
    checkpoint: types.CompactedSummaryHistoryTurn,
    model_text: []const u8,
    retained_history: []types.HistoryTurn,
    cut: types.ContextHistoryCut,
    tool_count: usize,
    pub fn deinit(self: *Result) void {
        const child = self.arena.child_allocator;
        self.arena.deinit();
        child.destroy(self.arena);
        self.* = undefined;
    }
};

pub fn compact(alloc: Allocator, request: Request) !?Result {
    const caller = request.caller;
    const trace_ctx = request.trace_ctx;
    const arena = try alloc.create(std.heap.ArenaAllocator);
    errdefer alloc.destroy(arena);
    arena.* = .init(alloc);
    errdefer arena.deinit();
    const out = arena.allocator();
    const chosen = try window.choose(
        out,
        request.history,
        request.active,
        request.size,
        .{ .provider = caller.provider, .model = caller.model },
        trace_ctx,
    ) orelse {
        arena.deinit();
        alloc.destroy(arena);
        return null;
    };
    try Progress.report(request.progress, .chosen);
    if (request.cancel_flag.load(.seq_cst)) return error.Cancelled;
    if (!model_provider.authorizesCredential(caller.provider, caller.credential_source)) {
        trace.failure(
            trace_ctx,
            .credential_unauthorized,
            "provider={s} credential_source={s}",
            .{ caller.provider.label(), if (caller.credential_source) |source| @tagName(source) else "none" },
        );
        return error.ContextCompactionUnavailable;
    }
    try Progress.report(request.progress, .summarizing);
    trace.log(false, "room after compaction after_tokens={d} fixed_tokens={any} kept_tokens={d} kept_used={d} compacted_tokens={d}", .{ request.size.afterTokens(), request.size.fixed_tokens, chosen.kept_tokens, chosen.kept_used, request.size.compactedTextTokens() });
    const earlier = try earlierFrom(out, request.records, chosen.earlier);
    const turns = try turnsFrom(out, chosen.older, request.append_messages);
    if (turns.len == 0) return error.NothingToCompact;
    var summarizer: model.Summarizer = .{ .caller = caller, .cancel_flag = request.cancel_flag, .trace_ctx = trace_ctx };
    trace.info(trace_ctx, .provider_start, "model={s} turns={d} earlier={} store={}", .{ caller.model, turns.len, chosen.earlier != null, request.records != null });
    var summary = try summarize.compact(alloc, .{
        .model = caller.model,
        .earlier = earlier,
        .turns = turns,
        .last_turn_open = chosen.splitsLastTurn(),
        .kept = try turnsFrom(out, chosen.kept, request.append_messages),
        .max_prompt_tokens = request.size.summaryRequestTokens(),
        .conversation_room = if (caller.sends_after_conversation) request.size.roomAfterConversation() else null,
        .max_text_tokens = request.size.compactedTextTokens(),
    }, summarizer.model(), request.records);
    defer summary.deinit();
    trace.info(trace_ctx, .provider_completed, "model={s} summaries={d} shown_turns={d} turns={d} tools={d} entries={d} used={d} text_bytes={d} fallback={s}", .{ caller.model, summarizer.summaries, summary.compacted.turns.len, summary.compacted.turn_count, summary.compacted.tool_count, summary.compacted.entries.len, summary.compacted.used.len, summary.text.len, summarizer.fallback_used orelse "none" });
    return .{
        .arena = arena,
        .checkpoint = .{
            .summary = try checkpoint.encode(out, summary.compacted),
            .removed_turn_count = chosen.cut.turns,
            .compaction_count = latestCompactionCount(request.history) + 1,
        },
        .model_text = try out.dupe(u8, summary.text),
        .retained_history = chosen.retained_history,
        .cut = chosen.cut,
        .tool_count = summary.compacted.tool_count,
    };
}

fn latestCompactionCount(history: []const types.HistoryTurn) usize {
    var count: usize = 0;
    for (history) |turn| {
        if (turn == .compacted_summary) count = @max(count, turn.compacted_summary.compaction_count);
    }
    return count;
}

fn earlierFrom(arena: Allocator, store: ?Store, earlier: ?[]const u8) !?summarize.Compacted {
    const saved = earlier orelse return null;
    if (try checkpoint.parse(arena, saved)) |payload| return payload;
    const highest: records.Highest = if (store) |kept| try records.highestSaved(arena, kept) else .{};
    if (highest.turns > 0 or highest.tools > 0 or highest.ledgers > 0) trace.log(false, "earlier checkpoint unreadable; new records are numbered after the saved ones turns={d} tools={d} ledgers={d}", .{ highest.turns, highest.tools, highest.ledgers });
    return .{ .earlier = saved, .turn_count = highest.turns, .tool_count = highest.tools, .ledger_count = highest.ledgers };
}

fn turnsFrom(arena: Allocator, history: []const types.HistoryTurn, append_messages: AppendMessages) ![]const summarize.Turn {
    var turns: std.ArrayList(summarize.Turn) = .empty;
    var messages: std.ArrayList(types.ChatMessage) = .empty;
    for (history, 0..) |turn, index| {
        if (turn == .compacted_summary) continue;
        messages.clearRetainingCapacity();
        try append_messages(arena, &messages, history[index .. index + 1]);
        var projected = messages.items;
        var user: []const u8 = "";
        if (projected.len > 0 and projected[0].role == .user and projected[0].context_origin == .user_turn and !projected[0].restored_steering) {
            user = projected[0].content orelse "";
            projected = projected[1..];
        }
        var items: std.ArrayList(summarize.Item) = .empty;
        for (projected) |message| try appendItems(arena, &items, message);
        try turns.append(arena, .{ .user = user, .items = items.items });
    }
    return turns.items;
}

fn appendItems(arena: Allocator, items: *std.ArrayList(summarize.Item), message: types.ChatMessage) !void {
    const content = message.content orelse "";
    switch (message.role) {
        .system => {},
        .user => if (message.context_origin == .user_turn) {
            try items.append(arena, .{ .user = content });
        } else if (content.len > 0) {
            try items.append(arena, .{ .note = if (message.permission_feedback)
                try std.fmt.allocPrint(arena, "Permission feedback: {s}", .{content})
            else
                content });
        },
        .assistant => {
            if (content.len > 0) try items.append(arena, .{ .assistant = content });
            for (message.tool_calls) |call| {
                try items.append(arena, .{ .tool_call = .{ .id = call.id, .name = call.name, .arguments = call.arguments_json } });
            }
        },
        .tool => try items.append(arena, .{ .tool_result = .{
            .call_id = message.tool_call_id orelse "",
            .name = message.tool_name orelse "",
            .output = content,
            .saved_output = savedOutputHandle(message.tool_result_memory, content),
            .failed = message.tool_result_status == .failure,
            .answers = if (std.mem.eql(u8, message.tool_name orelse "", question_tool)) try questionAnswers(arena, content) else &.{},
        } }),
    }
}

const question_tool = "ask_user_question";

fn questionAnswers(arena: Allocator, output: []const u8) Allocator.Error![]const []const u8 {
    const Answered = struct { answer: []const u8 };
    const answered = std.json.parseFromSliceLeaky([]const Answered, arena, output, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return &.{},
    };
    const answers = try arena.alloc([]const u8, answered.len);
    for (answers, answered) |*answer, item| answer.* = item.answer;
    return answers;
}

fn savedOutputHandle(memory: ?types.ToolResultMemory, content: []const u8) []const u8 {
    const saved = memory orelse return "";
    const handle = saved.output_handle orelse return "";
    if (!saved.truncated or std.mem.find(u8, content, handle) != null) return "";
    return handle;
}
