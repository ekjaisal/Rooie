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
const builtin = @import("builtin");
const model_display = @import("../core/config/model_display.zig");
const io_mod = @import("../core/shared/io.zig");
const debug_trace = @import("../core/shared/debug_trace.zig");
const mem_utils = @import("../core/shared/mem_utils.zig");
const jsonrpc = @import("jsonrpc.zig");
const acp_types = @import("types.zig");
const mcp_servers = @import("mcp_servers.zig");
const client_instructions = @import("client_instructions.zig");
const tool_call_identities = @import("tool_call_identities.zig");
const workspace_binding = @import("workspace_binding.zig");
const mcp_carrier = @import("mcp_carrier.zig");
const message_carrier = @import("../core/mcp/message_carrier.zig");
const server = @import("server.zig");
const session_codec = @import("../core/session/session_codec.zig");
const session_display_metadata = @import("../core/session/session_display_metadata.zig");
const session_store = @import("../core/session/session_store.zig");
const session_summary_codec = @import("../core/session/session_summary_codec.zig");
const session_store_paths = @import("../core/session/session_store_paths.zig");
const session_child_store = @import("../core/session/session_child_store.zig");
const session_runtime = @import("../core/session/session.zig");
const agent_execution_memory = @import("../core/agent/execution_memory.zig");
const tool_dispatch = @import("../core/tooling/tool_dispatch.zig");
const tool_call_presentation = @import("tool_call_presentation.zig");
const mcp_runtime = @import("../core/mcp/mcp_runtime.zig");
const mcp_contract = @import("../core/mcp/mcp_contract.zig");
const project_config = @import("../core/mcp/project_config.zig");
const builtin_mcp = @import("../builtins/mcp.zig");
const workspace_config = @import("../core/mcp/workspace_config.zig");
const config_runtime = @import("../core/config/config_runtime.zig");
const model_catalog = @import("../core/gateway/model_catalog.zig");
const model_capabilities = @import("../core/config/model_capabilities.zig");
const provider_set = @import("../core/gateway/provider_set.zig");
const host = @import("../core/hosts/host.zig");
const image_attachments = @import("../core/images/image_attachments.zig");
const credentials = @import("../core/auth/credentials.zig");
const model_provider = @import("../core/config/model_provider.zig");
const mode_registry = @import("../core/modes/mode_registry.zig");
const subagent_resume_admission = @import("../core/subagent/resume_admission.zig");
const types = @import("../core/shared/types.zig");
const context_contract = @import("../core/workspace/context_contract.zig");
const oauth_http = @import("../core/auth/oauth_http.zig");

const Allocator = std.mem.Allocator;
const ErrorCode = jsonrpc.ErrorCode;
const writeJsonStr = jsonrpc.writeJsonStr;

pub fn handleNewLibrooieSession(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
) !void {
    try server.releaseActiveSession(state);
    const session_id = try session_store.generateSessionId(alloc);
    var session_id_owned = true;
    defer if (session_id_owned) alloc.free(session_id);
    const model = try alloc.dupe(u8, state.selected_model);
    var model_owned = true;
    defer if (model_owned) alloc.free(model);
    var session_rt = session_runtime.SessionRuntime.initWithProviders(
        state.cfg.max_history_turns,
        state.cfg.provider_set.deferredUsageProviders(),
    );
    var session_rt_owned = true;
    defer if (session_rt_owned) session_rt.deinit(alloc);
    state.active_session = .{
        .session_id = session_id,
        .model = model,
        .provider = state.provider,
        .mode = state.cfg.mode_registry.default_mode_id,
        .workspace_root = state.workspace_root,
        .api_key = state.api_key,
        .credential_source = state.credential_source,
        .account_id = state.account_id,
        .agent_step_limit = state.agent_step_limit,
        .max_tool_result_bytes = state.max_tool_result_bytes,
        .fast_mode = state.fast_mode,
        .ultrafast_mode = state.ultrafast_mode,
        .effort = state.effort,
        .first_call_tool_choice = state.first_call_tool_choice,
        .permission_mode = state.permission_mode,
        .permission_rules = state.permission_rules,
        .session_rt = session_rt,
        .cancel_flag = std.atomic.Value(bool).init(false),
        .pending_prompt_id = null,
    };
    session_id_owned = false;
    model_owned = false;
    session_rt_owned = false;
    try writeNewSessionResponse(state, alloc, msg, session_id);
}

pub fn handleNewSession(state: *server.ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var client_system_prompt = client_instructions.parse(alloc, msg.params_raw) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = client_instructions.parseErrorMessage(err),
        }),
    };
    defer if (client_system_prompt) |text| alloc.free(text);
    var workspace = workspace_binding.prepare(state, alloc, msg.params_raw) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = workspace_binding.prepareErrorMessage(err),
        }),
    };
    defer if (workspace) |*binding| binding.deinit(alloc);
    const workspace_root = if (workspace) |binding| binding.root else state.workspace_root;
    var mcp_configs = mcp_servers.parse(alloc, msg.params_raw) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = mcp_servers.parseErrorMessage(err),
        }),
    };
    defer mcp_configs.deinit(alloc);
    if (!state.cfg.allow_acp_mcp and mcp_configs.items.items.len > 0) {
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = "MCP servers are unavailable in this runtime",
        });
    }
    if (state.cfg.allow_acp_mcp) {
        try appendProfileMcpConfigsIfRequested(state, alloc, msg.params_raw, &mcp_configs);
        try appendProjectMcpConfigs(state, alloc, workspace_root, &mcp_configs);
    }
    retireReducedActiveMcp(state, alloc, mcp_configs.items.items);
    var mcp_preparation = try mcp_servers.prepare(
        alloc,
        &mcp_configs,
        state.client_elicitation,
        server.legacyUrlCompletionSink(state),
        hostChannel(state),
    );
    defer mcp_preparation.deinit(alloc);
    switch (mcp_preparation) {
        .ready => {},
        .failed => |message| return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = message,
        }),
    }
    const session_mcp = mcp_preparation.takeRuntime();
    var session_mcp_owned = true;
    defer if (session_mcp_owned) {
        if (session_mcp) |runtime| {
            runtime.deinit();
            alloc.destroy(runtime);
        }
    };
    var store = (if (state.cfg.home_override) |home|
        session_store.Store.initFromHome(alloc, home, workspace_root)
    else
        session_store.Store.init(alloc, workspace_root)) catch
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.internal_error,
            .message = "Session store not available",
        });
    var store_owned = true;
    defer if (store_owned) store.deinit(alloc);
    var initial = try freshAcpState(state, alloc, workspace_root);
    defer initial.deinit(alloc);
    var writable = store.startWritableSessionWithOptions(
        alloc,
        initial,
        .{},
    ) catch
        return state.writer.writeError(alloc, msg.id, .{ .code = ErrorCode.internal_error, .message = "Failed to create session" });
    var writable_owned = true;
    defer if (writable_owned) writable.deinit(alloc);
    if (client_system_prompt) |text| {
        persistClientSystemPrompt(alloc, &writable, text) catch |err| {
            debug_trace.logf("acp", "failed to persist client system prompt err={s}", .{@errorName(err)});
            _ = store.discardPristineStartedSession(alloc, &writable);
            writable_owned = false;
            return state.writer.writeError(alloc, msg.id, .{
                .code = ErrorCode.internal_error,
                .message = "Failed to save the client system prompt",
            });
        };
    }
    const session_id = try alloc.dupe(u8, writable.active_id);
    var session_id_owned = true;
    defer if (session_id_owned) alloc.free(session_id);
    const model_copy = try alloc.dupe(u8, state.selected_model);
    var model_owned = true;
    defer if (model_owned) alloc.free(model_copy);
    const session_dir = try session_store.sessionDirPath(alloc, store.sessions_dir, writable.active_id);
    defer alloc.free(session_dir);
    var session_rt = session_runtime.SessionRuntime.initWithProviders(
        state.cfg.max_history_turns,
        state.cfg.provider_set.deferredUsageProviders(),
    );
    var session_rt_owned = true;
    defer if (session_rt_owned) session_rt.deinit(alloc);
    _ = try session_rt.initializeProfileUsage(alloc, io_mod.getenv("HOME"));
    if (writable.state.usage) |usage| {
        try session_rt.usage.restore(
            alloc,
            usage,
            writable.state.created_at_ms,
        );
    }
    writable.releaseHydrationHistory(alloc);
    session_rt.configureWebFetchArtifacts(alloc, session_dir);
    server.cancelAndReapActivePrompt(state);
    activateSession(state, store, .{
        .session_id = session_id,
        .writable = writable,
        .model = model_copy,
        .provider = state.provider,
        .fast_mode = state.fast_mode,
        .ultrafast_mode = state.ultrafast_mode,
        .effort = state.effort,
        .session_rt = session_rt,
        .mcp = session_mcp,
        .client_system_prompt = client_system_prompt,
        .workspace = if (workspace) |*binding| binding else null,
    }) catch {
        _ = store.discardPristineStartedSession(alloc, &writable);
        writable_owned = false;
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.internal_error,
            .message = "Failed to save active session",
        });
    };
    client_system_prompt = null;
    writable_owned = false;
    store_owned = false;
    session_id_owned = false;
    model_owned = false;
    session_rt_owned = false;
    session_mcp_owned = false;
    try writeNewSessionResponse(state, alloc, msg, session_id);
}

