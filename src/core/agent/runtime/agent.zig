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
const model_provider = @import("../../config/model_provider.zig");
const types = @import("../../shared/types.zig");
const checkpoint_codec = @import("checkpoint.zig");
const runtime_prompt_context = @import("prompt_context.zig");
const debug_trace = @import("../../shared/debug_trace.zig");

const Allocator = std.mem.Allocator;

pub const Agent = struct {
    history: std.ArrayList(types.HistoryTurn) = .empty,
    turn_usage: types.Usage = .{},
    fresh: bool = true,
    request_token_calibration: ?RequestTokenCalibrationState = null,
    request_fixed_tokens: ?usize = null,
    learned_context_window: ?LearnedContextWindowState = null,
    last_taken_request: ?LastTakenRequestState = null,
    pub fn deinit(self: *Agent, alloc: Allocator) void {
        self.clearHistory(alloc);
        self.history.deinit(alloc);
        self.* = undefined;
    }
    pub fn learnedContextWindow(self: *const Agent, provider_label: []const u8, model: []const u8) ?usize {
        const state = self.learned_context_window orelse return null;
        if (!model_provider.routeKeyMatches(state.routeSlice(), provider_label, model)) return null;
        return state.tokens;
    }

    pub fn learnedContextWindowForModel(self: *const Agent, model: []const u8) ?usize {
        const state = self.learned_context_window orelse return null;
        const route = state.routeSlice();
        if (model.len == 0 or route.len <= model.len) return null;
        if (route[route.len - model.len - 1] != 0) return null;
        if (!std.mem.endsWith(u8, route, model)) return null;
        return state.tokens;
    }

    pub fn learnContextWindow(self: *Agent, route: []const u8, tokens: usize) void {
        if (route.len == 0 or route.len > model_provider.max_route_key_bytes) {
            debug_trace.logf("agent", "context window not learned: unmatchable route len={d}", .{route.len});
            return;
        }
        var state = LearnedContextWindowState{ .route_len = route.len, .tokens = tokens };
        @memcpy(state.route[0..route.len], route);
        if (self.learned_context_window) |current| {
            if (std.mem.eql(u8, current.routeSlice(), route)) state.tokens = @min(current.tokens, tokens);
        }
        self.learned_context_window = state;
    }

    pub fn noteTakenRequest(self: *Agent, route: []const u8, tokens: usize) void {
        const current = self.learned_context_window orelse return;
        if (!std.mem.eql(u8, current.routeSlice(), route) or current.tokens > tokens) return;
        debug_trace.logf("agent", "learned context window dropped tokens={d}: the model took a request of tokens={d}", .{ current.tokens, tokens });
        self.learned_context_window = null;
    }

    pub fn learnFromRefusal(self: *Agent, route: []const u8, refused_tokens: usize, taken_tokens: usize) void {
        if (taken_tokens < refused_tokens) self.learnContextWindow(route, refused_tokens);
        self.noteTakenRequest(route, taken_tokens);
    }

    pub fn noteAcceptedRequest(self: *Agent, route: []const u8, cost: runtime_prompt_context.RequestCost) void {
        if (route.len == 0 or route.len > model_provider.max_route_key_bytes) return;
        var state = LastTakenRequestState{
            .route_len = route.len,
            .serialized_bytes = cost.serialized_bytes,
            .estimated_tokens = cost.estimated_input_tokens,
            .image_identity = cost.image_identity,
        };
        @memcpy(state.route[0..route.len], route);
        if (cost.image_identity == null) {
            if (self.last_taken_request) |previous| {
                if (std.mem.eql(u8, previous.routeSlice(), route)) state.image_identity = previous.image_identity;
            }
        }
        self.last_taken_request = state;
    }

    pub fn lastTakenRequestBytes(self: *const Agent, provider_label: []const u8, model: []const u8) ?usize {
        if (self.last_taken_request) |state| {
            if (model_provider.routeKeyMatches(state.routeSlice(), provider_label, model)) {
                return state.serialized_bytes;
            }
            return null;
        }
        const calibration = self.request_token_calibration orelse return null;
        if (!std.mem.eql(u8, calibration.modelSlice(), model)) return null;
        return calibration.cost.request.serialized_bytes;
    }

    pub fn untriedImageCount(self: *const Agent, route: []const u8, image_identity: ?[32]u8) usize {
        const current = image_identity orelse return 0;
        if (self.last_taken_request) |state| {
            if (std.mem.eql(u8, state.routeSlice(), route)) if (state.image_identity) |accepted| {
                if (std.meta.eql(accepted, current)) return 0;
            };
        }
        return 1;
    }

    pub fn savedLearnedContextWindow(self: *const Agent) ?SavedLearnedWindow {
        const state = if (self.learned_context_window) |*value| value else return null;
        const route = state.routeSlice();
        const separator = std.mem.indexOfScalar(u8, route, 0) orelse return null;
        return .{
            .provider_label = route[0..separator],
            .model = route[separator + 1 ..],
            .tokens = state.tokens,
        };
    }

    pub fn savedLastTakenRequest(self: *const Agent) ?SavedTakenRequest {
        const state = if (self.last_taken_request) |*value| value else return null;
        const route = state.routeSlice();
        const separator = std.mem.indexOfScalar(u8, route, 0) orelse return null;
        return .{
            .provider_label = route[0..separator],
            .model = route[separator + 1 ..],
            .serialized_bytes = state.serialized_bytes,
            .estimated_tokens = state.estimated_tokens,
        };
    }

    pub fn restoreSavedContextState(self: *Agent, learned: ?SavedLearnedWindow, taken: ?SavedTakenRequest) void {
        var learned_buffer: [model_provider.max_route_key_bytes]u8 = undefined;
        const learned_route: ?[]const u8 = if (learned) |value|
            encodeRoute(&learned_buffer, value.provider_label, value.model)
        else
            null;
        const learned_tokens = if (learned) |value| value.tokens else 0;
        var taken_buffer: [model_provider.max_route_key_bytes]u8 = undefined;
        const taken_route: ?[]const u8 = if (taken) |value|
            encodeRoute(&taken_buffer, value.provider_label, value.model)
        else
            null;
        const taken_bytes = if (taken) |value| value.serialized_bytes else 0;
        const taken_tokens = if (taken) |value| value.estimated_tokens else 0;
        self.learned_context_window = null;
        self.last_taken_request = null;
        if (learned_route) |route| self.learnContextWindow(route, learned_tokens);
        if (taken_route) |route| self.setLastTakenRoute(route, taken_bytes, taken_tokens);
    }

    pub fn clearContextLearning(self: *Agent) void {
        self.learned_context_window = null;
        self.last_taken_request = null;
    }

    pub fn setLearnedContextWindow(self: *Agent, provider_label: []const u8, model: []const u8, tokens: usize) void {
        var buffer: [model_provider.max_route_key_bytes]u8 = undefined;
        const route = encodeRoute(&buffer, provider_label, model) orelse return;
        self.learnContextWindow(route, tokens);
    }

    pub fn setLastTakenRequest(self: *Agent, provider_label: []const u8, model: []const u8, serialized_bytes: usize, estimated_tokens: usize) void {
        var buffer: [model_provider.max_route_key_bytes]u8 = undefined;
        const route = encodeRoute(&buffer, provider_label, model) orelse return;
        self.setLastTakenRoute(route, serialized_bytes, estimated_tokens);
    }

    fn setLastTakenRoute(self: *Agent, route: []const u8, serialized_bytes: usize, estimated_tokens: usize) void {
        if (route.len == 0 or route.len > model_provider.max_route_key_bytes) return;
        var state = LastTakenRequestState{
            .route_len = route.len,
            .serialized_bytes = serialized_bytes,
            .estimated_tokens = estimated_tokens,
        };
        @memcpy(state.route[0..route.len], route);
        self.last_taken_request = state;
    }

    pub fn startTurn(self: *Agent) void {
        self.fresh = false;
        self.turn_usage = .{};
    }
    pub fn checkpoint(self: *const Agent, alloc: Allocator) checkpoint_codec.Error![]u8 {
        return checkpoint_codec.encode(alloc, self.history.items, self.turn_usage);
    }
    pub fn restoreCheckpoint(
        self: *Agent,
        alloc: Allocator,
        bytes: []const u8,
    ) (checkpoint_codec.Error || error{AgentNotFresh})!void {
        if (!self.fresh or self.history.items.len != 0) {
            return error.AgentNotFresh;
        }
        var decoded = try checkpoint_codec.decode(alloc, bytes);
        defer decoded.deinit(alloc);
        var previous = self.history;
        self.history = .fromOwnedSlice(decoded.history);
        decoded.history = &.{};
        for (previous.items) |turn| types.freeHistoryTurn(alloc, turn);
        previous.deinit(alloc);
        self.turn_usage = decoded.usage;
        self.fresh = false;
    }
    pub fn observeUsage(self: *Agent, usage: types.Usage) void {
        addOptional(&self.turn_usage.input_tokens, usage.input_tokens);
        addOptional(&self.turn_usage.output_tokens, usage.output_tokens);
        addOptional(&self.turn_usage.cache_read_tokens, usage.cache_read_tokens);
        addOptional(&self.turn_usage.cache_write_tokens, usage.cache_write_tokens);
        addOptional(&self.turn_usage.reasoning_tokens, usage.reasoning_tokens);
    }
    pub fn appendHistoryEntry(
        self: *Agent,
        alloc: Allocator,
        turn: types.HistoryTurn,
    ) Allocator.Error!void {
        const copy = try types.dupeHistoryTurn(alloc, turn);
        errdefer types.freeHistoryTurn(alloc, copy);
        try self.history.append(alloc, copy);
        self.fresh = false;
    }
    pub fn clearHistory(self: *Agent, alloc: Allocator) void {
        for (self.history.items) |turn| types.freeHistoryTurn(alloc, turn);
        self.history.clearRetainingCapacity();
        self.request_token_calibration = null;
    }
    pub fn storeRequestTokenCalibration(
        self: *Agent,
        model: []const u8,
        cost: runtime_prompt_context.RequestTokenCalibration,
    ) void {
        if (model.len == 0 or model.len > max_request_calibration_model_bytes) {
            if (self.request_token_calibration != null)
                debug_trace.logf("agent", "dropping request token calibration: unmatchable model id len={d}", .{model.len});
            self.request_token_calibration = null;
            return;
        }
        var state = RequestTokenCalibrationState{ .model_len = model.len, .cost = cost };
        @memcpy(state.model[0..model.len], model);
        self.request_token_calibration = state;
    }
    pub fn snapshotHistory(
        self: *const Agent,
        alloc: Allocator,
    ) Allocator.Error![]types.HistoryTurn {
        const copy = try alloc.alloc(types.HistoryTurn, self.history.items.len);
        var copied: usize = 0;
        errdefer {
            for (copy[0..copied]) |turn| types.freeHistoryTurn(alloc, turn);
            alloc.free(copy);
        }
        for (self.history.items, 0..) |turn, index| {
            copy[index] = try types.dupeHistoryTurn(alloc, turn);
            copied += 1;
        }
        return copy;
    }
    pub fn restoreHistory(
        self: *Agent,
        alloc: Allocator,
        history: []const types.HistoryTurn,
    ) Allocator.Error!void {
        var replacement: std.ArrayList(types.HistoryTurn) = .empty;
        errdefer {
            for (replacement.items) |turn| types.freeHistoryTurn(alloc, turn);
            replacement.deinit(alloc);
        }
        try replacement.ensureTotalCapacity(alloc, history.len);
        for (history) |turn| {
            replacement.appendAssumeCapacity(try types.dupeHistoryTurn(alloc, turn));
        }
        var previous = self.history;
        self.history = replacement;
        for (previous.items) |turn| types.freeHistoryTurn(alloc, turn);
        previous.deinit(alloc);
        self.request_token_calibration = null;
        self.fresh = false;
    }
};

