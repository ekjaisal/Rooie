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
const model_provider = @import("model_provider.zig");

pub const ResolvedProviderOptions = struct {
    reasoning: ?types.ReasoningEffort = null,
    fast: bool = false,
    ultrafast: bool = false,
    parallel_tool_calls: ?bool = null,
    prompt_caching: bool = false,
};

pub const ReasoningEffortOptions = struct {
    values: [types.ReasoningEffort.max_options]types.ReasoningEffort = undefined,
    len: usize = 0,
    pub fn fromSlice(source: []const types.ReasoningEffort) ReasoningEffortOptions {
        var result: ReasoningEffortOptions = .{};
        result.len = @min(source.len, result.values.len);
        for (source[0..result.len], 0..) |value, index| result.values[index] = value;
        return result;
    }
    pub fn slice(self: *const ReasoningEffortOptions) []const types.ReasoningEffort {
        return self.values[0..self.len];
    }
};

pub const ImageInputSupport = enum {
    unknown,
    non_native,
    native,
};

pub const GatewayMetadata = struct {
    supports_reasoning: bool = false,
    reasoning_efforts: ReasoningEffortOptions = .{},
    supports_fast_mode: bool = false,
    supports_ultrafast_mode: bool = false,
    supports_tool_use: bool = false,
    supports_vision: bool = false,
    supports_file_input: bool = false,
    supports_web_search: bool = false,
    supports_explicit_caching: bool = false,
    supports_implicit_caching: bool = false,
    context_window: ?u32 = null,
    max_output_tokens: ?u32 = null,
};

pub const Capabilities = struct {
    supports_reasoning: bool = false,
    reasoning_efforts: ReasoningEffortOptions = .{},
    supports_fast_mode: bool = false,
    supports_ultrafast_mode: bool = false,
    catalog_listed: bool = false,
    catalog_loading: bool = false,
    intrinsic_fast: bool = false,
    refuses_tools: bool = false,
    full_window_long_decode: bool = false,
    supports_tool_use: bool = false,
    supports_vision: bool = false,
    supports_file_input: bool = false,
    image_input_support: ImageInputSupport = .unknown,
    supports_web_search: bool = false,
    supports_explicit_caching: bool = false,
    supports_implicit_caching: bool = false,
    parallel_tool_calls: ?bool = null,
    context_window: ?u32 = null,
    max_output_tokens: ?u32 = null,
};

pub const ResolveError = error{Cancelled};

pub const Resolver = struct {
    ctx: *anyopaque,
    resolve_fn: *const fn (
        ctx: *anyopaque,
        arena: std.mem.Allocator,
        model: []const u8,
    ) ResolveError!Capabilities,
    pub fn resolve(self: Resolver, arena: std.mem.Allocator, model: []const u8) ResolveError!Capabilities {
        return self.resolve_fn(self.ctx, arena, model);
    }
};

pub fn mergeCapabilities(capabilities_value: Capabilities, gateway_metadata: ?GatewayMetadata) Capabilities {
    var capabilities = capabilities_value;
    if (gateway_metadata) |metadata| {
        capabilities.catalog_listed = true;
        capabilities.supports_reasoning = metadata.supports_reasoning or metadata.reasoning_efforts.len > 0;
        capabilities.reasoning_efforts = metadata.reasoning_efforts;
        capabilities.supports_fast_mode = metadata.supports_fast_mode;
        capabilities.supports_ultrafast_mode = metadata.supports_ultrafast_mode;
        capabilities.supports_tool_use = metadata.supports_tool_use;
        capabilities.supports_vision = metadata.supports_vision;
        capabilities.supports_file_input = metadata.supports_file_input;
        capabilities.image_input_support = if (metadata.supports_vision and metadata.supports_file_input)
            .native
        else
            .non_native;
        capabilities.supports_web_search = metadata.supports_web_search;
        capabilities.supports_explicit_caching = metadata.supports_explicit_caching;
        capabilities.supports_implicit_caching = metadata.supports_implicit_caching;
        if (metadata.context_window) |window| capabilities.context_window = window;
        if (metadata.max_output_tokens) |tokens| capabilities.max_output_tokens = tokens;
    }
    return capabilities;
}

pub fn resolveCapabilities(model: []const u8, gateway_metadata: ?GatewayMetadata) Capabilities {
    return mergeCapabilities(capabilitiesForModel(model), gateway_metadata);
}

pub fn capabilitiesForModel(model: []const u8) Capabilities {
    return .{ .intrinsic_fast = std.mem.endsWith(u8, model, "-fast") };
}