fn writeNewSessionResponse(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    session_id: []const u8,
) !void {
    try server.refreshModelCatalogForOptions(state);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(session_id, &out.writer);
    try out.writer.writeAll(",\"configOptions\":[");
    try writeProviderConfigOption(&out.writer, state.active_session.?.provider, state.configured_providers.definitions);
    try out.writer.writeAll(",");
    try writeModelConfigOption(
        &out.writer,
        state.active_session.?.model,
        state.capability_resolver.catalogEntries(),
    );
    try out.writer.writeAll(",");
    try writeModeConfigOption(
        &out.writer,
        state.cfg.mode_registry,
        state.cfg.mode_registry.default_mode_id,
    );
    if (effortConfigState(state)) |config| {
        try out.writer.writeAll(",");
        try writeEffortConfigOption(&out.writer, config.efforts, config.current);
    }
    if (ultrafastConfigState(state)) |current| {
        try out.writer.writeAll(",");
        try writeUltrafastConfigOption(&out.writer, current);
    }
    try out.writer.writeAll("],\"modes\":{\"currentModeId\":");
    try writeJsonStr(state.cfg.mode_registry.default_mode_id, &out.writer);
    try out.writer.writeAll(",\"availableModes\":");
    try writeModesArray(&out.writer, state.cfg.mode_registry);
    try out.writer.writeAll("}}");
    try state.writer.writeResponse(alloc, msg.id, out.writer.buffered());
    try sendAvailableCommands(state, alloc, session_id, "[]");
}

const RestoreKind = enum {
    load,
    reconnect,
    fn replaysHistory(self: RestoreKind) bool {
        return self == .load;
    }
};

pub fn handleLoadSession(state: *server.ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    return handleRestoreSession(state, alloc, msg, .load);
}

pub fn handleResumeSession(state: *server.ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    return handleRestoreSession(state, alloc, msg, .reconnect);
}

fn handleRestoreSession(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    kind: RestoreKind,
) !void {
    const params = msg.params_raw orelse return state.writer.writeError(alloc, msg.id, .{
        .code = ErrorCode.invalid_params,
        .message = "Missing params",
    });
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, params, .{}) catch
        return state.writer.writeError(alloc, msg.id, .{ .code = ErrorCode.invalid_params, .message = "Invalid params" });
    defer parsed.deinit();
    const session_id = blk: {
        if (parsed.value == .object) {
            if (parsed.value.object.get("sessionId")) |v| {
                if (v == .string) break :blk v.string;
            }
        }
        return state.writer.writeError(alloc, msg.id, .{ .code = ErrorCode.invalid_params, .message = "Missing sessionId" });
    };
    var workspace = workspace_binding.prepare(state, alloc, msg.params_raw) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = workspace_binding.prepareErrorMessage(err),
        }),
    };
    defer if (workspace) |*binding| binding.deinit(alloc);
    const workspace_root = if (workspace) |binding| binding.root else state.workspace_root;
    var mcp_configs = switch (kind) {
        .load => mcp_servers.parse(alloc, msg.params_raw),
        .reconnect => mcp_servers.parseResume(alloc, msg.params_raw),
    } catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = mcp_servers.parseErrorMessage(err),
        }),
    };
    defer mcp_configs.deinit(alloc);
    if (!state.cfg.allow_acp_mcp) {
        if (mcp_configs.items.items.len > 0) {
            return state.writer.writeError(alloc, msg.id, .{
                .code = ErrorCode.invalid_params,
                .message = "MCP servers are unavailable in this runtime",
            });
        }
    } else {
        try appendProfileMcpConfigsIfRequested(state, alloc, msg.params_raw, &mcp_configs);
        try appendProjectMcpConfigs(state, alloc, workspace_root, &mcp_configs);
    }
    retireReducedActiveMcp(state, alloc, mcp_configs.items.items);
    var mcp_preparation = try mcp_servers.prepare(
        alloc,
        &mcp_configs,
        state.client_elicitation,
        server.legacyUrlCompletionSink(state),
        hostChannel(state),
    );
    defer mcp_preparation.deinit(alloc);
    switch (mcp_preparation) {
        .ready => {},
        .failed => |message| return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = message,
        }),
    }
    const session_mcp = mcp_preparation.takeRuntime();
    var session_mcp_owned = true;
    defer if (session_mcp_owned) {
        if (session_mcp) |runtime| {
            runtime.deinit();
            alloc.destroy(runtime);
        }
    };
    if (state.active_session) |*active| {
        if (sameSessionId(active.session_id, session_id) and workspace != null) {
            server.cancelAndReapActivePrompt(state);
            try server.releaseActiveSession(state);
        }
    }
    if (state.active_session) |*active| {
        if (sameSessionId(active.session_id, session_id)) {
            server.cancelAndReapActivePrompt(state);
            server.disableSubagentHost(state);
            state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
            const previous_mcp = active.mcp;
            active.mcp = session_mcp;
            session_mcp_owned = false;
            server.applySessionMode(
                state.cfg.mode_registry,
                active,
                state.cfg.mode_registry.default_mode_id,
            );
            state.subagent_authority_mutex.unlock(io_mod.getIo());
            if (previous_mcp) |runtime| {
                runtime.retireAndWait();
                runtime.deinit();
                alloc.destroy(runtime);
            }
            server.enableSubagentHost(state);
            if (kind.replaysHistory()) {
                try sendActiveHistoryUpdates(state, alloc, session_id);
            }
            try sendPendingRecoveryUpdate(
                state,
                alloc,
                session_id,
                if (active.writable) |*writable| writable.state.recovery_checkpoint else null,
            );
            try sendActiveSessionInfoUpdate(state, alloc);
            return writeLoadSessionResponse(
                state,
                alloc,
                msg,
                active.model,
            );
        }
    }
    var store: ?session_store.Store = null;
    var store_owned = true;
    defer if (store_owned) if (store) |*value| value.deinit(alloc);
    var writable: ?session_store.LoadedWritableSession = null;
    var writable_owned = true;
    defer if (writable_owned) if (writable) |*value| value.deinit(alloc);
    store = (if (state.cfg.home_override) |home|
        session_store.Store.initFromHome(alloc, home, workspace_root)
    else
        session_store.Store.init(alloc, workspace_root)) catch
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.internal_error,
            .message = "Session store not available",
        });
    const seed_preferences = session_codec.DurableSessionPreferences{
        .provider = state.provider,
        .model = state.configured_model,
        .effort = state.effort,
        .fast_mode = state.fast_mode,
        .ultrafast_mode = state.configured_ultrafast_mode,
    };
    writable = subagent_resume_admission.resumeForExternalPrompt(
        store.?,
        alloc,
        .{ .id = session_id },
        workspace_root,
        .{
            .seed_preferences = seed_preferences,
            .log = .{},
        },
    ) catch |err| return handleLoadFailure(state, alloc, msg, err);
    const durable: *const session_codec.DurableSessionState = &writable.?.state;
    const sid_copy = try alloc.dupe(u8, durable.id);
    var sid_owned = true;
    defer if (sid_owned) alloc.free(sid_copy);
    const effective_provider = if (state.process_provider_override)
        state.provider
    else
        durable.preferences.provider;
    const effective_model = if (state.process_model_override or state.process_provider_override)
        state.selected_model
    else
        durable.preferences.model;
    var staged_credential = server.prepareCredentialForProvider(state, effective_provider) catch |err| {
        if (err != error.ProviderCredentialUnavailable) return err;
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_request,
            .message = if (effective_provider.isSet())
                "Configured provider authentication is unavailable"
            else
                credentials.missing_credential_message,
        });
    };
    defer if (staged_credential) |*credential| credential.deinit(alloc);
    const model_copy = try alloc.dupe(u8, effective_model);
    var model_owned = true;
    defer if (model_owned) alloc.free(model_copy);
    var session_rt = session_runtime.SessionRuntime.initWithProviders(
        state.cfg.max_history_turns,
        state.cfg.provider_set.deferredUsageProviders(),
    );
    var session_rt_owned = true;
    defer if (session_rt_owned) session_rt.deinit(alloc);
    _ = try session_rt.initializeProfileUsage(alloc, io_mod.getenv("HOME"));
    try session_rt.restoreWithPermissionState(
        alloc,
        durable.conversation_language,
        durable.history,
        durable.permission_state,
    );
    if (durable.usage) |usage| {
        try session_rt.usage.restore(
            alloc,
            usage,
            durable.created_at_ms,
        );
    }
    const session_dir: ?[]u8 = try session_store.sessionDirPath(alloc, store.?.sessions_dir, session_id);
    defer if (session_dir) |path| alloc.free(path);
    const saved_files: SavedFiles = &writable.?;
    var client_system_prompt: ?[]u8 = restoredClientSystemPrompt(state.alloc, saved_files) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ClientSystemPromptUnreadable => return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.internal_error,
            .message = "Session client system prompt could not be restored",
        }),
    };
    defer if (client_system_prompt) |text| state.alloc.free(text);
    if (writable) |*value| value.releaseHydrationHistory(alloc);
    session_rt.configureWebFetchArtifacts(alloc, session_dir.?);
    server.cancelAndReapActivePrompt(state);
    activateSession(state, store, .{
        .session_id = sid_copy,
        .writable = writable,
        .model = model_copy,
        .provider = effective_provider,
        .credential = if (staged_credential) |*credential| credential else null,
        .fast_mode = durable.preferences.fast_mode,
        .ultrafast_mode = restoredUltrafastMode(state, durable.preferences.ultrafast_mode),
        .effort = durable.preferences.effort,
        .session_rt = session_rt,
        .mcp = session_mcp,
        .client_system_prompt = client_system_prompt,
        .workspace = if (workspace) |*binding| binding else null,
    }) catch
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.internal_error,
            .message = "Failed to save active session",
        });
    client_system_prompt = null;
    writable_owned = false;
    store_owned = false;
    sid_owned = false;
    model_owned = false;
    session_rt_owned = false;
    session_mcp_owned = false;
    if (kind.replaysHistory()) {
        try sendActiveHistoryUpdates(state, alloc, session_id);
    }
    try sendPendingRecoveryUpdate(
        state,
        alloc,
        session_id,
        if (state.active_session.?.writable) |*value| value.state.recovery_checkpoint else null,
    );
    try sendActiveSessionInfoUpdate(state, alloc);
    try writeLoadSessionResponse(
        state,
        alloc,
        msg,
        state.active_session.?.model,
    );
}

