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
const model_capabilities = @import("../config/model_capabilities.zig");
const image_attachments = @import("../images/image_attachments.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const text_utils = @import("../shared/text_utils.zig");
const types = @import("../shared/types.zig");
const tool_dispatch = @import("../tooling/tool_dispatch.zig");
const model_tool_schema = @import("../tooling/model_tool_schema.zig");
const model_provider = @import("../config/model_provider.zig");
const credential_authority = @import("../auth/credential_authority.zig");

const Allocator = std.mem.Allocator;

pub const StreamCallback = *const fn (ctx: *anyopaque, chunk: []const u8) void;
pub const ToolStartCallback = *const fn (
    ctx: *anyopaque,
    tool_id: []const u8,
    tool_name: []const u8,
    label_value: ?[]const u8,
    arguments_json: ?[]const u8,
) void;

pub const Event = union(enum) {
    content_delta: []const u8,
    reasoning_delta: []const u8,
    tool_started: struct {
        id: []const u8,
        name: []const u8,
        label: ?[]const u8 = null,
        arguments_json: ?[]const u8 = null,
    },
    tool_input_delta: []const u8,
};

pub const EventSink = struct {
    context: *anyopaque,
    emit_fn: *const fn (context: *anyopaque, event: Event) void,
    pub fn emit(self: EventSink, event: Event) void {
        self.emit_fn(self.context, event);
    }
};

pub const Admission = struct {
    context: ?*anyopaque = null,
    admit_fn: ?*const fn (context: *anyopaque) anyerror!void = null,
    pub fn admit(self: Admission) !void {
        const admit_fn = self.admit_fn orelse return error.ProviderAdmissionMissing;
        try admit_fn(self.context orelse return error.ProviderAdmissionMissing);
    }
};

pub const DeliveryCertainty = struct {
    state: std.atomic.Value(State) = .init(.definitely_unsent),
    pub const State = enum(u8) {
        definitely_unsent,
        possibly_sent,
    };
    pub fn init() DeliveryCertainty {
        return .{};
    }
    pub fn markPossiblySent(self: *DeliveryCertainty) void {
        self.state.store(.possibly_sent, .seq_cst);
    }
    pub fn load(self: *const DeliveryCertainty) State {
        return self.state.load(.seq_cst);
    }
};

pub const ProviderAttemptOwner = enum {
    transport,
    agent,
};

pub const NetworkFailureCause = enum {
    transport_interrupted,
    system_resumed,
    connectivity_lost,
    stream_stalled,
};

pub const NetworkFailureEvidence = struct {
    cause: NetworkFailureCause,
    delivery: DeliveryCertainty.State,
};

pub const AttemptEvidence = struct {
    provider_admitted: bool = false,
    network_failure: ?NetworkFailureEvidence = null,
};

pub const VisionMode = enum {
    unavailable,
    optional,
    required,
};

pub const BuildBudget = struct {
    deadline: ?std.Io.Clock.Timestamp = null,
    cancel_flag: ?*std.atomic.Value(bool) = null,
};

pub const StructuredResponseFormat = struct {
    name: []const u8,
    description: []const u8,
    schema: std.json.Value,
};

pub const DynamicFunctionTool = struct {
    name: []const u8,
    description: []const u8,
    input_schema: std.json.Value,
    mcp_binding: ?types.McpToolBinding = null,
};

pub const ToolSelection = struct {
    registry: tool_dispatch.Registry = .{},
    advertised_names: []const []const u8 = &.{},
    advertised_functions: []const model_tool_schema.FunctionSchema = &.{},
    additional_functions: []const model_tool_schema.FunctionSchema = &.{},
    selected_dynamic: []const DynamicFunctionTool = &.{},
    pub fn advertisedFunction(self: ToolSelection, name: []const u8) ?model_tool_schema.FunctionSchema {
        for (self.advertised_functions) |function| {
            if (std.mem.eql(u8, function.name, name)) return function;
        }
        return null;
    }
};

pub const CredentialLease = types.CredentialLease;

pub const RequestData = struct {
    model: []const u8,
    instructions: []const types.ChatMessage = &.{},
    messages: []const types.ChatMessage,
    tools: ToolSelection = .{},
    tool_choice: types.ToolChoice,
    vision_mode: VisionMode = .unavailable,
    provider_options: model_capabilities.ResolvedProviderOptions,
    max_output_tokens: ?u32 = null,
    budget: ?BuildBudget = null,
    verified_images: ?[]const image_attachments.VerifiedSnapshot = null,
    response_format: ?StructuredResponseFormat = null,
    pub fn validatePrompt(self: RequestData) error{InvalidProviderPrompt}!void {
        try validate_prompt_lanes(self.instructions, self.messages);
    }
};

pub fn validate_prompt_lanes(
    instructions: []const types.ChatMessage,
    messages: []const types.ChatMessage,
) error{InvalidProviderPrompt}!void {
    for (instructions) |instruction| {
        if (instruction.role != .system or
            instruction.content == null or
            instruction.images.len != 0 or
            instruction.tool_call_id != null or
            instruction.tool_name != null or
            instruction.tool_calls.len != 0 or
            instruction.provider_replay != null or
            instruction.tool_result_status != null or
            instruction.tool_result_memory != null or
            instruction.permission_feedback)
        {
            return error.InvalidProviderPrompt;
        }
    }
    for (messages) |message| {
        if (message.role == .system) return error.InvalidProviderPrompt;
    }
}

pub const ModelRequest = struct {
    credential: types.CredentialLease,
    session_id: ?[]const u8 = null,
    model: []const u8,
    retry_count: usize,
    instructions: []const types.ChatMessage = &.{},
    messages: []const types.ChatMessage,
    tools: ToolSelection = .{},
    tool_choice: types.ToolChoice,
    vision_mode: VisionMode = .unavailable,
    provider_options: model_capabilities.ResolvedProviderOptions,
    max_output_tokens: ?u32 = null,
    budget: ?BuildBudget = null,
    verified_images: ?[]const image_attachments.VerifiedSnapshot = null,
    response_format: ?StructuredResponseFormat = null,
    prepared_request_body: ?[]const u8 = null,
    trace_ctx: debug_trace.TraceContext,
    content_capture_limit: ?usize,
    deadline: ?std.Io.Clock.Timestamp = null,
    delivery: *DeliveryCertainty,
    attempt_evidence: *AttemptEvidence,
    events: EventSink,
    admission: Admission = .{},
    cancel_flag: *std.atomic.Value(bool),
    provider_attempt_owner: ProviderAttemptOwner = .transport,
    pub fn data(self: ModelRequest) RequestData {
        return .{
            .model = self.model,
            .instructions = self.instructions,
            .messages = self.messages,
            .tools = self.tools,
            .tool_choice = self.tool_choice,
            .vision_mode = self.vision_mode,
            .provider_options = self.provider_options,
            .max_output_tokens = self.max_output_tokens,
            .budget = self.budget,
            .verified_images = self.verified_images,
            .response_format = self.response_format,
        };
    }
};

pub const ResultOwnership = enum {
    borrowed,
    owned,
};

pub const FailureKind = enum {
    invalid_request,
    unauthorized,
    forbidden,
    request_too_large,
    rate_limited,
    server_error,
    bad_gateway,
    unavailable,
    gateway_timeout,
    provider_error,
};

pub const FailureDiagnostics = struct {
    schema: ?[]u8 = null,
    request_shape: ?[]u8 = null,
};

pub const DeferredUsageReference = struct {
    provider: model_provider.ProviderId,
    generation_id: []const u8,
    scope: []const u8,
    account_id: ?[]const u8 = null,
    credential_source: types.CredentialSource,
    credential_identity: ?credential_authority.Identity,
};

pub const UsageUnavailable = enum {
    unbilled,
    possibly_billed,
};

pub const UsageOutcome = union(enum) {
    exact: model_provider.ProviderId,
    deferred: DeferredUsageReference,
    unavailable: UsageUnavailable,
};

pub const Completed = struct {
    completion: types.ModelCompletion = .{},
    usage: UsageOutcome = .{ .unavailable = .unbilled },
    ownership: ResultOwnership = .borrowed,
    usage_ownership: ResultOwnership = .borrowed,
};

pub const Failure = struct {
    kind: FailureKind,
    detail: ?[]u8 = null,
    diagnostics: FailureDiagnostics = .{},
    retry_after_seconds: ?u64 = null,
    ownership: ResultOwnership = .borrowed,
};

pub fn isContextOverflow(failure: Failure) bool {
    if (failure.kind == .request_too_large) return true;
    if (failure.kind != .invalid_request) return false;
    const detail = failure.detail orelse return false;
    inline for (.{
        "context_length_exceeded",
        "exceeds the context window",
        "exceeded the context window",
        "maximum context length",
        "maximum prompt length",
        "input is too long",
        "prompt is too long",
        "too many input tokens",
    }) |needle| {
        if (text_utils.containsIgnoreCase(detail, needle)) return true;
    }
    return false;
}

pub const LengthEvidence = struct {
    /// The error body gives no reason (`gateway_error_format.namesNoCause`).
    names_no_cause: bool = false,
    window_unknown: bool,
    request_bytes: usize,
    last_taken_bytes: ?usize,
    untried_images: usize = 0,
    out_of_credits: bool = false,
};

pub fn refusedForLength(failure: Failure, evidence: LengthEvidence) bool {
    if (failure.kind != .invalid_request) return false;
    if (!evidence.names_no_cause) return false;
    if (!evidence.window_unknown or evidence.untried_images > 0 or evidence.out_of_credits) return false;
    const taken = evidence.last_taken_bytes orelse return false;
    return evidence.request_bytes > taken;
}

pub const Result = union(enum) {
    completed: Completed,
    failed: Failure,
    pub fn dupe(self: Result, alloc: Allocator) Allocator.Error!Result {
        switch (self) {
            .failed => |failure| {
                var copy = Result{ .failed = failure };
                copy.failed.ownership = .owned;
                copy.failed.detail = null;
                copy.failed.diagnostics = .{};
                errdefer copy.deinit(alloc);
                if (failure.detail) |value| copy.failed.detail = try alloc.dupe(u8, value);
                if (failure.diagnostics.schema) |value| copy.failed.diagnostics.schema = try alloc.dupe(u8, value);
                if (failure.diagnostics.request_shape) |value| copy.failed.diagnostics.request_shape = try alloc.dupe(u8, value);
                return copy;
            },
            .completed => |completed| {
                var copy = Result{ .completed = completed };
                copy.completed.ownership = .owned;
                copy.completed.usage = .{ .unavailable = .unbilled };
                copy.completed.usage_ownership = .owned;
                const dst = &copy.completed.completion;
                const src = completed.completion;
                const strings = .{ "content", "generation_id", "resolved_provider", "provider_failure_detail", "provider_state_json" };
                inline for (strings) |field| @field(dst, field) = null;
                dst.tool_calls = &.{};
                dst.billing = null;
                errdefer copy.deinit(alloc);
                inline for (strings) |field| {
                    if (@field(src, field)) |value| @field(dst, field) = try alloc.dupe(u8, value);
                }
                dst.tool_calls = try types.dupeToolCallSlice(alloc, src.tool_calls);
                if (src.billing) |billing| {
                    var owned = billing;
                    owned.model = try alloc.dupe(u8, billing.model);
                    dst.billing = owned;
                }
                const usage: UsageOutcome = switch (completed.usage) {
                    .deferred => |reference| .{ .deferred = try dupeUsageReference(alloc, reference) },
                    else => completed.usage,
                };
                copy.completed.usage = usage;
                return copy;
            },
        }
    }
    pub fn deinit(self: *Result, alloc: Allocator) void {
        switch (self.*) {
            .completed => |completed| if (completed.ownership == .owned) {
                if (completed.completion.content) |content| alloc.free(@constCast(content));
                if (completed.completion.generation_id) |id| alloc.free(@constCast(id));
                if (completed.completion.resolved_provider) |provider| alloc.free(@constCast(provider));
                if (completed.completion.billing) |billing| alloc.free(@constCast(billing.model));
                types.freeToolCallSlice(alloc, @constCast(completed.completion.tool_calls));
                if (completed.completion.provider_failure_detail) |detail| alloc.free(@constCast(detail));
                if (completed.completion.provider_state_json) |state| alloc.free(@constCast(state));
                if (completed.usage_ownership == .owned) switch (completed.usage) {
                    .deferred => |reference| {
                        alloc.free(reference.generation_id);
                        alloc.free(reference.scope);
                        if (reference.account_id) |value| alloc.free(value);
                    },
                    else => {},
                };
            },
            .failed => |failure| if (failure.ownership == .owned) {
                if (failure.detail) |detail| alloc.free(detail);
                if (failure.diagnostics.schema) |schema| alloc.free(schema);
                if (failure.diagnostics.request_shape) |shape| alloc.free(shape);
            },
        }
        self.* = undefined;
    }
};

fn dupeUsageReference(alloc: Allocator, source: DeferredUsageReference) Allocator.Error!DeferredUsageReference {
    const generation_id = try alloc.dupe(u8, source.generation_id);
    errdefer alloc.free(generation_id);
    const scope = try alloc.dupe(u8, source.scope);
    errdefer alloc.free(scope);
    const account_id = if (source.account_id) |value| try alloc.dupe(u8, value) else null;
    return .{
        .provider = source.provider,
        .generation_id = generation_id,
        .scope = scope,
        .account_id = account_id,
        .credential_source = source.credential_source,
        .credential_identity = source.credential_identity,
    };
}

pub inline fn failResult(err: anytype) @TypeOf(err)!Result {
    return @errorCast(failResultDynamic(err));
}

noinline fn failResultDynamic(err: anyerror) anyerror!Result {
    return err;
}

pub const StreamFn = *const fn (
    context: ?*anyopaque,
    alloc: Allocator,
    request: ModelRequest,
) anyerror!Result;

pub const BuildRequestFn = *const fn (
    context: ?*anyopaque,
    alloc: Allocator,
    request: RequestData,
) anyerror![]u8;

pub const Provider = struct {
    context: ?*anyopaque = null,
    stream_fn: StreamFn,
    build_request_fn: ?BuildRequestFn = null,
    project_replay_fn: ?*const fn (Allocator, ?types.ProviderReplay, []const types.ToolCall, bool, bool) anyerror!?types.ProviderReplay = null,
    pub fn projectReplay(self: Provider, arena: Allocator, replay: ?types.ProviderReplay, calls: []const types.ToolCall, text: bool, reasoning: bool) !?types.ProviderReplay {
        if (replay == null) return null;
        const project = self.project_replay_fn orelse return error.ProviderReplayProjectionUnavailable;
        return project(arena, replay, calls, text, reasoning);
    }
    pub fn stream(self: Provider, alloc: Allocator, request: ModelRequest) !Result {
        try request.data().validatePrompt();
        return self.stream_fn(self.context, alloc, request);
    }
    pub fn buildRequest(
        self: Provider,
        alloc: Allocator,
        request: RequestData,
    ) !?[]u8 {
        try request.validatePrompt();
        const build = self.build_request_fn orelse return null;
        return try build(self.context, alloc, request);
    }
};

fn unavailableStream(_: ?*anyopaque, _: Allocator, _: ModelRequest) anyerror!Result {
    return failResult(error.AgentStreamProviderUnavailable);
}

pub const unavailable_provider = Provider{
    .stream_fn = unavailableStream,
};

test "a bare refusal counts as too long only when it outgrew what the model took and its window is unknown" {
    const bare: Failure = .{ .kind = .invalid_request, .detail = @constCast("AI_APICallError: Bad Request") };
    const grown: LengthEvidence = .{ .names_no_cause = true, .window_unknown = true, .request_bytes = 600_000, .last_taken_bytes = 450_000 };
    try std.testing.expect(refusedForLength(bare, grown));

    var gave_a_reason = grown;
    gave_a_reason.names_no_cause = false;
    try std.testing.expect(!refusedForLength(bare, gave_a_reason));

    var not_grown = grown;
    not_grown.request_bytes = 450_000;
    try std.testing.expect(!refusedForLength(bare, not_grown));
    var nothing_taken = grown;
    nothing_taken.last_taken_bytes = null;
    try std.testing.expect(!refusedForLength(bare, nothing_taken));
    var window_known = grown;
    window_known.window_unknown = false;
    try std.testing.expect(!refusedForLength(bare, window_known));
    var new_images = grown;
    new_images.untried_images = 1;
    try std.testing.expect(!refusedForLength(bare, new_images));
    var no_credits = grown;
    no_credits.out_of_credits = true;
    try std.testing.expect(!refusedForLength(bare, no_credits));

    for ([_]FailureKind{ .unauthorized, .forbidden, .request_too_large, .rate_limited, .server_error, .unavailable, .gateway_timeout, .provider_error }) |kind| {
        try std.testing.expect(!refusedForLength(.{ .kind = kind }, grown));
    }
}

test "named context overflow matching is preserved" {
    const overflows = [_][]const u8{
        "{\"error\":{\"code\":\"context_length_exceeded\"}}",
        "AI_APICallError: input exceeds the context window",
        "This model's maximum prompt length is 1000000 but the request contains 1003383 tokens.",
        "AI_APICallError: prompt is too long: 1077372 tokens > 1000000 maximum",
        "This model's maximum context length is 128000 tokens.",
        "too many input tokens",
    };
    for (overflows) |detail| {
        try std.testing.expect(isContextOverflow(.{ .kind = .invalid_request, .detail = @constCast(detail) }));
    }
    try std.testing.expect(isContextOverflow(.{ .kind = .request_too_large }));
    try std.testing.expect(!isContextOverflow(.{ .kind = .invalid_request, .detail = @constCast("invalid tool schema") }));
    try std.testing.expect(!isContextOverflow(.{ .kind = .invalid_request }));
    try std.testing.expect(!isContextOverflow(.{ .kind = .rate_limited, .detail = @constCast("context_length_exceeded") }));
}