pub fn resolveForApp(comptime App: type, app: *App, model: []const u8) Capabilities {
    const generic = capabilitiesForModel(model);
    var capabilities = if (comptime @hasDecl(App, "resolvedModelCapabilities"))
        app.resolvedModelCapabilities(model)
    else
        generic;
    capabilities.intrinsic_fast = capabilities.intrinsic_fast or generic.intrinsic_fast;
    return capabilities;
}

const full_window_output_tokens: u32 = 65_536;
const full_window_long_decode_output_tokens: u32 = 125_000;
const full_window_long_decode_min_context_tokens: u32 = 1_000_000;
const full_window_output_divisor: u32 = 8;

fn emptyLengthRetryOutputTokens(capabilities: Capabilities) ?u32 {
    const window = capabilities.context_window orelse return full_window_output_tokens;
    const bounded = @min(full_window_output_tokens, window / full_window_output_divisor);
    return if (bounded == 0) null else bounded;
}

pub fn cutReplyOutputTokens(capabilities: Capabilities, observed_output_tokens: ?u64) ?u32 {
    if (capabilities.max_output_tokens != null) return null;
    const limit = emptyLengthRetryOutputTokens(capabilities) orelse return null;
    if (observed_output_tokens) |observed| {
        if (observed > @as(u64, limit)) return null;
    }
    return limit;
}

pub fn requestOutputTokens(capabilities: Capabilities) ?u32 {
    const advertised = capabilities.max_output_tokens orelse return null;
    const window = capabilities.context_window orelse return advertised;
    if (advertised < window) return advertised;
    const cap = if (capabilities.full_window_long_decode and window >= full_window_long_decode_min_context_tokens)
        full_window_long_decode_output_tokens
    else
        full_window_output_tokens;
    return @min(cap, window / full_window_output_divisor);
}

pub fn listsEffort(listed: []const types.ReasoningEffort, effort: types.ReasoningEffort) bool {
    for (listed) |option| {
        if (option.eql(effort)) return true;
    }
    return false;
}

const effort_ladder = [_][]const u8{ "none", "minimal", "low", "medium", "high", "xhigh", "max" };

fn ladderRank(effort: types.ReasoningEffort) ?usize {
    for (effort_ladder, 0..) |name, rank| {
        if (std.mem.eql(u8, name, effort.label())) return rank;
    }
    return null;
}

pub fn effectiveEffortIn(listed: []const types.ReasoningEffort, wish: types.ReasoningEffort) types.ReasoningEffort {
    if (wish.isDefault() or listsEffort(listed, wish)) return wish;
    const wish_rank = ladderRank(wish) orelse return .auto;
    var below: ?types.ReasoningEffort = null;
    var below_rank: usize = 0;
    var lowest: ?types.ReasoningEffort = null;
    var lowest_rank: usize = 0;
    for (listed) |option| {
        const rank = ladderRank(option) orelse continue;
        if (rank <= wish_rank and (below == null or rank > below_rank)) {
            below = option;
            below_rank = rank;
        }
        if (lowest == null or rank < lowest_rank) {
            lowest = option;
            lowest_rank = rank;
        }
    }
    return below orelse lowest orelse .auto;
}

pub fn effectiveEffort(capabilities: Capabilities, wish: types.ReasoningEffort) types.ReasoningEffort {
    return effectiveEffortIn(capabilities.reasoning_efforts.slice(), wish);
}

pub fn reasoningEffortSupported(capabilities: Capabilities, effort: types.ReasoningEffort) bool {
    if (effort.isDefault()) return true;
    for (capabilities.reasoning_efforts.slice()) |option| {
        if (option.eql(effort)) return true;
    }
    return false;
}

pub fn reasoningEffortIndex(capabilities: Capabilities, effort: types.ReasoningEffort) usize {
    if (effort.isDefault()) return 0;
    for (capabilities.reasoning_efforts.slice(), 0..) |option, i| {
        if (option.eql(effort)) return i + 1;
    }
    return 0;
}

pub fn reasoningEffortAtIndex(capabilities: Capabilities, index: usize) types.ReasoningEffort {
    if (index == 0 or capabilities.reasoning_efforts.len == 0) return .auto;
    return capabilities.reasoning_efforts.values[(index - 1) % capabilities.reasoning_efforts.len];
}

pub fn reasoningEffortLabelAtIndex(capabilities: *const Capabilities, index: usize) []const u8 {
    if (index == 0 or capabilities.reasoning_efforts.len == 0) return "default";
    return capabilities.reasoning_efforts.values[(index - 1) % capabilities.reasoning_efforts.len].displayLabel();
}

