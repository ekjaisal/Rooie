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
const agent_stream_provider = @import("../stream_provider.zig");
const runtime_gateway_step = @import("gateway_step.zig");
const compactor = @import("../../compactor/compactor.zig");
const session_usage = @import("../../session/session_usage.zig");
const model_capabilities = @import("../../config/model_capabilities.zig");
const model_provider = @import("../../config/model_provider.zig");
const debug_trace = @import("../../shared/debug_trace.zig");
const gateway_error_format = @import("../../shared/gateway_error_format.zig");
const text_utils = @import("../../shared/text_utils.zig");
const types = @import("../../shared/types.zig");

const Allocator = std.mem.Allocator;

pub const Request = struct {
    stream_provider: agent_stream_provider.Provider,
    credential: agent_stream_provider.CredentialLease,
    session_id: ?[]const u8 = null,
    model: []const u8,
    retry_count: usize,
    cancel_flag: *std.atomic.Value(bool),
    provider_options: model_capabilities.ResolvedProviderOptions = .{},
    max_output_tokens: ?u32 = null,
    max_bytes: usize,
    usage: ?*session_usage.Usage = null,
    usage_allocator: Allocator = std.heap.c_allocator,
    trace_ctx: debug_trace.TraceContext,
    system: []const u8,
    user: []const u8,
    conversation: ?agent_stream_provider.RequestData = null,
    usage_out: ?*types.Usage = null,
    window_unknown: bool = false,
    last_taken_bytes: ?usize = null,
};

fn requestTextBytes(request: Request) usize {
    var bytes = request.system.len + request.user.len;
    if (request.conversation) |sent| {
        for (sent.messages) |message| {
            if (message.content) |content| bytes += content.len;
        }
    }
    return bytes;
}

pub const Reason = enum {
    transport,
    provider,
    tool_call,
    incomplete,
    truncated,
};

pub const Outcome = union(enum) {
    text: []u8,
    failed: struct { reason: Reason, detail: []u8, context_overflow: bool = false },
};

pub const Error = error{ Cancelled, OutOfMemory };

pub fn complete(alloc: Allocator, request: Request) Error!Outcome {
    if (request.cancel_flag.load(.seq_cst)) return error.Cancelled;
    const instructions = [_]types.ChatMessage{.{ .role = .system, .content = request.system }};
    const user: types.ChatMessage = .{ .role = .user, .content = request.user };
    const alone = [_]types.ChatMessage{user};
    const conversation = request.conversation;
    const messages: []const types.ChatMessage = if (conversation) |sent| joined: {
        const all = try alloc.alloc(types.ChatMessage, sent.messages.len + 1);
        @memcpy(all[0..sent.messages.len], sent.messages);
        all[sent.messages.len] = user;
        break :joined all;
    } else &alone;
    defer if (conversation != null) alloc.free(messages);
    var capture = StreamCapture{ .alloc = alloc, .max_bytes = request.max_bytes };
    defer capture.deinit();
    var delivery = runtime_gateway_step.DeliveryCertainty.init();
    var attempt_evidence: agent_stream_provider.AttemptEvidence = .{};
    var streamed = runtime_gateway_step.streamModelCompletion(
        request.stream_provider,
        alloc,
        .{
            .credential = request.credential,
            .session_id = request.session_id,
            .model = request.model,
            .retry_count = request.retry_count,
            .instructions = if (conversation) |sent| sent.instructions else &instructions,
            .messages = messages,
            .tools = if (conversation) |sent| sent.tools else .{},
            .tool_choice = if (conversation) |sent| sent.tool_choice else .none,
            .vision_mode = if (conversation) |sent| sent.vision_mode else .unavailable,
            .verified_images = if (conversation) |sent| sent.verified_images else null,
            .provider_options = request.provider_options,
            .max_output_tokens = request.max_output_tokens,
            .budget = .{ .cancel_flag = request.cancel_flag },
            .content_capture_limit = request.max_bytes,
            .delivery = &delivery,
            .attempt_evidence = &attempt_evidence,
            .events = .{ .context = &capture, .emit_fn = onEvent },
            .admission = .{},
            .cancel_flag = request.cancel_flag,
            .trace_ctx = request.trace_ctx,
        },
        request.usage,
        request.usage_allocator,
    ) catch |err| switch (err) {
        error.Cancelled => return error.Cancelled,
        error.OutOfMemory => return error.OutOfMemory,
        else => return failed(alloc, .transport, "err={s}", .{@errorName(err)}),
    };
    defer streamed.deinit(alloc);
    if (request.cancel_flag.load(.seq_cst)) return error.Cancelled;
    const completion = switch (streamed) {
        .failed => |failure| {
            const raw_detail = failure.detail orelse "";
            const masked = text_utils.maskSecrets(alloc, raw_detail) catch return error.OutOfMemory;
            defer if (masked.ptr != raw_detail.ptr) alloc.free(masked);
            var detail_buf: [512]u8 = undefined;
            const safe_detail = debug_trace.preview(debug_trace.terminalPreview(&detail_buf, masked), 240);
            var outcome = try failed(alloc, .provider, "kind={s} detail={s}", .{ @tagName(failure.kind), safe_detail });
            outcome.failed.context_overflow = agent_stream_provider.isContextOverflow(failure) or
                agent_stream_provider.refusedForLength(failure, .{
                    .names_no_cause = gateway_error_format.namesNoCause(alloc, failure.detail orelse ""),
                    .window_unknown = request.window_unknown,
                    .request_bytes = requestTextBytes(request),
                    .last_taken_bytes = request.last_taken_bytes,
                    .out_of_credits = gateway_error_format.namesOutOfCredits(alloc, failure.detail orelse ""),
                });
            return outcome;
        },
        .completed => |completed| completed.completion,
    };
    if (request.usage_out) |usage| usage.* = completion.usage;
    if (capture.failed) return error.OutOfMemory;
    if (!capture.saw_content) if (completion.content) |content| capture.append(content) catch return error.OutOfMemory;
    if (capture.saw_tool_call or completion.tool_calls.len > 0) return failed(alloc, .tool_call, "", .{});
    if (completion.finish_reason != .stop) {
        return failed(alloc, .incomplete, "finish_reason={s} bytes={d}", .{ if (completion.finish_reason) |reason| @tagName(reason) else "missing", capture.text.items.len });
    }
    if (capture.observed_bytes > capture.text.items.len or !std.unicode.utf8ValidateSlice(capture.text.items)) {
        return failed(alloc, .truncated, "bytes={d}", .{capture.observed_bytes});
    }
    return .{ .text = try alloc.dupe(u8, capture.text.items) };
}