fn detachActiveMcpForAuthorityReduction(
    state: *server.ServerState,
    active: *server.ActiveSessionState,
) *mcp_runtime.McpRuntime {
    server.cancelAndReapActivePrompt(state);
    server.disableSubagentHost(state);
    state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
    const previous = active.mcp.?;
    active.mcp = null;
    state.subagent_authority_mutex.unlock(io_mod.getIo());
    return previous;
}

fn retireReducedActiveMcp(
    state: *server.ServerState,
    alloc: Allocator,
    next_configs: []const mcp_contract.McpServerConfig,
) void {
    const active = if (state.active_session) |*value| value else return;
    const runtime = active.mcp orelse return;
    if (!runtime.workspaceAuthorityReducedAgainstConfigs(
        next_configs,
        .acp_startup,
    )) return;
    const previous = detachActiveMcpForAuthorityReduction(state, active);
    previous.retireAndWait();
    previous.deinit();
    alloc.destroy(previous);
    server.enableSubagentHost(state);
}

fn appendProfileMcpConfigsIfRequested(
    state: *server.ServerState,
    alloc: Allocator,
    params_raw: ?[]const u8,
    configs: *mcp_servers.OwnedServerConfigs,
) !void {
    if (!profileMcpRequested(alloc, params_raw)) return;
    const home = state.cfg.home_override orelse io_mod.getenv("HOME") orelse {
        debug_trace.logf("mcp", "ACP profile MCP servers skipped reason=no_home", .{});
        return;
    };
    const config_path = try builtin_mcp.configPathFromHome(alloc, home);
    defer alloc.free(config_path);
    var profile = builtin_mcp.loadConfigFromPath(alloc, config_path) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        debug_trace.logf("mcp", "ACP profile MCP servers unavailable err={s}", .{@errorName(err)});
        return;
    };
    defer {
        for (profile.items) |*config| config.deinit(alloc);
        profile.deinit(alloc);
    }
    debug_trace.logf("mcp", "ACP profile MCP servers requested count={d}", .{profile.items.len});
    try project_config.appendWorkspaceAfterAcpPrimary(alloc, &configs.items, &profile);
}

fn profileMcpRequested(alloc: Allocator, params_raw: ?[]const u8) bool {
    const raw = params_raw orelse return false;
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch return false;
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    return acp_types.rooieMetaBool(parsed.value.object, "profileMcpServers") orelse false;
}

fn appendProjectMcpConfigs(
    state: *server.ServerState,
    alloc: Allocator,
    workspace_root: []const u8,
    configs: *mcp_servers.OwnedServerConfigs,
) !void {
    var choices = if (state.cfg.home_override) |home|
        config_runtime.loadProjectMcpChoicesFromHome(alloc, home, workspace_root) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            debug_trace.logf("mcp", "ACP workspace MCP choices unavailable err={s}", .{@errorName(err)});
            return;
        }
    else
        config_runtime.loadProjectMcpChoices(alloc, workspace_root) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            debug_trace.logf("mcp", "ACP workspace MCP choices unavailable err={s}", .{@errorName(err)});
            return;
        };
    defer choices.deinit(alloc);
    var workspace = try workspace_config.load(
        alloc,
        workspace_root,
        .workspace,
        choices.choices,
    );
    defer workspace.deinit(alloc);
    for (workspace.diagnostics.items) |diagnostic| {
        var name_buf: [256]u8 = undefined;
        var variable_buf: [160]u8 = undefined;
        debug_trace.logf(
            "mcp",
            "ACP workspace MCP config skipped cause={s} server={s} field={s} variable={s}",
            .{
                @tagName(diagnostic.cause),
                if (diagnostic.server_name) |name|
                    debug_trace.terminalPreview(name_buf[0..], name)
                else
                    "none",
                if (diagnostic.environment_field) |field| @tagName(field) else "none",
                if (diagnostic.environment_variable) |name|
                    debug_trace.terminalPreview(variable_buf[0..], name)
                else
                    "none",
            },
        );
    }
    for (workspace.configs.items) |*config| {
        if (config.transport != .stdio or config.cwd != null) continue;
        config.cwd = try alloc.dupe(u8, workspace_root);
    }
    try project_config.appendWorkspaceAfterAcpPrimary(
        alloc,
        &configs.items,
        &workspace.configs,
    );
}

