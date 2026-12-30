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
const command_admission = @import("../../permissions/command_admission.zig");
const permission_auto_classifier = @import("../../permissions/auto_classifier.zig");
const types = @import("../../shared/types.zig");
const text_utils = @import("../../shared/text_utils.zig");
const debug_trace = @import("../../shared/debug_trace.zig");
const token_estimate = @import("../../shared/token_estimate.zig");
const assistant_presentation = @import("../assistant_presentation.zig");
const io_mod = @import("../../shared/io.zig");
const utf8_stream = @import("../../shared/utf8_stream.zig");
const file_mutation = @import("../../tooling/file_mutation.zig");
const tool_dispatch = @import("../../tooling/tool_dispatch.zig");
const worker_runtime = @import("../worker_runtime.zig");
const test_builtin_tools = if (@import("builtin").is_test)
    @import("../../../builtins/tools.zig")
else
    struct {};

const runtime_deps = @import("deps.zig");
const runtime_telemetry = @import("telemetry.zig");
const runtime_tool_contracts = @import("tool_contracts.zig");
const runtime_tool_presentation = @import("tool_presentation.zig");
const imitated_turn = @import("imitated_turn.zig");
const response_language = @import("response_language.zig");

const Allocator = std.mem.Allocator;
const ChatMessage = types.ChatMessage;
const HistoryTurn = types.HistoryTurn;
const PermissionGrant = types.PermissionGrant;
const PermissionMode = types.PermissionMode;
const ToolCall = types.ToolCall;
const WorkerEvent = worker_runtime.WorkerEvent;
const sanitizeAssistantText = text_utils.sanitizeAssistantText;
const AgentRuntimeDeps = runtime_deps.AgentRuntimeDeps;
const DiffEntryPayload = runtime_tool_contracts.DiffEntryPayload;
const SecondaryPublicationReport = runtime_tool_contracts.SecondaryPublicationReport;
const ToolExecutionResult = runtime_tool_contracts.ToolExecutionResult;
const TablePayload = assistant_presentation.TablePayload;
const CodeBlockPayload = assistant_presentation.CodeBlockPayload;
const response_language_probe_limit_bytes: usize = 4096;

const test_tools = [_]tool_dispatch.Tool{
    test_builtin_tools.read_file,
    test_builtin_tools.write_file,
    test_builtin_tools.edit_file,
    test_builtin_tools.shell,
    test_builtin_tools.ask_user_question,
};
const test_tool_registry = tool_dispatch.Registry{ .tools = test_tools[0..] };

pub const SemanticPresentationSink = struct {
    ctx: *anyopaque,
    table: *const fn (ctx: *anyopaque, table: TablePayload) anyerror!void,
    code_block: *const fn (ctx: *anyopaque, block: CodeBlockPayload) anyerror!void,
    thematic_rule: *const fn (ctx: *anyopaque) anyerror!void,
};

const Utf8StreamBuffer = utf8_stream.Utf8StreamBuffer;