fn failed(alloc: Allocator, reason: Reason, comptime fmt: []const u8, args: anytype) Error!Outcome {
    return .{ .failed = .{ .reason = reason, .detail = try std.fmt.allocPrint(alloc, fmt, args) } };
}

const StreamCapture = struct {
    alloc: Allocator,
    max_bytes: usize,
    text: std.ArrayList(u8) = .empty,
    observed_bytes: usize = 0,
    saw_content: bool = false,
    saw_tool_call: bool = false,
    failed: bool = false,
    fn deinit(self: *StreamCapture) void {
        self.text.deinit(self.alloc);
    }
    fn append(self: *StreamCapture, chunk: []const u8) !void {
        self.saw_content = self.saw_content or chunk.len > 0;
        self.observed_bytes +|= chunk.len;
        const room = self.max_bytes -| self.text.items.len;
        try self.text.appendSlice(self.alloc, chunk[0..@min(chunk.len, room)]);
    }
};

fn onEvent(raw: *anyopaque, event: agent_stream_provider.Event) void {
    const capture: *StreamCapture = @ptrCast(@alignCast(raw));
    switch (event) {
        .content_delta => |chunk| capture.append(chunk) catch {
            capture.failed = true;
        },
        .tool_started => capture.saw_tool_call = true,
        .reasoning_delta, .tool_input_delta => {},
    }
}