fn sendPendingRecoveryUpdate(
    state: *server.ServerState,
    alloc: Allocator,
    session_id: []const u8,
    checkpoint: ?session_codec.RecoveryCheckpoint,
) !void {
    const recovery = checkpoint orelse return;
    try sendUserHistoryTurn(state, alloc, session_id, recovery.user);
    try sendExecutionHistory(state, alloc, session_id, recovery.execution);
    if (recovery.assistant_source.len > 0) {
        try sendAgentHistoryChunk(state, alloc, session_id, recovery.assistant_source);
    }
    const attempt = recovery.consumed_provider_attempts +| @intFromBool(recovery.outstanding_reservation);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(session_id, &out.writer);
    try out.writer.writeAll(",\"update\":");
    try acp_types.writeModelRecoveryInfoUpdate(&out.writer, .{
        .kind = .terminal_provider_error,
        .failed_attempt = attempt,
        .attempt_limit = recovery.max_provider_attempts,
        .cause = recovery.cause,
        .action = .paused,
        .required_action = if (recovery.tool_state == .uncertain)
            .inspect_uncertain_tool
        else
            .continue_later,
        .diagnostic = types.ModelFailureDiagnostic.forCause(recovery.cause),
    }, true);
    try out.writer.writeByte('}');
    try state.writer.writeNotification(
        alloc,
        "session/update",
        out.writer.buffered(),
    );
}

fn sameSessionId(active_session_id: []const u8, requested_session_id: []const u8) bool {
    return std.mem.eql(u8, active_session_id, requested_session_id);
}

fn writeLoadSessionResponse(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    model: []const u8,
) !void {
    try server.refreshModelCatalogForOptions(state);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"configOptions\":[");
    try writeProviderConfigOption(&out.writer, state.active_session.?.provider, state.configured_providers.definitions);
    try out.writer.writeAll(",");
    try writeModelConfigOption(
        &out.writer,
        model,
        state.capability_resolver.catalogEntries(),
    );
    try out.writer.writeAll(",");
    try writeModeConfigOption(
        &out.writer,
        state.cfg.mode_registry,
        state.cfg.mode_registry.default_mode_id,
    );
    if (effortConfigState(state)) |config| {
        try out.writer.writeAll(",");
        try writeEffortConfigOption(&out.writer, config.efforts, config.current);
    }
    if (ultrafastConfigState(state)) |current| {
        try out.writer.writeAll(",");
        try writeUltrafastConfigOption(&out.writer, current);
    }
    try out.writer.writeAll("],\"modes\":{\"currentModeId\":");
    try writeJsonStr(state.cfg.mode_registry.default_mode_id, &out.writer);
    try out.writer.writeAll(",\"availableModes\":");
    try writeModesArray(&out.writer, state.cfg.mode_registry);
    try out.writer.writeAll("}}");
    try state.writer.writeResponse(alloc, msg.id, out.writer.buffered());
}

fn freshAcpState(
    state: *server.ServerState,
    alloc: Allocator,
    workspace_root: []const u8,
) !session_codec.DurableSessionState {
    const now = io_mod.milliTimestamp();
    const id = try session_store.generateSessionId(alloc);
    errdefer alloc.free(id);
    const origin = try alloc.dupe(u8, workspace_root);
    errdefer alloc.free(origin);
    const workspace = try alloc.dupe(u8, workspace_root);
    errdefer alloc.free(workspace);
    const model = try alloc.dupe(u8, state.configured_model);
    errdefer alloc.free(model);
    const history = try alloc.alloc(types.HistoryTurn, 0);
    errdefer alloc.free(history);
    return .{
        .id = id,
        .origin_workspace_root = origin,
        .workspace_root = workspace,
        .created_at_ms = now,
        .updated_at_ms = now,
        .conversation_language = session_runtime.ConversationLanguage.default(),
        .preferences = .{
            .provider = state.provider,
            .model = model,
            .effort = state.effort,
            .fast_mode = state.fast_mode,
            .ultrafast_mode = state.configured_ultrafast_mode,
        },
        .history = history,
        .total_input_tokens = 0,
        .total_output_tokens = 0,
    };
}

fn restoredUltrafastMode(state: *const server.ServerState, preference: bool) bool {
    return state.process_ultrafast_override orelse preference;
}

const SessionActivation = struct {
    session_id: []u8,
    writable: ?session_store.LoadedWritableSession = null,
    model: []u8,
    provider: model_provider.ProviderId,
    credential: ?*credentials.Credential = null,
    fast_mode: bool,
    ultrafast_mode: bool,
    effort: types.ReasoningEffort,
    session_rt: session_runtime.SessionRuntime,
    mcp: ?*mcp_runtime.McpRuntime,
    client_system_prompt: ?[]u8 = null,
    workspace: ?*workspace_binding.Binding = null,
};

const SavedFiles = *session_store.LoadedWritableSession;

fn persistClientSystemPrompt(
    alloc: Allocator,
    writable: SavedFiles,
    text: []const u8,
) !void {
    try client_instructions.persist(alloc, try writable.childCapability(), text);
}

fn restoredClientSystemPrompt(
    alloc: Allocator,
    writable: SavedFiles,
) error{ OutOfMemory, ClientSystemPromptUnreadable }![]u8 {
    const text = blk: {
        const capability = writable.childCapability() catch |err| {
            debug_trace.logf(
                "acp",
                "no client system prompt to restore session={s} err={s}",
                .{ writable.active_id, @errorName(err) },
            );
            return &.{};
        };
        break :blk client_instructions.load(alloc, capability);
    } catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            debug_trace.logf(
                "acp",
                "client system prompt unreadable session={s} err={s}",
                .{ writable.active_id, @errorName(err) },
            );
            return error.ClientSystemPromptUnreadable;
        },
    };
    return text orelse &.{};
}

fn restoredToolIdentities(
    alloc: Allocator,
    writable: SavedFiles,
) Allocator.Error!tool_call_identities.Record {
    const record = blk: {
        const capability = writable.childCapability() catch |err| {
            debug_trace.logf(
                "acp",
                "no tool identity record to restore session={s} err={s}",
                .{ writable.active_id, @errorName(err) },
            );
            return .{};
        };
        break :blk tool_call_identities.load(alloc, capability);
    };
    return record catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            debug_trace.logf(
                "acp",
                "dropped unreadable tool identity record session={s} err={s}",
                .{ writable.active_id, @errorName(err) },
            );
            return .{};
        },
    };
}

fn activateSession(
    state: *server.ServerState,
    store: ?session_store.Store,
    activation: SessionActivation,
) !void {
    std.debug.assert(activation.writable != null);
    try server.releaseActiveSession(state);
    var restored_writable = activation.writable;
    const client_system_prompt: []u8 = activation.client_system_prompt orelse &.{};
    if (activation.workspace) |binding| try workspace_binding.commit(state, binding);
    if (activation.credential) |credential| server.adoptServerCredential(state, credential);
    const files: SavedFiles = &restored_writable.?;
    const tool_identities = try restoredToolIdentities(state.alloc, files);
    state.active_session = .{
        .session_id = activation.session_id,
        .store = store,
        .writable = restored_writable,
        .client_system_prompt = client_system_prompt,
        .tool_identities = tool_identities,
        .model = activation.model,
        .provider = activation.provider,
        .mode = state.cfg.mode_registry.default_mode_id,
        .workspace_root = state.workspace_root,
        .api_key = state.api_key,
        .credential_source = state.credential_source,
        .credential_refresh_after_ms = state.credential_refresh_after_ms,
        .account_id = state.account_id,
        .agent_step_limit = state.agent_step_limit,
        .max_tool_result_bytes = state.max_tool_result_bytes,
        .fast_mode = activation.fast_mode,
        .ultrafast_mode = activation.ultrafast_mode,
        .effort = activation.effort,
        .first_call_tool_choice = state.first_call_tool_choice,
        .permission_mode = state.permission_mode,
        .permission_rules = state.permission_rules,
        .session_rt = activation.session_rt,
        .mcp = activation.mcp,
        .cancel_flag = std.atomic.Value(bool).init(false),
        .pending_prompt_id = null,
    };
    server.enableSubagentHost(state);
    state.active_session.?.session_rt.attachProfileUsagePublisher(state.alloc);
    if (state.cfg.provider_set.select(activation.provider).deferred_usage == null) {
        state.active_session.?.session_rt.usage.clearReconciliationCredential();
    } else if (state.credential_source) |source| {
        state.active_session.?.session_rt.usage.replaceProviderReconciliationCredential(
            state.alloc,
            activation.provider,
            source,
            state.account_id,
            state.api_key,
        );
    } else {
        state.active_session.?.session_rt.usage.clearReconciliationCredential();
    }
}