pub const StreamChunkContext = struct {
    hooks: *const AgentRuntimeDeps,
    flush_assistant_stream_per_content_chunk: bool = false,
    semantic_presentation: ?SemanticPresentationSink = null,
    token_progress: ?*runtime_telemetry.TurnSummaryAccumulator = null,
    turn_id: u64,
    step_id: u64 = 0,
    alloc: Allocator = std.heap.c_allocator,
    saw_visible_text: bool = false,
    saw_tool_start: bool = false,
    saw_provider_tool_start: bool = false,
    saw_unrepeatable_provider_tool_start: bool = false,
    saw_visible_text_after_tool_start: bool = false,
    last_byte_was_newline: bool = false,
    trailing_newline_count: u8 = 0,
    first_model_output_at_ms: ?i64 = null,
    markdown: assistant_presentation.MarkdownProcessor = .{},
    raw_text: std.ArrayList(u8) = .empty,
    own_reply: imitated_turn.Filter = .{},
    streamed_output_bytes: usize = 0,
    interrupted_source: std.ArrayList(u8) = .empty,
    response_started: bool = false,
    published_phase: ?types.TurnPhase = null,
    initial_line_prefix: std.ArrayList(u8) = .empty,
    provisional_statuses: runtime_tool_presentation.ProvisionalToolStatuses = .{},
    response_language_expected: ?response_language.Script = null,
    response_language_accepted: bool = false,
    response_language_hold_until_completion: bool = false,
    response_language_next_probe_bytes: usize = 5,
    content_utf8: Utf8StreamBuffer = .{},
    reasoning_utf8: Utf8StreamBuffer = .{},
    fn markModelOutput(self: *StreamChunkContext) void {
        if (self.first_model_output_at_ms == null) self.first_model_output_at_ms = io_mod.milliTimestamp();
    }
    fn recordTextOutput(self: *StreamChunkContext, text: []const u8) void {
        if (text.len > 0 and self.saw_tool_start) {
            self.saw_visible_text_after_tool_start = true;
        }
        var trailing: usize = 0;
        while (trailing < text.len and text[text.len - trailing - 1] == '\n') : (trailing += 1) {}
        if (trailing == 0) {
            self.last_byte_was_newline = false;
            self.trailing_newline_count = 0;
            return;
        }
        self.last_byte_was_newline = true;
        const bounded: u8 = @intCast(@min(trailing, @as(usize, 2)));
        self.trailing_newline_count = if (trailing == text.len)
            @min(2, self.trailing_newline_count + bounded)
        else
            bounded;
    }
    fn recordSemanticBoundary(self: *StreamChunkContext) void {
        if (self.saw_tool_start) {
            self.saw_visible_text_after_tool_start = true;
        }
        self.last_byte_was_newline = true;
        self.trailing_newline_count = 1;
    }
    pub fn deinit(self: *StreamChunkContext) void {
        self.markdown.deinit(self.alloc);
        self.raw_text.deinit(self.alloc);
        self.interrupted_source.deinit(self.alloc);
        self.initial_line_prefix.deinit(self.alloc);
        self.provisional_statuses.deinit(self.alloc);
    }
    pub fn start_response(self: *StreamChunkContext) !void {
        if (self.response_started) return;
        try self.hooks.push_text(self.hooks.ctx, .assistant_started);
        self.response_started = true;
    }
    pub fn forgetAttemptText(self: *StreamChunkContext) void {
        self.raw_text.clearRetainingCapacity();
        self.interrupted_source.clearRetainingCapacity();
    }
    pub fn discardRepetitiveAttempt(self: *StreamChunkContext) !void {
        const had_accepted = self.accepted_source().len > 0;
        self.forgetAttemptText();
        try self.beginRecoveryAttempt();
        if (had_accepted) {
            try self.hooks.push_text(self.hooks.ctx, .{ .assistant_restarted = "" });
            try self.hooks.push_text(self.hooks.ctx, .assistant_started);
        }
    }
    pub fn beginRecoveryAttempt(self: *StreamChunkContext) !void {
        self.own_reply = .{};
        if (self.response_language_staging()) {
            self.drop_staged_response_language_candidate();
        }
        if (self.raw_text.items.len > 0) {
            try flushAssistantStream(self);
            try self.hooks.push_text(self.hooks.ctx, .{
                .assistant_restarted = "\n\n[Response interrupted. Restarting.]\n\n",
            });
            debug_trace.logf("agent", "restarting response preview_bytes={d} superseded_preview_bytes={d}", .{
                self.raw_text.items.len,
                self.interrupted_source.items.len,
            });
            std.mem.swap(std.ArrayList(u8), &self.raw_text, &self.interrupted_source);
            self.raw_text.clearRetainingCapacity();
        }
        self.content_utf8.reset();
        self.reasoning_utf8.reset();
        self.markdown.deinit(self.alloc);
        self.markdown = .{};
        self.initial_line_prefix.clearRetainingCapacity();
        self.saw_visible_text = false;
        self.response_started = false;
        self.last_byte_was_newline = false;
        self.trailing_newline_count = 0;
        self.response_language_accepted = false;
        self.response_language_next_probe_bytes = 5;
        self.saw_tool_start = false;
        self.saw_provider_tool_start = false;
        self.saw_unrepeatable_provider_tool_start = false;
        self.saw_visible_text_after_tool_start = false;
        self.first_model_output_at_ms = null;
        self.streamed_output_bytes = 0;
        self.published_phase = null;
    }
    pub fn accepted_source(self: *const StreamChunkContext) []const u8 {
        return if (self.response_language_staging()) "" else self.raw_text.items;
    }
    pub fn accepted_source_or(self: *const StreamChunkContext, fallback: []const u8) []const u8 {
        if (self.response_language_staging()) return "";
        return if (self.raw_text.items.len > 0) self.raw_text.items else fallback;
    }
    pub fn interruption_source_or(self: *const StreamChunkContext, fallback: []const u8) []const u8 {
        if (!self.response_language_staging()) {
            if (self.raw_text.items.len > 0) return self.raw_text.items;
            return if (fallback.len > 0) fallback else self.interrupted_source.items;
        }
        const candidate = if (self.raw_text.items.len > 0) self.raw_text.items else fallback;
        if (candidate.len == 0) return self.interrupted_source.items;
        const actual = response_language.evidence(candidate).script orelse return candidate;
        return if (actual == self.response_language_expected.?) candidate else self.interrupted_source.items;
    }
    pub fn accept_staged_response_language(self: *StreamChunkContext) !void {
        if (!self.response_language_staging()) return;
        self.response_language_accepted = true;
        try publishAssistantChunkResolved(self, self.raw_text.items);
    }
    pub fn drop_staged_response_language_candidate(self: *StreamChunkContext) void {
        if (!self.response_language_staging()) return;
        if (self.raw_text.items.len > 0) {
            debug_trace.logf(
                "agent",
                "dropping rejected response language candidate bytes={d}",
                .{self.raw_text.items.len},
            );
        }
        self.raw_text.clearRetainingCapacity();
        self.initial_line_prefix.clearRetainingCapacity();
        self.saw_visible_text = false;
        self.last_byte_was_newline = false;
        self.trailing_newline_count = 0;
        self.response_language_next_probe_bytes = 5;
    }
    fn response_language_staging(self: *const StreamChunkContext) bool {
        return self.response_language_expected != null and
            !self.response_language_accepted;
    }
    pub fn restoreRecoverySource(
        self: *StreamChunkContext,
        source: []const u8,
        already_presented: bool,
    ) !void {
        if (source.len == 0) return;
        if (already_presented) {
            try self.raw_text.appendSlice(self.alloc, source);
            self.response_language_accepted = true;
            return;
        }
        try streamAssistantChunk(self, source);
        try flushAssistantStream(self);
    }
};

pub fn onStreamContentChunk(ctx: *anyopaque, chunk: []const u8) void {
    const stream_ctx: *StreamChunkContext = @ptrCast(@alignCast(ctx));
    if (chunk.len == 0) return stream_ctx.own_reply.partEnded();
    stream_ctx.markModelOutput();
    stream_ctx.streamed_output_bytes += chunk.len;
    publishTurnPhase(stream_ctx, .generating);
    if (stream_ctx.token_progress) |progress| {
        pushTokenProgressUpdate(stream_ctx, progress.consumeContent(chunk)) catch |err| {
            debug_trace.logf("agent", "token progress publication failed source=content err={s}", .{@errorName(err)});
        };
    }
    var sanitized: std.ArrayList(u8) = .empty;
    defer sanitized.deinit(stream_ctx.alloc);
    stream_ctx.content_utf8.feed(stream_ctx.alloc, chunk, &sanitized) catch |err| {
        debug_trace.logf("agent", "content UTF-8 buffering failed err={s}", .{@errorName(err)});
        return;
    };
    if (sanitized.items.len == 0) return;
    stream_ctx.own_reply.push(sanitized.items, OwnTextSink{ .stream_ctx = stream_ctx });
    if (stream_ctx.flush_assistant_stream_per_content_chunk) {
        flushAssistantStream(stream_ctx) catch {};
    }
}

pub fn finishStreamContent(stream_ctx: *StreamChunkContext) void {
    stream_ctx.own_reply.finish(OwnTextSink{ .stream_ctx = stream_ctx });
}

const OwnTextSink = struct {
    stream_ctx: *StreamChunkContext,

    pub fn write(self: OwnTextSink, text: []const u8) void {
        streamAssistantChunk(self.stream_ctx, text) catch {};
    }
};