pub const SavedLearnedWindow = struct {
    provider_label: []const u8,
    model: []const u8,
    tokens: usize,
};

pub const SavedTakenRequest = struct {
    provider_label: []const u8,
    model: []const u8,
    serialized_bytes: usize,
    estimated_tokens: usize,
};

const LearnedContextWindowState = struct {
    route: [model_provider.max_route_key_bytes]u8 = undefined,
    route_len: usize = 0,
    tokens: usize = 0,

    fn routeSlice(self: *const LearnedContextWindowState) []const u8 {
        return self.route[0..self.route_len];
    }
};

const LastTakenRequestState = struct {
    route: [model_provider.max_route_key_bytes]u8 = undefined,
    route_len: usize = 0,
    serialized_bytes: usize = 0,
    estimated_tokens: usize = 0,
    image_identity: ?[32]u8 = null,

    fn routeSlice(self: *const LastTakenRequestState) []const u8 {
        return self.route[0..self.route_len];
    }
};

fn encodeRoute(buffer: *[model_provider.max_route_key_bytes]u8, provider_label: []const u8, model: []const u8) ?[]const u8 {
    const total = provider_label.len + 1 + model.len;
    if (total > buffer.len) return null;
    @memcpy(buffer[0..provider_label.len], provider_label);
    buffer[provider_label.len] = 0;
    @memcpy(buffer[provider_label.len + 1 ..][0..model.len], model);
    return buffer[0..total];
}