fn handleLoadFailure(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    err: anyerror,
) !void {
    debug_trace.logf(
        "acp",
        "session operation=load outcome=failed error={s}",
        .{@errorName(err)},
    );
    if (err == error.SessionWorkspaceRebindFailed) {
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.internal_error,
            .message = "Failed to persist session workspace rebind",
        });
    }
    if (err == error.SessionBusy) {
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.internal_error,
            .message = "Session is busy",
        });
    }
    if (err == error.InvalidSessionId) {
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = "Invalid session ID",
        });
    }
    if (err == error.OneOffSessionNotResumable) {
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = "Subagent child sessions cannot be resumed directly",
        });
    }
    if (err == error.InvalidSessionFormat or
        err == error.UnsupportedSessionSchema or
        err == error.UnsupportedSessionFormat or
        err == error.SessionAuthorityBoundaryUnavailable or
        err == error.SessionAuthorityIntentCleanupPending or
        err == error.SessionPathUnsafe or
        err == error.DurablePathUnsafe)
    {
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.internal_error,
            .message = "Session could not be loaded",
        });
    }
    return state.writer.writeError(alloc, msg.id, .{
        .code = ErrorCode.invalid_params,
        .message = "Session not found",
    });
}

pub fn handleListSessions(state: *server.ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params_arena = std.heap.ArenaAllocator.init(alloc);
    defer mem_utils.deinit_arena(params_arena);
    const params = parseListSessionsParams(params_arena.allocator(), msg) catch
        return state.writer.writeError(alloc, msg.id, .{
            .code = ErrorCode.invalid_params,
            .message = "Invalid params",
        });
    var store = (if (state.cfg.home_override) |home|
        session_store.Store.initReadOnlyFromHome(alloc, home, params.cwd orelse state.workspace_root)
    else
        session_store.Store.initReadOnly(alloc, params.cwd orelse state.workspace_root)) catch {
        try state.writer.writeResponse(alloc, msg.id, "{\"sessions\":[]}");
        return;
    };
    defer store.deinit(alloc);
    var page = subagent_resume_admission.listVisiblePage(
        store,
        alloc,
        if (params.cwd != null) .current_workspace else .all_workspaces,
        params.continuation,
        session_store.session_list_default_limit,
    ) catch {
        try state.writer.writeResponse(alloc, msg.id, "{\"sessions\":[]}");
        return;
    };
    defer page.deinit(alloc);
    try writeSessionPage(state, alloc, msg, page.summaries.items, page.has_more);
}

fn writeSessionPage(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    summaries: []const session_store.SessionSummary,
    has_more: bool,
) !void {
    var next_cursor_buf: [320]u8 = undefined;
    const next_cursor = if (has_more and summaries.len > 0)
        try std.fmt.bufPrint(&next_cursor_buf, "v1:{d}:{s}", .{
            summaries[summaries.len - 1].updated_at_ms,
            summaries[summaries.len - 1].id,
        })
    else
        null;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessions\":[");
    var wrote_session = false;
    for (summaries) |summary| {
        const workspace_root = summary.workspace_root orelse {
            debug_trace.logf(
                "acp",
                "session operation=list outcome=omitted id={s} reason=workspace_unknown",
                .{summary.id},
            );
            continue;
        };
        if (!std.fs.path.isAbsolute(workspace_root)) {
            debug_trace.logf(
                "acp",
                "session operation=list outcome=omitted id={s} reason=workspace_not_absolute",
                .{summary.id},
            );
            continue;
        }
        if (wrote_session) try out.writer.writeAll(",");
        wrote_session = true;
        try out.writer.writeAll("{\"sessionId\":");
        try writeJsonStr(summary.id, &out.writer);
        try out.writer.writeAll(",\"cwd\":");
        try writeJsonStr(workspace_root, &out.writer);
        if (summary.title) |title| {
            try out.writer.writeAll(",\"title\":");
            try writeJsonStr(title, &out.writer);
        }
        try out.writer.writeAll(",\"updatedAt\":");
        const iso = try formatIso8601(alloc, summary.updated_at_ms);
        defer alloc.free(iso);
        try writeJsonStr(iso, &out.writer);
        try out.writer.writeAll("}");
    }
    try out.writer.writeAll("]");
    if (next_cursor) |cursor| {
        try out.writer.writeAll(",\"nextCursor\":");
        try writeJsonStr(cursor, &out.writer);
    }
    try out.writer.writeAll("}");
    try state.writer.writeResponse(alloc, msg.id, out.writer.buffered());
}

const ListSessionsParams = struct {
    cwd: ?[]const u8 = null,
    continuation: ?session_store.ResumableSessionContinuation = null,
};

fn parseListSessionsParams(
    alloc: Allocator,
    msg: *jsonrpc.Message,
) !ListSessionsParams {
    const raw = msg.params_raw orelse return .{};
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch
        return error.InvalidParams;
    if (parsed.value != .object) return error.InvalidParams;
    var result = ListSessionsParams{};
    if (parsed.value.object.get("cwd")) |cwd| {
        if (cwd != .null) {
            if (cwd != .string or !std.fs.path.isAbsolute(cwd.string)) {
                return error.InvalidParams;
            }
            result.cwd = cwd.string;
        }
    }
    if (parsed.value.object.get("cursor")) |cursor| {
        if (cursor != .null) {
            if (cursor != .string) return error.InvalidParams;
            result.continuation = parseListCursor(cursor.string) catch
                return error.InvalidParams;
        }
    }
    return result;
}

fn parseListCursor(raw: []const u8) !session_store.ResumableSessionContinuation {
    if (raw.len == 0 or raw.len > 320) return error.InvalidParams;
    var fields = std.mem.splitScalar(u8, raw, ':');
    if (!std.mem.eql(u8, fields.next() orelse return error.InvalidParams, "v1")) {
        return error.InvalidParams;
    }
    const updated_at_ms = std.fmt.parseInt(
        i64,
        fields.next() orelse return error.InvalidParams,
        10,
    ) catch return error.InvalidParams;
    const id = fields.next() orelse return error.InvalidParams;
    if (updated_at_ms < 0 or fields.next() != null) return error.InvalidParams;
    session_store.validateSessionId(id) catch return error.InvalidParams;
    return .{ .updated_at_ms = updated_at_ms, .id = id };
}

fn sendActiveHistoryUpdates(state: *server.ServerState, alloc: Allocator, session_id: []const u8) !void {
    const active = &state.active_session.?;
    if (active.store) |store| {
        const Visitor = struct {
            state: *server.ServerState,
            alloc: Allocator,
            session_id: []const u8,
            pub fn append(self: *@This(), turn: types.HistoryTurn) !void {
                try sendHistoryTurnAsUpdates(self.state, self.alloc, self.session_id, turn);
            }
        };
        var visitor = Visitor{ .state = state, .alloc = alloc, .session_id = session_id };
        return store.visitConversationHistory(alloc, session_id, &visitor);
    }
    for (active.session_rt.agent.history.items) |turn| {
        try sendHistoryTurnAsUpdates(state, alloc, session_id, turn);
    }
}

fn sendHistoryTurnAsUpdates(state: *server.ServerState, alloc: Allocator, session_id: []const u8, turn: types.HistoryTurn) !void {
    switch (turn) {
        .assistant => |assistant| try sendUserHistoryTurn(state, alloc, session_id, assistant.user),
        .interrupted => |interrupted| try sendUserHistoryTurn(state, alloc, session_id, interrupted.user),
        .compacted_summary => return,
    }
    switch (turn) {
        .assistant => |assistant| {
            try sendExecutionHistory(state, alloc, session_id, assistant.execution);
            try sendAgentHistoryChunk(state, alloc, session_id, assistant.assistant);
        },
        .interrupted => |i| {
            try sendExecutionHistory(state, alloc, session_id, i.execution);
            if (i.assistant) |assistant| {
                if (assistant.len > 0) try sendAgentHistoryChunk(state, alloc, session_id, assistant);
            }
            try sendAgentHistoryChunk(
                state,
                alloc,
                session_id,
                session_runtime.interruptedTurnNotice(i).body,
            );
        },
        .compacted_summary => {},
    }
}