pub fn onStreamReasoningChunk(ctx: *anyopaque, chunk: []const u8) void {
    const stream_ctx: *StreamChunkContext = @ptrCast(@alignCast(ctx));
    stream_ctx.markModelOutput();
    stream_ctx.streamed_output_bytes += chunk.len;
    publishTurnPhase(stream_ctx, .thinking);
    if (stream_ctx.token_progress) |progress| {
        pushTokenProgressUpdate(stream_ctx, progress.consumeReasoning(chunk)) catch |err| {
            debug_trace.logf("agent", "token progress publication failed source=reasoning err={s}", .{@errorName(err)});
        };
    }
    const push = stream_ctx.hooks.push_reasoning_delta orelse return;
    var sanitized: std.ArrayList(u8) = .empty;
    defer sanitized.deinit(stream_ctx.alloc);
    stream_ctx.reasoning_utf8.feed(stream_ctx.alloc, chunk, &sanitized) catch |err| {
        debug_trace.logf("agent", "reasoning UTF-8 buffering failed err={s}", .{@errorName(err)});
        return;
    };
    if (sanitized.items.len == 0) return;
    push(stream_ctx.hooks.ctx, sanitized.items) catch |err| {
        debug_trace.logf("agent", "reasoning publication failed err={s}", .{@errorName(err)});
    };
}

pub fn publishTurnPhase(stream_ctx: *StreamChunkContext, phase: types.TurnPhase) void {
    if (stream_ctx.published_phase == phase) return;
    stream_ctx.hooks.push_event(stream_ctx.hooks.ctx, .{ .turn_phase_update = .{
        .turn_id = stream_ctx.turn_id,
        .step_id = stream_ctx.step_id,
        .phase = phase,
    } }) catch |err| {
        debug_trace.logf("agent", "turn phase publication failed phase={s} err={s}", .{ @tagName(phase), @errorName(err) });
        return;
    };
    stream_ctx.published_phase = phase;
}

pub fn onStreamToolInputChunk(ctx: *anyopaque, chunk: []const u8) void {
    const stream_ctx: *StreamChunkContext = @ptrCast(@alignCast(ctx));
    stream_ctx.streamed_output_bytes += chunk.len;
    publishTurnPhase(stream_ctx, .running);
    if (stream_ctx.token_progress) |progress| {
        pushTokenProgressUpdate(stream_ctx, progress.consumeToolInput(chunk)) catch |err| {
            debug_trace.logf("agent", "token progress publication failed source=tool_input err={s}", .{@errorName(err)});
        };
    }
}

pub fn pushTokenProgressUpdate(stream_ctx: *StreamChunkContext, update: runtime_telemetry.TokenProgressUpdate) !void {
    switch (update) {
        .unchanged => {},
        .changed => {
            const progress = stream_ctx.token_progress orelse return;
            try stream_ctx.hooks.push_event(stream_ctx.hooks.ctx, .{ .turn_token_update = progress.tokenProgress() });
        },
        .invalid => debug_trace.logf("agent", "token progress observation ignored reason=invalid_sequence", .{}),
    }
}

pub fn onStreamToolStart(ctx: *anyopaque, tool_id: []const u8, tool_name: []const u8, label_value: ?[]const u8, arguments_json: ?[]const u8) void {
    const stream_ctx: *StreamChunkContext = @ptrCast(@alignCast(ctx));
    const first_tool_in_step = !stream_ctx.saw_tool_start;
    recordStreamToolStart(ctx, tool_name);
    const preflight = runtime_tool_presentation.ProvisionalToolStatuses.preflight(stream_ctx.hooks.tool_registry, tool_name) orelse {
        publishTurnPhase(stream_ctx, .running);
        return;
    };
    stream_ctx.markModelOutput();
    flushAssistantStream(stream_ctx) catch {};
    if (stream_ctx.saw_visible_text and !stream_ctx.last_byte_was_newline) {
        stream_ctx.hooks.push_text(stream_ctx.hooks.ctx, .{ .assistant_rendered = "\n" }) catch {};
        stream_ctx.recordTextOutput("\n");
    }
    if (first_tool_in_step and
        stream_ctx.saw_visible_text and
        stream_ctx.turn_id != 0 and
        stream_ctx.step_id != 0)
    {
        stream_ctx.provisional_statuses.presentation_group_id = .{
            .turn_id = stream_ctx.turn_id,
            .anchor_step_id = stream_ctx.step_id,
        };
    }
    publishTurnPhase(stream_ctx, .running);
    switch (preflight) {
        .ineligible => {},
        .eligible => |metadata| stream_ctx.provisional_statuses.publish(
            stream_ctx.hooks,
            stream_ctx.alloc,
            stream_ctx.turn_id,
            tool_id,
            tool_name,
            metadata.activity_kind,
            metadata.action_label,
            label_value,
            arguments_json,
        ) catch {},
    }
}

pub fn noteProviderToolStart(stream_ctx: *StreamChunkContext, tool_name: []const u8) void {
    stream_ctx.saw_tool_start = true;
    stream_ctx.saw_provider_tool_start = true;
    if (!runtime_tool_presentation.providerToolOnlyReads(stream_ctx.hooks.tool_registry, tool_name)) {
        stream_ctx.saw_unrepeatable_provider_tool_start = true;
    }
}

pub fn recordStreamToolStart(ctx: *anyopaque, tool_name: []const u8) void {
    const stream_ctx: *StreamChunkContext = @ptrCast(@alignCast(ctx));
    stream_ctx.saw_tool_start = true;
    if (runtime_tool_presentation.streamStartMayHaveExecutedAtProvider(
        stream_ctx.hooks.tool_registry,
        tool_name,
    )) {
        noteProviderToolStart(stream_ctx, tool_name);
    }
}

fn streamAssistantChunk(stream_ctx: *StreamChunkContext, chunk: []const u8) !void {
    if (chunk.len == 0) return;
    const alloc = stream_ctx.alloc;
    try stream_ctx.raw_text.appendSlice(alloc, chunk);
    if (stream_ctx.response_language_staging()) {
        if (stream_ctx.response_language_hold_until_completion) return;
        if (stream_ctx.raw_text.items.len >= stream_ctx.response_language_next_probe_bytes) {
            const prefix_len = @min(
                stream_ctx.raw_text.items.len,
                response_language_probe_limit_bytes,
            );
            const prefix = stream_ctx.raw_text.items[0..prefix_len];
            if (response_language.evidence(prefix).script == stream_ctx.response_language_expected) {
                try stream_ctx.accept_staged_response_language();
            } else if (prefix_len == response_language_probe_limit_bytes) {
                stream_ctx.response_language_next_probe_bytes = std.math.maxInt(usize);
            } else {
                stream_ctx.response_language_next_probe_bytes = @min(
                    response_language_probe_limit_bytes,
                    @max(stream_ctx.raw_text.items.len +| 1, stream_ctx.raw_text.items.len *| 2),
                );
            }
        }
        return;
    }
    try publishAssistantChunkResolved(stream_ctx, chunk);
}