pub fn reasoningEffortOptionCount(capabilities: Capabilities) usize {
    return if (capabilities.reasoning_efforts.len == 0) 0 else capabilities.reasoning_efforts.len + 1;
}

pub fn resolveProviderOptionsForCapabilities(
    capabilities: Capabilities,
    effort: types.ReasoningEffort,
    fast_mode: bool,
) ResolvedProviderOptions {
    var resolved: ResolvedProviderOptions = .{
        .parallel_tool_calls = capabilities.parallel_tool_calls,
    };
    const runs_at = effectiveEffort(capabilities, effort);
    if (!runs_at.isDefault()) resolved.reasoning = runs_at;
    resolved.fast = fast_mode and capabilities.supports_fast_mode;
    return resolved;
}

pub fn resolveUltrafastProviderOptions(
    capabilities: Capabilities,
    provider: model_provider.ProviderId,
    model: []const u8,
    effort: types.ReasoningEffort,
    fast_mode: bool,
    ultrafast_mode: bool,
) error{UltrafastUnavailable}!ResolvedProviderOptions {
    var options = resolveProviderOptionsForCapabilities(capabilities, effort, fast_mode);
    if (!ultrafast_mode) return options;
    _ = provider;
    _ = model;
    if (!capabilities.supports_ultrafast_mode) {
        return error.UltrafastUnavailable;
    }
    options.fast = false;
    options.ultrafast = true;
    return options;
}

test "a cut reply raises only an unset limit above observed output" {
    const cases = [_]struct { capabilities: Capabilities, observed: ?u64 = null, expected: ?u32 }{
        .{ .capabilities = .{}, .expected = 65_536 },
        .{ .capabilities = .{ .context_window = 1_000_000 }, .expected = 65_536 },
        .{ .capabilities = .{ .context_window = 400_000 }, .expected = 50_000 },
        .{ .capabilities = .{ .context_window = 7 }, .expected = null },
        .{ .capabilities = .{ .context_window = 256_000 }, .observed = 0, .expected = 32_000 },
        .{ .capabilities = .{ .context_window = 256_000 }, .observed = 1_000, .expected = 32_000 },
        .{ .capabilities = .{ .context_window = 256_000 }, .observed = 32_000, .expected = 32_000 },
        .{ .capabilities = .{ .context_window = 256_000 }, .observed = 32_001, .expected = null },
        .{ .capabilities = .{ .catalog_listed = true, .context_window = 1_000_000 }, .observed = 65_536, .expected = 65_536 },
        .{ .capabilities = .{ .catalog_listed = true, .context_window = 1_000_000 }, .observed = 65_537, .expected = null },
        .{ .capabilities = .{ .catalog_listed = true, .context_window = 1_000_000 }, .observed = 90_000, .expected = null },
        .{ .capabilities = .{}, .observed = @as(u64, std.math.maxInt(u32)) + 1, .expected = null },
        .{ .capabilities = .{}, .observed = std.math.maxInt(u64), .expected = null },
        .{ .capabilities = .{ .context_window = 1_000_000, .max_output_tokens = 1_000_000 }, .expected = null },
        .{ .capabilities = .{ .context_window = 400_000, .max_output_tokens = 400_000 }, .expected = null },
        .{ .capabilities = .{ .context_window = 131_072, .max_output_tokens = 131_072 }, .expected = null },
        .{ .capabilities = .{ .context_window = 1_000_000, .max_output_tokens = 64_000 }, .observed = 1_000, .expected = null },
        .{ .capabilities = .{ .max_output_tokens = 8_192 }, .observed = 50_000, .expected = null },
    };
    for (cases) |case| {
        try std.testing.expectEqual(case.expected, cutReplyOutputTokens(case.capabilities, case.observed));
    }
}

test "a saved effort fits the listed levels without lowering the configured request" {
    const effort = types.ReasoningEffort.literal;
    const low_high = [_]types.ReasoningEffort{ effort("low"), effort("high") };
    const caps = Capabilities{ .reasoning_efforts = .fromSlice(&low_high) };
    try std.testing.expect(resolveProviderOptionsForCapabilities(caps, effort("high"), false).reasoning.?.eql(effort("high")));
    try std.testing.expect(resolveProviderOptionsForCapabilities(caps, effort("max"), false).reasoning.?.eql(effort("high")));
    try std.testing.expect(resolveProviderOptionsForCapabilities(caps, .auto, false).reasoning == null);
}