fn sendUserHistoryTurn(
    state: *server.ServerState,
    alloc: Allocator,
    session_id: []const u8,
    user: types.UserTurn,
) !void {
    var message_id: acp_types.MessageIdBuffer = undefined;
    const stable_message_id = acp_types.generateMessageId(&message_id);
    if (user.text.len > 0) {
        try sendUserHistoryChunk(state, alloc, session_id, stable_message_id, user.text);
    }
    for (user.images) |attachment| {
        var snapshot = image_attachments.loadVerifiedSnapshot(alloc, attachment, .{}) catch |err| {
            if (err == error.OutOfMemory) return err;
            debug_trace.logf(
                "acp",
                "image history replay omitted id={d} err={s}",
                .{ attachment.id, @errorName(err) },
            );
            var unavailable: [96]u8 = undefined;
            const notice = try std.fmt.bufPrint(
                &unavailable,
                "Image #{d} unavailable",
                .{attachment.id},
            );
            try sendUserHistoryChunk(state, alloc, session_id, stable_message_id, notice);
            continue;
        };
        defer snapshot.deinit(alloc);
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        try out.writer.writeAll("{\"sessionId\":");
        try writeJsonStr(session_id, &out.writer);
        try out.writer.writeAll(",\"update\":");
        try acp_types.writeUserImageChunk(
            &out.writer,
            stable_message_id,
            snapshot.media_type,
            snapshot.bytes,
        );
        try out.writer.writeAll("}");
        try state.writer.writeNotification(alloc, "session/update", out.writer.buffered());
    }
}

fn sendUserHistoryChunk(
    state: *server.ServerState,
    alloc: Allocator,
    session_id: []const u8,
    message_id: []const u8,
    text: []const u8,
) !void {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(session_id, &out.writer);
    try out.writer.writeAll(",\"update\":");
    try acp_types.writeUserMessageChunk(
        &out.writer,
        message_id,
        text,
    );
    try out.writer.writeAll("}");
    try state.writer.writeNotification(alloc, "session/update", out.writer.buffered());
}

fn sendExecutionHistory(
    state: *server.ServerState,
    alloc: Allocator,
    session_id: []const u8,
    execution: types.ExecutionMemory,
) !void {
    if (execution.isEmpty()) return;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer mem_utils.deinit_arena(arena_state);
    const frames = try planExecutionReplay(
        arena_state.allocator(),
        tool_call_presentation.activeToolRegistry(state),
        activeSessionMcp(state),
        if (state.active_session) |*active| &active.tool_identities else null,
        execution,
    );
    for (frames) |frame| {
        switch (frame) {
            .assistant_text => |text| try sendAgentHistoryChunk(state, alloc, session_id, text),
            .steering_text => |text| try sendSteeringHistoryChunk(state, alloc, session_id, text),
            .tool_call => |call| try sendHistoryToolCall(state, alloc, session_id, call),
        }
    }
}

const ReplayToolCall = struct {
    id: []const u8,
    name: []const u8,
    title: []const u8,
    meta: acp_types.ToolCallMeta,
    kind: acp_types.ToolCallKind,
    status: acp_types.ToolCallStatus,
    raw_input: ?std.json.Value,
    content_text: ?[]const u8,
};

const ReplayFrame = union(enum) {
    assistant_text: []const u8,
    steering_text: []const u8,
    tool_call: ReplayToolCall,
};

fn replayStatus(result: ?types.PersistedToolResult) acp_types.ToolCallStatus {
    const r = result orelse return .pending;
    return switch (r.status) {
        .success => .completed,
        .failure => .failed,
    };
}

fn findToolResultIndex(results: []const types.PersistedToolResult, call_id: []const u8) ?usize {
    for (results, 0..) |result, i| {
        if (std.mem.eql(u8, result.tool_call_id, call_id)) return i;
    }
    return null;
}

fn planToolCallFrame(
    arena: Allocator,
    registry: tool_dispatch.Registry,
    mcp: ?*mcp_runtime.McpRuntime,
    identities: ?*tool_call_identities.Record,
    call: types.ToolCall,
    result: ?types.PersistedToolResult,
) !ReplayToolCall {
    const name = tool_call_presentation.acpToolName(call.name);
    const mcp_identity = if (registry.lookup(call.name) == null)
        (if (mcp) |runtime| runtime.toolIdentity(arena, call.name) catch null else null) orelse
            if (identities) |record| try record.lookup(arena, call.name) else null
    else
        null;
    const presentation = tool_call_presentation.describeToolCall(registry, arena, call, mcp_identity);
    const masked_arguments = try agent_execution_memory.redactToolArgumentsJson(arena, call.name, call.arguments_json);
    const parsed: ?std.json.Parsed(std.json.Value) = std.json.parseFromSlice(
        std.json.Value,
        arena,
        masked_arguments,
        .{},
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    };
    return .{
        .id = call.id,
        .name = name,
        .title = presentation.title,
        .meta = presentation.meta,
        .kind = tool_call_presentation.mapToolKind(name),
        .status = replayStatus(result),
        .raw_input = if (parsed) |p| p.value else null,
        .content_text = if (result) |r| if (r.output.len > 0)
            tool_call_presentation.toolUpdateContentText(r.status == .failure, r.output)
        else
            null else null,
    };
}

fn hostChannel(state: *server.ServerState) ?message_carrier.Carrier {
    return mcp_carrier.carrier(state);
}

fn activeSessionMcp(state: *server.ServerState) ?*mcp_runtime.McpRuntime {
    const session = if (state.active_session) |*active| active else return null;
    return session.mcp;
}

fn planExecutionReplay(
    arena: Allocator,
    registry: tool_dispatch.Registry,
    mcp: ?*mcp_runtime.McpRuntime,
    identities: ?*tool_call_identities.Record,
    execution: types.ExecutionMemory,
) ![]ReplayFrame {
    var frames: std.ArrayList(ReplayFrame) = .empty;
    var steering_index = try appendSteeringReplay(arena, &frames, execution.steering, 0, 0);
    for (execution.tool_steps, 0..) |step, step_index| {
        if (step.assistant) |assistant| {
            if (assistant.len > 0) try frames.append(arena, .{ .assistant_text = assistant });
        }
        const matched = try arena.alloc(bool, step.tool_results.len);
        @memset(matched, false);
        for (step.tool_calls) |call| {
            const result: ?types.PersistedToolResult = if (findToolResultIndex(step.tool_results, call.id)) |i| blk: {
                matched[i] = true;
                break :blk step.tool_results[i];
            } else null;
            try frames.append(arena, .{ .tool_call = try planToolCallFrame(arena, registry, mcp, identities, call, result) });
        }
        for (step.tool_results, 0..) |result, i| {
            if (matched[i]) continue;
            const call: types.ToolCall = .{
                .id = result.tool_call_id,
                .name = result.tool_name,
                .arguments_json = "{}",
            };
            try frames.append(arena, .{ .tool_call = try planToolCallFrame(arena, registry, mcp, identities, call, result) });
        }
        steering_index = try appendSteeringReplay(arena, &frames, execution.steering, steering_index, step_index + 1);
    }
    _ = try appendSteeringReplay(arena, &frames, execution.steering, steering_index, null);
    return frames.toOwnedSlice(arena);
}

fn appendSteeringReplay(
    arena: Allocator,
    frames: *std.ArrayList(ReplayFrame),
    steering: []const types.PersistedSteering,
    start: usize,
    completed_steps: ?usize,
) !usize {
    var index = start;
    while (index < steering.len) : (index += 1) {
        const entry = steering[index];
        if (completed_steps) |count| if (entry.after_tool_step_count != count) break;
        if (entry.assistant_prefix) |prefix| {
            if (prefix.len > 0) try frames.append(arena, .{ .assistant_text = prefix });
        }
        if (entry.text.len > 0) try frames.append(arena, .{ .steering_text = entry.text });
    }
    return index;
}