fn publishAssistantChunkResolved(stream_ctx: *StreamChunkContext, chunk: []const u8) !void {
    if (chunk.len == 0) return;
    const alloc = stream_ctx.alloc;
    try stream_ctx.start_response();
    try stream_ctx.hooks.push_text(stream_ctx.hooks.ctx, .{ .assistant_source = chunk });
    if (!stream_ctx.hooks.render_assistant_text) {
        if (std.mem.trim(u8, chunk, " \t\r\n").len > 0) stream_ctx.saw_visible_text = true;
        stream_ctx.recordTextOutput(chunk);
        return;
    }
    var start: usize = 0;
    var initial_prefix_to_emit: ?[]const u8 = null;
    var clear_initial_line_prefix = false;
    defer if (clear_initial_line_prefix) stream_ctx.initial_line_prefix.clearRetainingCapacity();
    if (!stream_ctx.saw_visible_text) {
        while (start < chunk.len and isTrimmedAssistantPrefixByte(chunk[start])) : (start += 1) {
            switch (chunk[start]) {
                ' ', '\t' => try stream_ctx.initial_line_prefix.append(alloc, chunk[start]),
                '\n' => stream_ctx.initial_line_prefix.clearRetainingCapacity(),
                else => {},
            }
        }
        if (start == chunk.len) return;
        if (hasResponseLeadingIndentedCodePrefix(stream_ctx.initial_line_prefix.items)) {
            initial_prefix_to_emit = stream_ctx.initial_line_prefix.items;
        }
        stream_ctx.saw_visible_text = true;
        clear_initial_line_prefix = true;
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    var completion = assistant_presentation.TableCompletion{
        .ctx = stream_ctx,
        .deliver = deliverSemanticTable,
    };
    var code_completion = assistant_presentation.CodeBlockCompletion{
        .ctx = stream_ctx,
        .deliver = deliverSemanticCodeBlock,
    };
    var thematic_rule_completion = assistant_presentation.ThematicRuleCompletion{
        .ctx = stream_ctx,
        .deliver = deliverSemanticThematicRule,
    };
    const table_completion: ?*const assistant_presentation.TableCompletion = if (stream_ctx.semantic_presentation != null)
        &completion
    else
        null;
    const semantic_code_completion: ?*const assistant_presentation.CodeBlockCompletion = if (stream_ctx.semantic_presentation != null)
        &code_completion
    else
        null;
    const semantic_thematic_rule_completion: ?*const assistant_presentation.ThematicRuleCompletion = if (stream_ctx.semantic_presentation != null)
        &thematic_rule_completion
    else
        null;
    if (initial_prefix_to_emit) |prefix| {
        try stream_ctx.markdown.pushWithCompletions(alloc, prefix, &out, .{
            .table = table_completion,
            .code = semantic_code_completion,
            .thematic_rule = semantic_thematic_rule_completion,
        });
    }
    try stream_ctx.markdown.pushWithCompletions(alloc, chunk[start..], &out, .{
        .table = table_completion,
        .code = semantic_code_completion,
        .thematic_rule = semantic_thematic_rule_completion,
    });
    if (out.items.len == 0) return;
    try stream_ctx.hooks.push_text(stream_ctx.hooks.ctx, .{ .assistant_rendered = out.items });
    stream_ctx.recordTextOutput(out.items);
}

pub fn flushAssistantStream(stream_ctx: *StreamChunkContext) !void {
    try flushPendingUtf8(stream_ctx);
    if (stream_ctx.response_language_staging()) return;
    if (!stream_ctx.hooks.render_assistant_text) return;
    const alloc = stream_ctx.alloc;
    stream_ctx.initial_line_prefix.clearRetainingCapacity();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    var completion = assistant_presentation.TableCompletion{
        .ctx = stream_ctx,
        .deliver = deliverSemanticTable,
    };
    var code_completion = assistant_presentation.CodeBlockCompletion{
        .ctx = stream_ctx,
        .deliver = deliverSemanticCodeBlock,
    };
    var thematic_rule_completion = assistant_presentation.ThematicRuleCompletion{
        .ctx = stream_ctx,
        .deliver = deliverSemanticThematicRule,
    };
    const table_completion: ?*const assistant_presentation.TableCompletion = if (stream_ctx.semantic_presentation != null)
        &completion
    else
        null;
    const semantic_code_completion: ?*const assistant_presentation.CodeBlockCompletion = if (stream_ctx.semantic_presentation != null)
        &code_completion
    else
        null;
    const semantic_thematic_rule_completion: ?*const assistant_presentation.ThematicRuleCompletion = if (stream_ctx.semantic_presentation != null)
        &thematic_rule_completion
    else
        null;
    try stream_ctx.markdown.flushWithCompletions(alloc, &out, .{
        .table = table_completion,
        .code = semantic_code_completion,
        .thematic_rule = semantic_thematic_rule_completion,
    });
    if (out.items.len == 0) return;
    const text = if (stream_ctx.trailing_newline_count >= 2 and beginsFootnoteProjection(out.items))
        out.items[1..]
    else
        out.items;
    try stream_ctx.hooks.push_text(stream_ctx.hooks.ctx, .{ .assistant_rendered = text });
    stream_ctx.recordTextOutput(text);
}

fn flushPendingUtf8(stream_ctx: *StreamChunkContext) !void {
    const alloc = stream_ctx.alloc;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    try stream_ctx.reasoning_utf8.finish(alloc, &out);
    if (out.items.len > 0) {
        if (stream_ctx.hooks.push_reasoning_delta) |push| {
            push(stream_ctx.hooks.ctx, out.items) catch |err| {
                debug_trace.logf("agent", "reasoning publication failed err={s}", .{@errorName(err)});
            };
        }
        out.clearRetainingCapacity();
    }
    try stream_ctx.content_utf8.finish(alloc, &out);
    if (out.items.len > 0) {
        try streamAssistantChunk(stream_ctx, out.items);
    }
}

fn beginsFootnoteProjection(text: []const u8) bool {
    return std.mem.startsWith(u8, text, "\n\x1b[2m[");
}

fn deliverSemanticTable(raw: *anyopaque, table: TablePayload, out: *std.ArrayList(u8)) !void {
    const stream_ctx: *StreamChunkContext = @ptrCast(@alignCast(raw));
    const alloc = stream_ctx.alloc;
    if (out.items.len > 0) {
        try stream_ctx.hooks.push_text(stream_ctx.hooks.ctx, .{ .assistant_rendered = out.items });
        stream_ctx.recordTextOutput(out.items);
        out.clearRetainingCapacity();
    }
    var compatibility: std.ArrayList(u8) = .empty;
    defer compatibility.deinit(alloc);
    try assistant_presentation.renderTablePayload(alloc, table, &compatibility);
    const sink = stream_ctx.semantic_presentation orelse return error.MissingTableSink;
    try sink.table(sink.ctx, table);
    stream_ctx.recordSemanticBoundary();
}

fn deliverSemanticCodeBlock(raw: *anyopaque, block: CodeBlockPayload, out: *std.ArrayList(u8)) !void {
    const stream_ctx: *StreamChunkContext = @ptrCast(@alignCast(raw));
    const alloc = stream_ctx.alloc;
    if (out.items.len > 0) {
        try stream_ctx.hooks.push_text(stream_ctx.hooks.ctx, .{ .assistant_rendered = out.items });
        stream_ctx.recordTextOutput(out.items);
        out.clearRetainingCapacity();
    }
    var compatibility: std.ArrayList(u8) = .empty;
    defer compatibility.deinit(alloc);
    try assistant_presentation.renderCodeBlockPayload(alloc, block, &compatibility);
    const sink = stream_ctx.semantic_presentation orelse return error.MissingCodeBlockSink;
    try sink.code_block(sink.ctx, block);
    stream_ctx.recordSemanticBoundary();
}

fn deliverSemanticThematicRule(raw: *anyopaque, out: *std.ArrayList(u8)) !void {
    const stream_ctx: *StreamChunkContext = @ptrCast(@alignCast(raw));
    const alloc = stream_ctx.alloc;
    if (out.items.len > 0) {
        try stream_ctx.hooks.push_text(stream_ctx.hooks.ctx, .{ .assistant_rendered = out.items });
        stream_ctx.recordTextOutput(out.items);
        out.clearRetainingCapacity();
    }
    var compatibility: std.ArrayList(u8) = .empty;
    defer compatibility.deinit(alloc);
    try assistant_presentation.writeHorizontalRule(alloc, &compatibility);
    const sink = stream_ctx.semantic_presentation orelse return error.MissingThematicRuleSink;
    try sink.thematic_rule(sink.ctx);
    stream_ctx.recordSemanticBoundary();
}

pub fn emitProviderLengthNotice(hooks: *const AgentRuntimeDeps, arena: Allocator, disposition: types.ProviderCompletionDisposition) !void {
    if (disposition != .length_limited) return;
    const line = try std.fmt.allocPrint(arena, "response hit provider length limit; output may be incomplete", .{});
    try hooks.push_system_notice(hooks.ctx, line);
}

pub fn finishLengthLimitedToolCallCompletion(
    hooks: *const AgentRuntimeDeps,
    arena: Allocator,
    completion: types.ModelCompletion,
    streamed_content_len: usize,
) ![]const u8 {
    const blocker = "Provider response hit the length limit, so I did not execute the returned tool calls. Latest partial response is preserved above; retry with a narrower prompt or inspect stored tool output before continuing.";
    const has_content = completion.content != null and completion.content.?.len > 0;
    const normalized = if (has_content) try normalizeAssistantTextForDisplay(arena, completion.content.?) else "";
    const rendered = if (normalized.len > 0)
        try std.fmt.allocPrint(arena, "{s}\n\n{s}", .{ normalized, blocker })
    else
        blocker;
    if (!has_content or streamed_content_len == 0) {
        if (has_content) {
            try hooks.push_text(hooks.ctx, .{ .assistant_source = completion.content.? });
            try hooks.push_text(hooks.ctx, .{ .assistant_rendered = normalized });
            try hooks.push_text(hooks.ctx, .{ .operational = "\n\n" });
        }
        try hooks.push_text(hooks.ctx, .{ .operational = blocker });
        try hooks.push_text(hooks.ctx, .{ .operational = "\n" });
    } else {
        try hooks.push_text(hooks.ctx, .{ .operational = "\n" });
        try hooks.push_text(hooks.ctx, .{ .operational = blocker });
        try hooks.push_text(hooks.ctx, .{ .operational = "\n" });
    }
    return rendered;
}

pub fn normalizeAssistantTextForDisplay(alloc: Allocator, raw_text: []const u8) ![]u8 {
    const base = sanitizeAssistantText(raw_text);
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    var saw_visible_text = false;
    var pending_stars: u8 = 0;
    for (base) |byte| {
        if (!saw_visible_text and isTrimmedAssistantPrefixByte(byte)) {
            continue;
        }
        saw_visible_text = true;
        if (byte == '*') {
            if (pending_stars < std.math.maxInt(u8)) {
                pending_stars += 1;
            }
            continue;
        }
        pending_stars = 0;
        if (byte == '`') continue;
        try out.writer.writeByte(byte);
    }
    const rendered = std.mem.trimEnd(u8, out.written(), " \t\r\n");
    const owned = try out.toOwnedSlice();
    if (rendered.len == owned.len) return owned;
    const trimmed = try alloc.dupe(u8, rendered);
    alloc.free(owned);
    return trimmed;
}

pub fn textForCompletedPresentation(raw_text: []const u8, normalized_text: []const u8) []const u8 {
    var lines = std.mem.splitScalar(u8, raw_text, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trimStart(u8, line, " \t");
        if (std.mem.startsWith(u8, trimmed, "```") or std.mem.startsWith(u8, trimmed, "~~~")) {
            return raw_text;
        }
    }
    return normalized_text;
}

fn isTrimmedAssistantPrefixByte(byte: u8) bool {
    return byte == ' ' or byte == '\t' or byte == '\r' or byte == '\n';
}

fn hasResponseLeadingIndentedCodePrefix(prefix: []const u8) bool {
    return prefix.len > 0 and (prefix[0] == '\t' or (prefix.len >= 4 and std.mem.eql(u8, prefix[0..4], "    ")));
}

const NoticeCapture = struct {
    notices: std.ArrayList([]u8) = .empty,
    fn deinit(self: *@This(), alloc: Allocator) void {
        for (self.notices.items) |notice| alloc.free(notice);
        self.notices.deinit(alloc);
    }
    fn hooks(self: *@This()) AgentRuntimeDeps {
        return .{
            .ctx = self,
            .tool_registry = test_tool_registry,
            .append_runtime_context = appendRuntimeContext,
            .request_tool_permission = requestPermission,
            .describe_tool_action = describeAction,
            .describe_tool_action_completed = describeAction,
            .describe_tool_action_denied = describeDenied,
            .permission_target_for_call = permissionTarget,
            .execute_tool_call = execute,
            .publish_committed_file_handoff = publishCommittedFileHandoff,
            .propagate_history_turn = propagateHistory,
            .propagate_grant = propagateGrant,
            .push_event = pushEvent,
            .push_text = pushText,
            .push_diff_block = pushDiff,
            .push_system_notice = systemNotice,
            .push_command_output_complete = commandOutputComplete,
            .push_http_error = httpError,
            .format_tool_execution_error = formatError,
        };
    }
    fn appendRuntimeContext(_: *anyopaque, _: Allocator, _: *std.ArrayList(ChatMessage)) !void {}
    fn requestPermission(_: *anyopaque, _: Allocator, _: ToolCall, _: permission_auto_classifier.ReviewTurnContext, _: PermissionMode, _: []const PermissionGrant, _: ?runtime_tool_contracts.LiveToolAuthority, _: ?runtime_tool_contracts.LivePermissionRevalidation, _: []const []const u8, _: ?[]const u8) !command_admission.PermissionOutcome {
        return .{
            .decision = .once,
            .execution_authority = .ordinary,
        };
    }
    fn describeAction(_: *anyopaque, arena: Allocator, call: ToolCall, _: ?[]const u8, _: []const []const u8) ![]const u8 {
        return arena.dupe(u8, call.name);
    }
    fn describeDenied(_: *anyopaque, arena: Allocator, call: ToolCall, _: ?[]const u8, label: []const u8, _: []const []const u8) ![]const u8 {
        return std.fmt.allocPrint(arena, "{s} {s}", .{ label, call.name });
    }
    fn permissionTarget(_: *anyopaque, arena: Allocator, _: ToolCall, _: []const []const u8) ![]const u8 {
        return arena.dupe(u8, "");
    }
    fn execute(
        _: *anyopaque,
        _: runtime_tool_contracts.ToolExecutionRequest,
    ) !ToolExecutionResult {
        return .{ .model_output = "" };
    }
    fn publishCommittedFileHandoff(
        _: *anyopaque,
        _: file_mutation.CommittedFileHandoff,
    ) SecondaryPublicationReport {
        return .{ .diff = .skipped, .tracker = .skipped };
    }
    fn propagateHistory(_: *anyopaque, _: HistoryTurn) !void {}
    fn propagateGrant(_: *anyopaque, _: []const u8, _: []const u8) !void {}
    fn pushEvent(_: *anyopaque, _: WorkerEvent) !void {}
    fn pushText(_: *anyopaque, _: runtime_deps.TextEmission) !void {}
    fn pushDiff(_: *anyopaque, _: DiffEntryPayload) !void {}
    fn systemNotice(raw: *anyopaque, text: []const u8) !void {
        const self: *@This() = @ptrCast(@alignCast(raw));
        try self.notices.append(std.testing.allocator, try std.testing.allocator.dupe(u8, text));
    }
    fn commandOutputComplete(_: *anyopaque, _: ?types.ToolLifecycleId) !void {}
    fn httpError(_: *anyopaque, _: std.http.Status, _: []const u8, _: ?types.CredentialSource) !void {}
    fn formatError(_: *anyopaque, arena: Allocator, _: []const u8, err: anyerror) ![]const u8 {
        return std.fmt.allocPrint(arena, "{s}", .{@errorName(err)});
    }
};

const StreamCapture = struct {
    lifecycle_events: std.ArrayList(types.ToolLifecycleEvent) = .empty,
    source_spans: std.ArrayList([]u8) = .empty,
    text_spans: std.ArrayList([]u8) = .empty,
    tables: std.ArrayList(TablePayload) = .empty,
    code_blocks: std.ArrayList(assistant_presentation.CodeBlockPayload) = .empty,
    thematic_rule_count: usize = 0,
    token_progress_updates: std.ArrayList(types.TurnTokenProgress) = .empty,
    phase_updates: std.ArrayList(types.TurnPhase) = .empty,
    trace: std.ArrayList(StreamTraceEntry) = .empty,
    presentation_order: std.ArrayList(PresentationEntry) = .empty,
    capture_alloc: Allocator = std.testing.allocator,
    event_error: ?anyerror = null,
    source_error: ?anyerror = null,
    text_error: ?anyerror = null,
    lifecycle_error: ?anyerror = null,
    event_calls: usize = 0,
    source_calls: usize = 0,
    text_calls: usize = 0,
    lifecycle_calls: usize = 0,
    fn deinit(self: *@This(), alloc: Allocator) void {
        self.lifecycle_events.deinit(alloc);
        for (self.source_spans.items) |text| alloc.free(text);
        self.source_spans.deinit(alloc);
        for (self.text_spans.items) |text| alloc.free(text);
        self.text_spans.deinit(alloc);
        for (self.tables.items) |*table| table.deinit(alloc);
        self.tables.deinit(alloc);
        for (self.code_blocks.items) |*block| block.deinit(alloc);
        self.code_blocks.deinit(alloc);
        self.token_progress_updates.deinit(alloc);
        self.phase_updates.deinit(alloc);
        self.trace.deinit(alloc);
        self.presentation_order.deinit(alloc);
    }
    fn hooks(self: *@This()) AgentRuntimeDeps {
        return .{
            .ctx = self,
            .tool_registry = test_tool_registry,
            .append_runtime_context = noopAppendRuntimeContext,
            .request_tool_permission = noopRequestPermission,
            .describe_tool_action = noopDescribeAction,
            .describe_tool_action_completed = noopDescribeAction,
            .describe_tool_action_denied = noopDescribeDenied,
            .permission_target_for_call = noopPermissionTarget,
            .execute_tool_call = noopExecute,
            .publish_committed_file_handoff = noopPublishCommittedFileHandoff,
            .propagate_history_turn = noopPropagateHistory,
            .propagate_grant = noopPropagateGrant,
            .push_event = captureEvent,
            .push_text = captureText,
            .push_tool_lifecycle = captureToolLifecycle,
            .push_diff_block = noopPushDiff,
            .push_system_notice = noopSystemNotice,
            .push_command_output_complete = noopCommandOutputComplete,
            .push_http_error = noopHttpError,
            .format_tool_execution_error = noopFormatError,
        };
    }
    fn semanticPresentationSink(self: *@This()) SemanticPresentationSink {
        return .{
            .ctx = self,
            .table = captureTable,
            .code_block = captureCodeBlock,
            .thematic_rule = captureThematicRule,
        };
    }
    fn noopAppendRuntimeContext(_: *anyopaque, _: Allocator, _: *std.ArrayList(ChatMessage)) !void {}
    fn noopRequestPermission(_: *anyopaque, _: Allocator, _: ToolCall, _: permission_auto_classifier.ReviewTurnContext, _: PermissionMode, _: []const PermissionGrant, _: ?runtime_tool_contracts.LiveToolAuthority, _: ?runtime_tool_contracts.LivePermissionRevalidation, _: []const []const u8, _: ?[]const u8) !command_admission.PermissionOutcome {
        return .{ .decision = .once, .execution_authority = .ordinary };
    }
    fn noopDescribeAction(_: *anyopaque, arena: Allocator, call: ToolCall, _: ?[]const u8, _: []const []const u8) ![]const u8 {
        return arena.dupe(u8, call.name);
    }
    fn noopDescribeDenied(_: *anyopaque, arena: Allocator, call: ToolCall, _: ?[]const u8, label: []const u8, _: []const []const u8) ![]const u8 {
        return std.fmt.allocPrint(arena, "{s} {s}", .{ label, call.name });
    }
    fn noopPermissionTarget(_: *anyopaque, arena: Allocator, _: ToolCall, _: []const []const u8) ![]const u8 {
        return arena.dupe(u8, "");
    }
    fn noopExecute(_: *anyopaque, _: runtime_tool_contracts.ToolExecutionRequest) !ToolExecutionResult {
        return .{ .model_output = "" };
    }
    fn noopPublishCommittedFileHandoff(_: *anyopaque, _: file_mutation.CommittedFileHandoff) SecondaryPublicationReport {
        return .{ .diff = .skipped, .tracker = .skipped };
    }
    fn noopPropagateHistory(_: *anyopaque, _: HistoryTurn) !void {}
    fn noopPropagateGrant(_: *anyopaque, _: []const u8, _: []const u8) !void {}
    fn noopPushDiff(_: *anyopaque, _: DiffEntryPayload) !void {}
    fn noopSystemNotice(_: *anyopaque, _: []const u8) !void {}
    fn noopCommandOutputComplete(_: *anyopaque, _: ?types.ToolLifecycleId) !void {}
    fn noopHttpError(_: *anyopaque, _: std.http.Status, _: []const u8, _: ?types.CredentialSource) !void {}
    fn noopFormatError(_: *anyopaque, arena: Allocator, _: []const u8, err: anyerror) ![]const u8 {
        return std.fmt.allocPrint(arena, "{s}", .{@errorName(err)});
    }
    fn captureToolLifecycle(raw: *anyopaque, event: types.ToolLifecycleEvent) !void {
        const self: *StreamCapture = @ptrCast(@alignCast(raw));
        self.lifecycle_calls += 1;
        if (self.lifecycle_error) |err| return err;
        try self.lifecycle_events.append(self.capture_alloc, event);
        const index = self.lifecycle_events.items.len - 1;
        switch (event) {
            .provisional => try self.trace.append(self.capture_alloc, .{ .provisional = index }),
            .progress => try self.trace.append(self.capture_alloc, .{ .progress = index }),
            else => {},
        }
    }
    fn captureEvent(raw: *anyopaque, event: WorkerEvent) !void {
        const self: *StreamCapture = @ptrCast(@alignCast(raw));
        self.event_calls += 1;
        if (self.event_error) |err| return err;
        const progress = switch (event) {
            .turn_token_update => |update| update,
            .turn_phase_update => |update| {
                try self.phase_updates.append(self.capture_alloc, update.phase);
                try self.trace.append(self.capture_alloc, .{ .turn_phase = update.phase });
                return;
            },
            else => return,
        };
        try self.token_progress_updates.append(self.capture_alloc, progress);
    }
    fn captureText(raw: *anyopaque, emission: runtime_deps.TextEmission) !void {
        const self: *StreamCapture = @ptrCast(@alignCast(raw));
        switch (emission) {
            .assistant_started => return,
            .assistant_source => |text| {
                self.source_calls += 1;
                if (self.source_error) |err| return err;
                try self.source_spans.ensureUnusedCapacity(self.capture_alloc, 1);
                const owned = try self.capture_alloc.dupe(u8, text);
                self.source_spans.appendAssumeCapacity(owned);
                return;
            },
            .assistant_rendered, .assistant_restarted, .operational => {},
        }
        self.text_calls += 1;
        if (self.text_error) |err| return err;
        const text = switch (emission) {
            .assistant_started => unreachable,
            .assistant_source => unreachable,
            .assistant_rendered => |text| text,
            .assistant_restarted => |text| text,
            .operational => |text| text,
        };
        try self.text_spans.ensureUnusedCapacity(self.capture_alloc, 1);
        try self.presentation_order.ensureUnusedCapacity(self.capture_alloc, 1);
        try self.trace.ensureUnusedCapacity(self.capture_alloc, 1);
        const owned = try self.capture_alloc.dupe(u8, text);
        self.text_spans.appendAssumeCapacity(owned);
        self.presentation_order.appendAssumeCapacity(.text);
        self.trace.appendAssumeCapacity(.{ .text = self.text_spans.items.len - 1 });
    }
    fn captureTable(raw: *anyopaque, table: TablePayload) !void {
        const self: *StreamCapture = @ptrCast(@alignCast(raw));
        try self.tables.ensureUnusedCapacity(self.capture_alloc, 1);
        try self.presentation_order.ensureUnusedCapacity(self.capture_alloc, 1);
        self.tables.appendAssumeCapacity(table);
        self.presentation_order.appendAssumeCapacity(.table);
    }
    fn captureCodeBlock(raw: *anyopaque, block: assistant_presentation.CodeBlockPayload) !void {
        const self: *StreamCapture = @ptrCast(@alignCast(raw));
        try self.code_blocks.ensureUnusedCapacity(self.capture_alloc, 1);
        try self.presentation_order.ensureUnusedCapacity(self.capture_alloc, 1);
        self.code_blocks.appendAssumeCapacity(block);
        self.presentation_order.appendAssumeCapacity(.code_block);
    }
    fn captureThematicRule(raw: *anyopaque) !void {
        const self: *StreamCapture = @ptrCast(@alignCast(raw));
        try self.presentation_order.append(self.capture_alloc, .thematic_rule);
        self.thematic_rule_count += 1;
    }
};

const PresentationEntry = enum { text, table, code_block, thematic_rule };

const StreamTraceEntry = union(enum) {
    text: usize,
    provisional: usize,
    progress: usize,
    turn_phase: types.TurnPhase,
};

fn checkStreamPresentationAllocationFailures(alloc: Allocator) !void {
    var capture = StreamCapture{ .capture_alloc = alloc };
    defer capture.deinit(alloc);
    var hook_set = capture.hooks();
    var stream_ctx = StreamChunkContext{ .hooks = &hook_set, .turn_id = 1, .alloc = alloc };
    defer stream_ctx.deinit();
    try streamAssistantChunk(&stream_ctx, "**rendered**\n");
    try streamAssistantChunk(&stream_ctx, "buffered **flush**");
    try flushAssistantStream(&stream_ctx);
    try std.testing.expectEqualStrings(
        "**rendered**\nbuffered **flush**",
        stream_ctx.raw_text.items,
    );
    try std.testing.expectEqual(@as(usize, 2), capture.text_spans.items.len);
}

fn checkSemanticTableCaptureAllocationFailures(alloc: Allocator) !void {
    var capture = StreamCapture{ .capture_alloc = alloc };
    defer capture.deinit(alloc);
    var hook_set = capture.hooks();
    var stream_ctx = StreamChunkContext{
        .hooks = &hook_set,
        .semantic_presentation = capture.semanticPresentationSink(),
        .turn_id = 1,
        .alloc = alloc,
    };
    defer stream_ctx.deinit();
    try streamAssistantChunk(
        &stream_ctx,
        "| Name | Count |\n" ++
            "|------|------:|\n" ++
            "| api  | 7     |\n",
    );
    try flushAssistantStream(&stream_ctx);
    try std.testing.expectEqual(@as(usize, 1), capture.tables.items.len);
}

fn checkSemanticCodeBlockCaptureAllocationFailures(alloc: Allocator) !void {
    var capture = StreamCapture{ .capture_alloc = alloc };
    defer capture.deinit(alloc);
    var hook_set = capture.hooks();
    var stream_ctx = StreamChunkContext{
        .hooks = &hook_set,
        .semantic_presentation = capture.semanticPresentationSink(),
        .turn_id = 1,
        .alloc = alloc,
    };
    defer stream_ctx.deinit();
    try streamAssistantChunk(
        &stream_ctx,
        "    const value = 1;\n" ++
            "after code\n",
    );
    try std.testing.expectEqual(@as(usize, 1), capture.code_blocks.items.len);
}

test "streaming repetition breaker: discardRepetitiveAttempt clears text and emits empty restart when accepted" {
    const alloc = std.testing.allocator;
    const Log = struct {
        restarts: usize = 0,
        starts: usize = 0,
        non_empty_restart: bool = false,
        fn pushText(raw: *anyopaque, emission: runtime_deps.TextEmission) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            switch (emission) {
                .assistant_restarted => |t| {
                    self.restarts += 1;
                    if (t.len > 0) self.non_empty_restart = true;
                },
                .assistant_started => self.starts += 1,
                else => {},
            }
        }
        fn pushEvent(_: *anyopaque, _: WorkerEvent) !void {}
    };
    var capture = StreamCapture{};
    defer capture.deinit(alloc);
    var hook_set = capture.hooks();
    var log = Log{};
    hook_set.ctx = @ptrCast(&log);
    hook_set.push_text = Log.pushText;
    hook_set.push_event = Log.pushEvent;
    var stream_ctx = StreamChunkContext{
        .hooks = &hook_set,
        .semantic_presentation = capture.semanticPresentationSink(),
        .turn_id = 1,
        .alloc = alloc,
    };
    defer stream_ctx.deinit();

    try stream_ctx.discardRepetitiveAttempt();
    try std.testing.expectEqual(@as(usize, 0), log.restarts);
    try std.testing.expectEqual(@as(usize, 0), log.starts);

    try stream_ctx.interrupted_source.appendSlice(alloc, "STALE_PRIOR");
    try streamAssistantChunk(&stream_ctx, "REPEATING_DRAFT");
    const starts_before = log.starts;
    try stream_ctx.discardRepetitiveAttempt();
    try std.testing.expectEqualStrings("", stream_ctx.raw_text.items);
    try std.testing.expectEqualStrings("", stream_ctx.interrupted_source.items);
    try std.testing.expectEqual(@as(usize, 1), log.restarts);
    try std.testing.expect(!log.non_empty_restart);
    try std.testing.expectEqual(starts_before + 1, log.starts);

    noteProviderToolStart(&stream_ctx, "exa_search");
    try std.testing.expect(stream_ctx.saw_provider_tool_start);
    try std.testing.expect(!stream_ctx.saw_unrepeatable_provider_tool_start);
    noteProviderToolStart(&stream_ctx, "");
    try std.testing.expect(stream_ctx.saw_unrepeatable_provider_tool_start);
    try stream_ctx.discardRepetitiveAttempt();
    noteProviderToolStart(&stream_ctx, "code_execution");
    try std.testing.expect(stream_ctx.saw_unrepeatable_provider_tool_start);
}