const max_request_calibration_model_bytes: usize = 128;

pub const RequestTokenCalibrationState = struct {
    model: [max_request_calibration_model_bytes]u8 = undefined,
    model_len: usize = 0,
    cost: runtime_prompt_context.RequestTokenCalibration = .{
        .request = .{ .serialized_bytes = 0, .text_tokens = 0, .estimated_input_tokens = 0 },
        .exact_input_tokens = 0,
    },
    pub fn modelSlice(self: *const RequestTokenCalibrationState) []const u8 {
        return self.model[0..self.model_len];
    }
};

test "a learned context window keeps the smallest refusal and outlives turns" {
    const alloc = std.testing.allocator;
    var agent: Agent = .{};
    defer agent.deinit(alloc);
    const route = try model_provider.routeKey(alloc, .{}, "private/model");
    defer alloc.free(route);

    try std.testing.expectEqual(@as(?usize, null), agent.learnedContextWindow("", "private/model"));
    agent.learnContextWindow(route, 131_000);
    agent.learnContextWindow(route, 140_000);
    try std.testing.expectEqual(@as(?usize, 131_000), agent.learnedContextWindow("", "private/model"));
    try std.testing.expectEqual(@as(?usize, 131_000), agent.learnedContextWindowForModel("private/model"));
    try std.testing.expectEqual(@as(?usize, null), agent.learnedContextWindow("", "other/model"));

    agent.clearHistory(alloc);
    try std.testing.expectEqual(@as(?usize, 131_000), agent.learnedContextWindow("", "private/model"));

    agent.learnFromRefusal(route, 150_000, 40_000);
    try std.testing.expectEqual(@as(?usize, 131_000), agent.learnedContextWindow("", "private/model"));
    agent.noteTakenRequest(route, 130_999);
    try std.testing.expectEqual(@as(?usize, 131_000), agent.learnedContextWindow("", "private/model"));
    agent.noteTakenRequest(route, 131_000);
    try std.testing.expectEqual(@as(?usize, null), agent.learnedContextWindow("", "private/model"));
    agent.learnFromRefusal(route, 120_000, 125_000);
    try std.testing.expectEqual(@as(?usize, null), agent.learnedContextWindow("", "private/model"));
    agent.learnFromRefusal(route, 120_000, 90_000);
    try std.testing.expectEqual(@as(?usize, 120_000), agent.learnedContextWindow("", "private/model"));

    const other = try model_provider.routeKey(alloc, .{}, "other/model");
    defer alloc.free(other);
    agent.learnContextWindow(other, 200_000);
    try std.testing.expectEqual(@as(?usize, null), agent.learnedContextWindow("", "private/model"));
    try std.testing.expectEqual(@as(?usize, 200_000), agent.learnedContextWindow("", "other/model"));
    agent.learnContextWindow("", 1);
    try std.testing.expectEqual(@as(?usize, 200_000), agent.learnedContextWindow("", "other/model"));
}