fn sendHistoryToolCall(
    state: *server.ServerState,
    alloc: Allocator,
    session_id: []const u8,
    call: ReplayToolCall,
) !void {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(session_id, &out.writer);
    try out.writer.writeAll(",\"update\":");
    try acp_types.writeToolCall(&out.writer, call.id, call.name, call.title, call.kind, .pending, call.raw_input, call.meta);
    try out.writer.writeAll("}");
    try state.writer.writeNotification(alloc, "session/update", out.writer.buffered());
    if (call.status == .pending) return;
    out.clearRetainingCapacity();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(session_id, &out.writer);
    try out.writer.writeAll(",\"update\":");
    try acp_types.writeToolCallUpdate(&out.writer, call.id, call.status, call.content_text);
    try out.writer.writeAll("}");
    try state.writer.writeNotification(alloc, "session/update", out.writer.buffered());
}

fn sendSteeringHistoryChunk(state: *server.ServerState, alloc: Allocator, session_id: []const u8, text: []const u8) !void {
    var message_id: acp_types.MessageIdBuffer = undefined;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(session_id, &out.writer);
    try out.writer.writeAll(",\"update\":");
    try acp_types.writeSteeringUserMessageChunk(
        &out.writer,
        acp_types.generateMessageId(&message_id),
        text,
        null,
    );
    try out.writer.writeAll("}");
    try state.writer.writeNotification(alloc, "session/update", out.writer.buffered());
}

fn sendAgentHistoryChunk(state: *server.ServerState, alloc: Allocator, session_id: []const u8, text: []const u8) !void {
    var message_id: acp_types.MessageIdBuffer = undefined;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(session_id, &out.writer);
    try out.writer.writeAll(",\"update\":");
    try acp_types.writeAgentMessageChunk(
        &out.writer,
        acp_types.generateMessageId(&message_id),
        text,
    );
    try out.writer.writeAll("}");
    try state.writer.writeNotification(alloc, "session/update", out.writer.buffered());
}

fn sendAvailableCommands(state: *server.ServerState, alloc: Allocator, session_id: []const u8, commands_json: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(session_id, &out.writer);
    try out.writer.writeAll(",\"update\":");
    try acp_types.writeAvailableCommandsUpdate(&out.writer, commands_json);
    try out.writer.writeAll("}");
    try state.writer.writeNotification(alloc, "session/update", out.writer.buffered());
}

pub fn sendActiveSessionInfoUpdate(state: *server.ServerState, alloc: Allocator) !void {
    const active = if (state.active_session) |*session| session else return;
    var metadata = try session_display_metadata.deriveFromHistory(
        alloc,
        active.session_rt.agent.history.items,
    );
    defer metadata.deinit(alloc);
    if (active.writable) |*writable| {
        if (try writable.conversationTitle(alloc)) |title| {
            metadata.deinit(alloc);
            metadata = .{ .present = true, .title = title };
        }
    }
    const updated_at_ms = if (active.writable) |*writable|
        writable.state.updated_at_ms
    else
        io_mod.milliTimestamp();
    const updated_at = try formatIso8601(alloc, @max(updated_at_ms, 0));
    defer alloc.free(updated_at);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(active.session_id, &out.writer);
    try out.writer.writeAll(",\"update\":");
    try acp_types.writeSessionInfoUpdate(&out.writer, metadata.title, updated_at);
    try out.writer.writeAll("}");
    try state.writer.writeNotification(alloc, "session/update", out.writer.buffered());
}

pub fn sendActiveSessionUsageUpdate(state: *server.ServerState, alloc: Allocator) !void {
    const active = if (state.active_session) |*session| session else return;
    const usage = active.session_rt.usage.liveContextSnapshot() orelse return;
    const provider_bundle = state.cfg.provider_set.select(active.provider);
    const capabilities = state.capability_resolver.available(
        active.model,
        provider_bundle.fallbackModelCapabilities(active.model),
    );
    const context_window = capabilities.context_window orelse return;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"sessionId\":");
    try writeJsonStr(active.session_id, &out.writer);
    try out.writer.writeAll(",\"update\":");
    try acp_types.writeUsageUpdate(
        &out.writer,
        usage.used,
        context_window,
        usage.complete_cost,
    );
    try out.writer.writeAll("}");
    try state.writer.writeNotification(alloc, "session/update", out.writer.buffered());
}

fn formatIso8601(alloc: Allocator, timestamp_ms: i64) ![]u8 {
    const epoch_secs: u64 = @intCast(@divTrunc(timestamp_ms, 1000));
    const epoch = std.time.epoch.EpochSeconds{ .secs = epoch_secs };
    const day = epoch.getDaySeconds();
    const year_day = epoch.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    return std.fmt.allocPrint(alloc, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        year_day.year,
        @intFromEnum(month_day.month),
        month_day.day_index + 1,
        day.getHoursIntoDay(),
        day.getMinutesIntoHour(),
        day.getSecondsIntoMinute(),
    });
}

pub fn writeModelConfigOption(
    w: *std.Io.Writer,
    current: []const u8,
    catalog: ?[]const model_catalog.ModelCatalogEntry,
) !void {
    try w.writeAll("{\"id\":\"model\",\"name\":\"Model\",\"category\":\"model\",\"type\":\"select\",\"currentValue\":");
    try writeJsonStr(current, w);
    try w.writeAll(",\"options\":[");
    const entries = catalog orelse &.{};
    var wrote_current = false;
    var name_buffer: [256]u8 = undefined;
    for (entries, 0..) |entry, i| {
        const id = entry.id;
        const display_name = if (entry.display_name) |name| name else model_display.displayNameInto(id, &name_buffer);
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"value\":");
        try writeJsonStr(id, w);
        try w.writeAll(",\"name\":");
        try writeJsonStr(display_name, w);
        try w.writeAll("}");
        if (std.mem.eql(u8, id, current)) wrote_current = true;
    }
    if (!wrote_current) {
        if (entries.len > 0) try w.writeAll(",");
        const display_name = model_display.displayNameInto(current, &name_buffer);
        try w.writeAll("{\"value\":");
        try writeJsonStr(current, w);
        try w.writeAll(",\"name\":");
        try writeJsonStr(display_name, w);
        try w.writeAll("}");
    }
    try w.writeAll("]}");
}

pub fn writeProviderConfigOption(
    w: *std.Io.Writer,
    current: model_provider.ProviderId,
    definitions: []const @import("../core/config/configured_provider.zig").Definition,
) !void {
    try w.writeAll("{\"id\":\"provider\",\"name\":\"Provider\",\"category\":\"_provider\",\"type\":\"select\",\"currentValue\":");
    try writeJsonStr(current.label(), w);
    try w.writeAll(",\"options\":[");
    for (definitions, 0..) |definition, index| {
        if (index > 0) try w.writeAll(",");
        try w.writeAll("{\"value\":");
        try writeJsonStr(definition.id, w);
        try w.writeAll(",\"name\":");
        try writeJsonStr(definition.displayName(), w);
        try w.writeAll("}");
    }
    try w.writeAll("]}");
}

pub fn writeModeConfigOption(
    w: *std.Io.Writer,
    registry: mode_registry.Registry,
    current: []const u8,
) !void {
    try w.writeAll("{\"id\":\"mode\",\"name\":\"Session Mode\",\"description\":\"Controls how the agent requests permission\",\"category\":\"mode\",\"type\":\"select\",\"currentValue\":");
    try writeJsonStr(current, w);
    try w.writeAll(",\"options\":[");
    for (registry.modes, 0..) |mode, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"value\":");
        try writeJsonStr(mode.id, w);
        try w.writeAll(",\"name\":");
        try writeJsonStr(mode.name, w);
        try w.writeAll(",\"description\":");
        try writeJsonStr(mode.description, w);
        try w.writeAll(",\"permissionMode\":");
        try writeJsonStr(@tagName(mode.permission_mode), w);
        try w.writeAll("}");
    }
    try w.writeAll("]}");
}