test "streaming imitated message cuts the reply before it and keeps the model's own text" {
    const alloc = std.testing.allocator;
    const Log = struct {
        rendered: std.ArrayList(u8) = .empty,
        fn pushText(raw: *anyopaque, emission: runtime_deps.TextEmission) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            switch (emission) {
                .assistant_rendered => |text| try self.rendered.appendSlice(alloc, text),
                else => {},
            }
        }
        fn pushEvent(_: *anyopaque, _: WorkerEvent) !void {}
    };
    var capture = StreamCapture{};
    defer capture.deinit(alloc);
    var hook_set = capture.hooks();
    var log = Log{};
    defer log.rendered.deinit(alloc);
    hook_set.ctx = @ptrCast(&log);
    hook_set.push_text = Log.pushText;
    hook_set.push_event = Log.pushEvent;
    var stream_ctx = StreamChunkContext{
        .hooks = &hook_set,
        .turn_id = 1,
        .alloc = alloc,
    };
    defer stream_ctx.deinit();
    const frame = std.mem.trimEnd(u8, @import("../../shared/agent_frame.zig").report_header, "\n");
    const imitated = try std.mem.concat(alloc, u8, &.{ "user\n", frame, "\n{}" });
    defer alloc.free(imitated);
    onStreamContentChunk(&stream_ctx, "Waiting.\n");
    onStreamContentChunk(&stream_ctx, imitated);
    finishStreamContent(&stream_ctx);
    try std.testing.expect(stream_ctx.own_reply.cut);
    try std.testing.expectEqualStrings("Waiting.\n", stream_ctx.raw_text.items);
    try std.testing.expectEqualStrings("Waiting.\n", log.rendered.items);
}