pub const CompactorCaller = struct {
    stream_provider: agent_stream_provider.Provider,
    provider: model_provider.ProviderId,
    model: []const u8,
    api_key: []const u8,
    credential_source: ?types.CredentialSource = null,
    account_id: ?[]const u8 = null,
    session_id: ?[]const u8 = null,
    retry_count: usize,
    provider_options: model_capabilities.ResolvedProviderOptions = .{},
    max_output_tokens: ?u32 = null,
    capabilities_context: *anyopaque,
    capabilities_fn: *const fn (context: *anyopaque, model: []const u8) model_capabilities.Capabilities,
    usage: ?*session_usage.Usage = null,
    usage_allocator: Allocator = std.heap.c_allocator,
    conversation: ?agent_stream_provider.RequestData = null,
    last_taken_bytes: ?usize = null,
    pub fn caller(self: *CompactorCaller) compactor.ModelCaller {
        return .{
            .context = self,
            .vtable = &.{ .capabilities = capabilities, .send = send },
            .model = self.model,
            .provider = self.provider,
            .credential_source = self.credential_source,
            .sends_after_conversation = self.conversation != null,
        };
    }
    fn capabilities(context: *anyopaque, model: []const u8) model_capabilities.Capabilities {
        const self: *CompactorCaller = @ptrCast(@alignCast(context));
        return self.capabilities_fn(self.capabilities_context, model);
    }
    fn send(context: *anyopaque, alloc: Allocator, call: compactor.Call) compactor.CallError!compactor.Reply {
        const self: *CompactorCaller = @ptrCast(@alignCast(context));
        const own = std.mem.eql(u8, call.model, self.model);
        var conversation: ?agent_stream_provider.RequestData = null;
        if (call.after_conversation) {
            if (!own or self.conversation == null) return .{ .failed = .{ .reason = .provider, .detail = try alloc.dupe(u8, "kind=no_conversation") } };
            conversation = self.conversation;
        }
        var options: model_capabilities.ResolvedProviderOptions = if (conversation) |sent| sent.provider_options else if (own) self.provider_options else .{
            .prompt_caching = self.provider_options.prompt_caching,
        };
        if (conversation == null) options.reasoning = call.reasoning;
        options.ultrafast = false;
        var usage: types.Usage = .{};
        const outcome = try complete(alloc, .{
            .stream_provider = self.stream_provider,
            .credential = if (self.credential_source == .host_managed) .host_managed else .{ .direct = .{
                .secret_bytes = self.api_key,
                .source = self.credential_source,
                .account_id = self.account_id,
            } },
            .session_id = self.session_id,
            .model = call.model,
            .retry_count = self.retry_count,
            .cancel_flag = call.cancel_flag,
            .provider_options = options,
            .max_output_tokens = if (own) self.max_output_tokens else model_capabilities.requestOutputTokens(self.capabilities_fn(self.capabilities_context, call.model)),
            .max_bytes = call.max_bytes,
            .usage = self.usage,
            .usage_allocator = self.usage_allocator,
            .trace_ctx = call.trace_ctx,
            .system = call.system,
            .user = call.user,
            .conversation = conversation,
            .usage_out = &usage,
            .window_unknown = self.capabilities_fn(self.capabilities_context, call.model).context_window == null,
            .last_taken_bytes = if (own) self.last_taken_bytes else null,
        });
        compactor.traceLog(false, "compaction model call model={s} after_conversation={} input_tokens={any} cache_read_tokens={any} cache_write_tokens={any} output_tokens={any}", .{
            call.model,               call.after_conversation, usage.input_tokens, usage.cache_read_tokens,
            usage.cache_write_tokens, usage.output_tokens,
        });
        return switch (outcome) {
            .text => |text| .{ .text = text },
            .failed => |failure| .{ .failed = .{
                .reason = if (failure.context_overflow) .overflow else switch (failure.reason) {
                    .transport => .transport,
                    .provider => .provider,
                    .tool_call => .tool_call,
                    .incomplete => .incomplete,
                    .truncated => .truncated,
                },
                .detail = failure.detail,
            } },
        };
    }
};

test "a summary refused with no cause reads as overflow only when it outgrew what the model took and its window is unknown" {
    const testing = std.testing;
    const Fake = struct {
        detail: []const u8,
        fn stream(raw: ?*anyopaque, alloc: Allocator, request: agent_stream_provider.ModelRequest) !runtime_gateway_step.StreamResult {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            try request.admission.admit();
            return .{ .failed = .{ .kind = .invalid_request, .detail = try alloc.dupe(u8, self.detail), .ownership = .owned } };
        }
    };
    const summary_text = "word " ** 2000;
    const Case = struct {
        name: []const u8,
        detail: []const u8 = "{\"error\":{\"message\":\"Bad Request\"}}",
        window_unknown: bool = true,
        last_taken_bytes: ?usize = 1_000,
        expected_overflow: bool = true,
    };
    const cases = [_]Case{
        .{ .name = "outgrew what the model took" },
        .{ .name = "plain text Bad Request", .detail = "Bad Request" },
        .{ .name = "no larger than what the model took", .last_taken_bytes = 1_000_000, .expected_overflow = false },
        .{ .name = "nothing known to have worked", .last_taken_bytes = null, .expected_overflow = false },
        .{ .name = "known context window", .window_unknown = false, .expected_overflow = false },
        .{ .name = "invalid tool schema", .detail = "{\"error\":{\"message\":\"Bad Request: invalid tool schema\"}}", .expected_overflow = false },
        .{ .name = "bad parameter", .detail = "{\"error\":{\"message\":\"Invalid value for parameter temperature\",\"type\":\"invalid_request_error\"}}", .expected_overflow = false },
    };
    var cancel = std.atomic.Value(bool).init(false);
    for (cases) |case| {
        errdefer std.debug.print("case: {s}\n", .{case.name});
        var fake = Fake{ .detail = case.detail };
        const outcome = try complete(testing.allocator, .{
            .stream_provider = .{ .context = &fake, .stream_fn = Fake.stream },
            .credential = .{ .direct = .{} },
            .model = "private/model",
            .retry_count = 0,
            .cancel_flag = &cancel,
            .max_bytes = 1024,
            .trace_ctx = .{},
            .system = "Summarize.",
            .user = summary_text,
            .window_unknown = case.window_unknown,
            .last_taken_bytes = case.last_taken_bytes,
        });
        switch (outcome) {
            .text => |text| {
                testing.allocator.free(text);
                return error.TestUnexpectedResult;
            },
            .failed => |failure| {
                defer testing.allocator.free(failure.detail);
                try testing.expectEqual(Reason.provider, failure.reason);
                try testing.expectEqual(case.expected_overflow, failure.context_overflow);
            },
        }
    }
}