fn writeModesArray(w: *std.Io.Writer, registry: mode_registry.Registry) !void {
    try w.writeAll("[");
    for (registry.modes, 0..) |mode, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"id\":");
        try writeJsonStr(mode.id, w);
        try w.writeAll(",\"name\":");
        try writeJsonStr(mode.name, w);
        try w.writeAll(",\"description\":");
        try writeJsonStr(mode.description, w);
        try w.writeAll("}");
    }
    try w.writeAll("]");
}

pub const EffortConfigState = struct {
    efforts: model_capabilities.ReasoningEffortOptions,
    current: types.ReasoningEffort,
};

pub fn effortConfigState(state: *server.ServerState) ?EffortConfigState {
    const active = if (state.active_session) |*session| session else return null;
    const bundle = state.cfg.provider_set.select(active.provider);
    const capabilities = state.capability_resolver.available(
        active.model,
        bundle.fallbackModelCapabilities(active.model),
    );
    if (capabilities.reasoning_efforts.len == 0) return null;
    return .{ .efforts = capabilities.reasoning_efforts, .current = active.effort };
}

pub fn ultrafastConfigState(state: *server.ServerState) ?bool {
    const active = if (state.active_session) |*session| session else return null;
    const bundle = state.cfg.provider_set.select(active.provider);
    const capabilities = state.capability_resolver.available(
        active.model,
        bundle.fallbackModelCapabilities(active.model),
    );
    if (!capabilities.supports_ultrafast_mode) return null;
    return active.ultrafast_mode;
}

pub fn writeUltrafastConfigOption(w: *std.Io.Writer, current: bool) !void {
    try w.writeAll("{\"id\":\"ultrafast\",\"name\":\"Ultrafast Mode\",\"description\":\"Uses the model's ultrafast Gateway lane\",\"category\":\"speed\",\"type\":\"select\",\"currentValue\":");
    try writeJsonStr(if (current) "true" else "false", w);
    try w.writeAll(",\"options\":[{\"value\":\"false\",\"name\":\"off\"},{\"value\":\"true\",\"name\":\"on\"}]}");
}

pub fn effortSupportedBy(efforts: model_capabilities.ReasoningEffortOptions, effort: types.ReasoningEffort) bool {
    if (effort == .auto) return true;
    for (efforts.slice()) |option| {
        if (option.eql(effort)) return true;
    }
    return false;
}

pub fn writeEffortConfigOption(
    w: *std.Io.Writer,
    efforts: model_capabilities.ReasoningEffortOptions,
    current: types.ReasoningEffort,
) !void {
    try w.writeAll("{\"id\":\"effort\",\"name\":\"Reasoning Effort\",\"description\":\"Controls how much the model thinks before responding\",\"category\":\"thought_level\",\"type\":\"select\",\"currentValue\":");
    try writeJsonStr(current.label(), w);
    try w.writeAll(",\"options\":[{\"value\":\"auto\",\"name\":\"default\"}");
    var current_listed = current == .auto;
    for (efforts.slice()) |effort| {
        if (effort.eql(current)) current_listed = true;
        try w.writeAll(",{\"value\":");
        try writeJsonStr(effort.label(), w);
        try w.writeAll(",\"name\":");
        try writeJsonStr(effort.displayLabel(), w);
        try w.writeAll("}");
    }
    if (!current_listed) {
        try w.writeAll(",{\"value\":");
        try writeJsonStr(current.label(), w);
        try w.writeAll(",\"name\":");
        try writeJsonStr(current.displayLabel(), w);
        try w.writeAll("}");
    }
    try w.writeAll("]}");
}

fn readCaptured(capture_file: *std.Io.File, alloc: Allocator) ![]u8 {
    try capture_file.sync(io_mod.getIo());
    return io_mod.readFileToEnd(alloc, capture_file, 1024 * 1024);
}

var acp_session_stable_test_environ: ?*std.process.Environ.Map = null;

fn stableAcpSessionTestEnviron() !*const std.process.Environ.Map {
    if (acp_session_stable_test_environ) |map| return map;
    const alloc = std.heap.page_allocator;
    const map = try alloc.create(std.process.Environ.Map);
    map.* = std.process.Environ.Map.init(alloc);
    acp_session_stable_test_environ = map;
    return map;
}

const AcpSessionTestHome = struct {
    alloc: Allocator,
    map: std.process.Environ.Map,
    fn install(alloc: Allocator, home: []const u8) !*AcpSessionTestHome {
        _ = try stableAcpSessionTestEnviron();
        const self = try alloc.create(AcpSessionTestHome);
        errdefer alloc.destroy(self);
        self.* = .{
            .alloc = alloc,
            .map = std.process.Environ.Map.init(alloc),
        };
        errdefer self.map.deinit();
        try self.map.put("HOME", home);
        io_mod.setEnvironMap(&self.map);
        return self;
    }
    fn deinit(self: *AcpSessionTestHome) void {
        if (acp_session_stable_test_environ) |map| {
            io_mod.setEnvironMap(map);
        }
        self.map.deinit();
        const alloc = self.alloc;
        alloc.destroy(self);
    }
};

fn gatherNoopContextForTest(_: Allocator, _: context_contract.InitialContextInput) context_contract.ProviderError!context_contract.ProviderContext {
    return .{};
}

fn appendNoopStaticContextForTest(_: context_contract.StaticContextInput, _: Allocator, _: *std.ArrayList(types.ChatMessage)) context_contract.ProviderError!void {}

fn appendNoopTransientContextForTest(_: context_contract.TransientContextInput, _: Allocator, _: *std.ArrayList(types.ChatMessage)) context_contract.ProviderError!void {}

const test_session_context_registry = context_contract.Registry{ .default_provider = .{
    .id = "test.acp_session_context",
    .gather_project_context_fn = gatherNoopContextForTest,
    .select_applicable_project_context_fn = context_contract.selectNoApplicableProjectContext,
    .append_static_fn = appendNoopStaticContextForTest,
    .append_transient_fn = appendNoopTransientContextForTest,
} };

const test_session_modes = [_]mode_registry.ModeSpec{
    .{ .id = "review", .name = "Review", .description = "Review changes" },
    .{ .id = "inspect", .name = "Inspect", .description = "Inspect a workspace" },
};

const test_session_mode_registry = mode_registry.Registry{
    .default_mode_id = "inspect",
    .modes = test_session_modes[0..],
};

fn acpSessionTestConfig() server.Config {
    return .{
        .default_model = "test/model",
        .default_agent_step_limit = 8,
        .retry_count = 0,
        .models_path = "/v1/models",
        .oauth_transport = oauth_http.provider,
        .provider_set = provider_set.fallback_only(.{}),
        .secret_store = host.unavailable_secret_store,
        .prompt_policy = .{ .system_prompt = "test" },
        .ignored_list_entries = &.{},
        .max_list_entries = 100,
        .max_read_file_bytes = 64 * 1024,
        .max_read_file_lines = 1000,
        .max_read_file_line_len = 4096,
        .max_command_output_bytes = 64 * 1024,
        .max_tool_result_bytes = 64 * 1024,
        .max_history_turns = 100,
        .context_registry = test_session_context_registry,
        .mode_registry = test_session_mode_registry,
    };
}

fn initAcpSessionTestState(
    alloc: Allocator,
    workspace_root: []const u8,
    capture: std.Io.File,
) !server.ServerState {
    const workspace = try alloc.dupe(u8, workspace_root);
    errdefer alloc.free(workspace);
    const api_key = try alloc.dupe(u8, "test-key");
    errdefer alloc.free(api_key);
    const selected_model = try alloc.dupe(u8, "test/model");
    errdefer alloc.free(selected_model);
    const configured_model = try alloc.dupe(u8, "test/model");
    errdefer alloc.free(configured_model);
    return .{
        .alloc = alloc,
        .cfg = acpSessionTestConfig(),
        .writer = .{ .stdout = capture },
        .workspace_root = workspace,
        .api_key = api_key,
        .credential_source = .configured,
        .selected_model = selected_model,
        .configured_model = configured_model,
        .agent_step_limit = 8,
        .max_tool_result_bytes = 64 * 1024,
    };
}
