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
const skill_invocation = @import("../../skills/skill_invocation.zig");
const types = @import("../../shared/types.zig");
const tool_result_limits = @import("../../tooling/tool_result_limits.zig");
const session_child_store = @import("../../session/session_child_store.zig");
const command_replay_store = @import("../../session/command_replay_store.zig");
const context_limits = @import("../../config/context_limits.zig");
const compactor = @import("../../compactor/compactor.zig");
const workspace_access = @import("../../workspace/workspace_access.zig");
const model_response_recovery = @import("model_response_recovery.zig");
const provider_set = @import("../../gateway/provider_set.zig");
const model_tool_schema = @import("../../tooling/model_tool_schema.zig");
const stream_provider = @import("../stream_provider.zig");

const ReasoningEffort = types.ReasoningEffort;

pub const TurnOrigin = enum { root, subagent };

pub const Config = struct {
    pub const default_step_limit_notice = "Agent step limit reached; continue with a follow-up prompt if needed.";
    system_prompt: []const u8,
    model_prompt_overlay: ?[]const u8 = null,
    host_instructions: []const u8 = "",
    skill_catalog: skill_invocation.Catalog = .{ .skills = &.{} },
    skill_bindings: []const skill_invocation.ExplicitBinding = &.{},
    retry_count: usize,
    max_provider_attempts: usize = model_response_recovery.default_max_provider_attempts,
    recovery_pause_flag: ?*std.atomic.Value(bool) = null,
    advertised_tool_names: []const []const u8 = &.{},
    advertised_functions: []const model_tool_schema.FunctionSchema = &.{},
    initial_dynamic_tools: []const stream_provider.DynamicFunctionTool = &.{},
    provider_capabilities: provider_set.Bundle.Capabilities = .{
        .gateway_prompt_caching = true,
        .rooie_search = true,
        .vision_fallback = true,
    },
    custom_tool_guidance: []const u8 = "",
    agent_step_limit: usize,
    max_tool_result_bytes: usize = tool_result_limits.default_max_tool_result_bytes,
    auto_compact_percent: u8 = compactor.default_percent,
    step_limit_notice: []const u8 = default_step_limit_notice,
    cancel_flag: *std.atomic.Value(bool),
    review_enabled: bool = false,
    fast_mode: bool = false,
    ultrafast_mode: bool = false,
    effort: ReasoningEffort = .auto,
    first_call_tool_choice: types.ToolChoice = .auto,
    workspace_root: []const u8 = "",
    access_scope: ?workspace_access.AccessScope = null,
    origin: TurnOrigin = .root,
    root_user_intent_context: []const u8 = "",
    root_user_messages: []const []const u8 = &.{},
    root_user_evidence_complete: bool = false,
    current_prompt_is_root_authority: bool = false,
    enforce_response_language: bool = true,
    tool_result_dir: ?[]const u8 = null,
    session_child_capability: ?*session_child_store.SessionChildCapability = null,
    ephemeral_command_replay: ?*command_replay_store.EphemeralStore = null,
    subagent_id: u64 = 0,
    context_limits: context_limits.Values = .{},
};