test "accepted requests track route bytes and tried images, and restore across resume" {
    const alloc = std.testing.allocator;
    var agent: Agent = .{};
    defer agent.deinit(alloc);
    const route = try model_provider.routeKey(alloc, .{}, "private/model");
    defer alloc.free(route);
    const image_identity = [_]u8{7} ** 32;
    const other_identity = [_]u8{9} ** 32;

    try std.testing.expectEqual(@as(?usize, null), agent.lastTakenRequestBytes("", "private/model"));
    agent.noteAcceptedRequest(route, .{
        .serialized_bytes = 500_000,
        .text_tokens = 125_000,
        .estimated_input_tokens = 125_000,
        .image_identity = image_identity,
    });
    try std.testing.expectEqual(@as(?usize, 500_000), agent.lastTakenRequestBytes("", "private/model"));
    try std.testing.expectEqual(@as(usize, 0), agent.untriedImageCount(route, image_identity));
    try std.testing.expectEqual(@as(usize, 1), agent.untriedImageCount(route, other_identity));
    try std.testing.expectEqual(@as(usize, 0), agent.untriedImageCount(route, null));

    agent.learnFromRefusal(route, 150_000, 125_000);
    const learned = agent.savedLearnedContextWindow().?;
    const taken = agent.savedLastTakenRequest().?;
    var restored: Agent = .{};
    defer restored.deinit(alloc);
    restored.restoreSavedContextState(.{
        .provider_label = learned.provider_label,
        .model = learned.model,
        .tokens = learned.tokens,
    }, .{
        .provider_label = taken.provider_label,
        .model = taken.model,
        .serialized_bytes = taken.serialized_bytes,
        .estimated_tokens = taken.estimated_tokens,
    });
    try std.testing.expectEqual(@as(?usize, 150_000), restored.learnedContextWindow("", "private/model"));
    try std.testing.expectEqual(@as(?usize, 500_000), restored.lastTakenRequestBytes("", "private/model"));
    restored.restoreSavedContextState(null, null);
    try std.testing.expectEqual(@as(?usize, null), restored.learnedContextWindow("", "private/model"));
    try std.testing.expectEqual(@as(?usize, null), restored.lastTakenRequestBytes("", "private/model"));
}

fn addOptional(total: *?u64, value: ?u64) void {
    const amount = value orelse return;
    total.* = std.math.add(u64, total.* orelse 0, amount) catch std.math.maxInt(u64);
}
