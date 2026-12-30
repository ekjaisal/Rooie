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

const tool_operations = @import("tool_operations.zig");
const feature_operations = @import("feature_operations.zig");
const feature_catalog_runtime = @import("feature_catalog_runtime.zig");
const legacy_elicitation_runtime = @import("legacy_elicitation_runtime.zig");
const feature_transport = @import("feature_transport.zig");
const catalog_refresh = @import("catalog_refresh.zig");
const tool_search = @import("tool_search.zig");
const server_views = @import("server_views.zig");
const std = @import("std");
const atomic_value = @import("atomic_value.zig");
const server_connection = @import("server_connection.zig");
const builtin = @import("builtin");
const build_options = @import("build_options");
const collections = @import("../shared/collections.zig");
const io_mod = @import("../shared/io.zig");
const mem_utils = @import("../shared/mem_utils.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const mcp_contract = @import("mcp_contract.zig");
const mcp_auth = @import("mcp_auth.zig");
const server_auth = @import("server_auth.zig");
const server_subscriptions = @import("server_subscriptions.zig");
const server_transport = @import("server_transport.zig");
const server_lifecycle = @import("server_lifecycle.zig");
const mcp_auth_store = @import("mcp_auth_store.zig");
const text_utils = @import("../shared/text_utils.zig");
const selected_schema = @import("selected_schema.zig");
const tool_names = @import("tool_names.zig");
const tool_catalog = @import("tool_catalog.zig");
const tool_snapshot = @import("tool_snapshot.zig");
const feature_catalog = @import("feature_catalog.zig");
const feature_snapshot = @import("feature_snapshot.zig");
const FeatureIdentitySnapshot = feature_snapshot.Snapshot;
const ToolCallSnapshot = tool_snapshot.Snapshot;
const model_tool_schema = @import("../tooling/model_tool_schema.zig");
const permissions = @import("../permissions/permissions.zig");
const tool_dispatch = @import("../tooling/tool_dispatch.zig");
const tool_result_limits = @import("../tooling/tool_result_limits.zig");
const types = @import("../shared/types.zig");
const context_limits = @import("../config/context_limits.zig");
const model_context_encoding = @import("../shared/model_context_encoding.zig");
const lexical_relevance = @import("../shared/lexical_relevance.zig");
const capability_retrieval = @import("../tooling/capability_retrieval.zig");
const tool_mcp_runtime = @import("../tooling/tool_mcp_runtime.zig");
const legacy_http_sse = @import("legacy_http_sse.zig");
const legacy_streamable_http = @import("legacy_streamable_http.zig");
const elicitation = @import("elicitation.zig");
const legacy_url_completion = @import("legacy_url_completion.zig");
const mrtr = @import("mrtr.zig");
const operation_control = @import("operation_control.zig");
const controlled_lock = @import("controlled_lock.zig");
const mcp_json = @import("mcp_json.zig");
const protocol_negotiation = @import("protocol_negotiation.zig");
const protocol_messages = @import("protocol_messages.zig");
const buildDiscoverRequest = protocol_messages.buildDiscoverRequest;
const buildToolsListRequest = protocol_messages.buildToolsListRequest;
const writeModernRequestMetadata = protocol_messages.writeModernRequestMetadata;
const buildToolCallRequest = protocol_messages.buildToolCallRequest;
const buildToolCallRequestForProtocol = protocol_messages.buildToolCallRequestForProtocol;
const buildLegacyInitializeRequest = protocol_messages.buildLegacyInitializeRequest;
const buildCancellationNotification = protocol_messages.buildCancellationNotification;
const parseServerCapabilitiesFromResponse = protocol_messages.parseServerCapabilitiesFromResponse;
const parseServerIdentity = protocol_messages.parseServerIdentity;
const parseServerCapabilities = protocol_messages.parseServerCapabilities;
const featureProtocol = protocol_messages.featureProtocol;
const docker_run = @import("docker_run.zig");
const stdio_dispatcher = @import("stdio_dispatcher.zig");
const streamable_http = @import("streamable_http.zig");
const catalog_freshness = @import("catalog_freshness.zig");
const access_policy = @import("access_policy.zig");
const health = @import("health.zig");
const model_catalog = @import("model_catalog.zig");
const startup_admission = @import("startup_admission.zig");
const project_config = @import("project_config.zig");
const tool_subscription = @import("tool_subscription.zig");
const completion_feature = @import("features/completion.zig");
const prompts_feature = @import("features/prompts.zig");
const resources_feature = @import("features/resources.zig");
const tools_feature = @import("features/tools.zig");
const tool_result = @import("tool_result.zig");

const Allocator = std.mem.Allocator;
const legacy_2025_06_protocol_version = protocol_negotiation.legacy_2025_06_protocol_version;
const legacy_2025_11_protocol_version = protocol_negotiation.legacy_2025_11_protocol_version;
const modern_protocol_version = protocol_negotiation.modern_protocol_version;
const missing_required_client_capability_code: i64 = -32021;
const unsupported_protocol_version_code = protocol_negotiation.unsupported_protocol_version_code;
const default_mcp_search_limit: usize = 8;
const max_mcp_search_limit: usize = 20;
const mcp_tool_description_search_bytes: usize = 2 * 1024;
const mcp_tool_schema_search_bytes: usize = 4 * 1024;
const max_early_legacy_url_completions_per_window = legacy_url_completion.max_early_legacy_url_completions_per_window;
const max_legacy_url_completion_candidates = legacy_url_completion.max_legacy_url_completion_candidates;
const allocateGeneration = @import("server_lifetime.zig").allocateIdentity;

const lockRwSharedUntil = controlled_lock.rwSharedUntil;
const lockRwUntil = controlled_lock.rwUntil;
const lockMutexUntil = controlled_lock.mutexUntil;
const checkOperationControl = controlled_lock.checkOperation;
const StdioProtocol = protocol_negotiation.Protocol;
const DiscoveryOutcome = protocol_negotiation.DiscoveryOutcome;
const LegacyStdioVersion = protocol_negotiation.LegacyStdioVersion;
const LegacyInitializeObservation = protocol_negotiation.LegacyInitializeObservation;
const LegacyInitializeTransition = protocol_negotiation.LegacyInitializeTransition;
const decideLegacyInitializeTransition = protocol_negotiation.decideLegacyInitializeTransition;
const classifyResponsePayload = protocol_negotiation.classifyResponsePayload;
const classifyDiscoveryResponse = protocol_negotiation.classifyDiscoveryResponse;
const classifyHttpDiscoveryResponse = protocol_negotiation.classifyHttpDiscoveryResponse;
const classifyLegacyInitializeResponse = protocol_negotiation.classifyLegacyInitializeResponse;

pub const LoadRuntimeFn = *const fn (
    Allocator,
    []const u8,
    elicitation.Capabilities,
) anyerror!?*McpRuntime;

pub const PreviewNativeWorkspaceAuthorityFn = *const fn (
    Allocator,
    []const u8,
) anyerror![][]u8;

const connection_control = @import("connection_control.zig");
const operation_authority = @import("operation_authority.zig");
const message_carrier_mod = @import("message_carrier.zig");
const startupDeadline = connection_control.startupDeadline;
const ConnectionControl = connection_control.Control;

const LegacyUrlWaiter = legacy_url_completion.Waiter;
const LegacyUrlWireCompletionIdentity = legacy_url_completion.WireCompletionIdentity;
const LegacyUrlCompletionCandidate = legacy_url_completion.Candidate;
const LegacyUrlCompletionReplayStep = legacy_url_completion.ReplayStep;

fn awaitFeatureServer(
    runtime: *McpRuntime,
    server: *const McpServer,
    deadline: std.Io.Clock.Timestamp,
    cancel_flag: ?*std.atomic.Value(bool),
) !void {
    if (server.config.source == .workspace and server.config.workspace_admission != .approved) return error.McpWorkspaceApprovalRequired;
    while (server.startup_state.load(.acquire) == .loading or
        (runtime.isDiscovering() and server.startup_state.load(.acquire) == .idle))
    {
        if (server.cancellation().load(.acquire)) return error.Cancelled;
        try checkOperationControl(io_mod.getIo(), deadline, cancel_flag);
        try io_mod.getIo().sleep(.fromMilliseconds(5), .awake);
    }
    if (server.cancellation().load(.acquire)) return error.Cancelled;
    try checkOperationControl(io_mod.getIo(), deadline, cancel_flag);
}

fn completeFeatureArgument(
    self: *McpRuntime,
    alloc: Allocator,
    server_name: []const u8,
    reference: completion_feature.Reference,
    argument: completion_feature.Argument,
    context_arguments: []const completion_feature.Argument,
    cancel_flag: ?*std.atomic.Value(bool),
    access: tool_mcp_runtime.Access,
) !CompletionResult {
    var operation_access = try OperationAccessGuard.init(
        self.alloc,
        access,
        self.generation,
    );
    defer operation_access.deinit();
    try operation_access.authorize(.{ .feature_server = server_name });
    const server = self.acquireServer(server_name) orelse return error.McpServerNotFound;
    defer server.lifetime.release(io_mod.getIo());
    const deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{
        .clock = .awake,
        .raw = .fromMilliseconds(server.config.operation_timeout_ms),
    });
    try awaitFeatureServer(self, server, deadline, cancel_flag);
    return feature_operations.completeFeatureArgument(self.featureCatalogs(), alloc, server, deadline, reference, argument, context_arguments, cancel_flag, access);
}

pub const ServerState = server_connection.ServerState;

pub const ToolFreshness = catalog_freshness.Freshness;
const DiscoveryState = server_connection.DiscoveryState;

pub const McpServerConfig = mcp_contract.McpServerConfig;
const freeOwnedStrings = mcp_contract.freeOwnedStrings;

const catalog_state = @import("catalog_state.zig");
pub const McpTool = catalog_state.McpTool;
pub const ToolCatalogSnapshot = catalog_state.ToolCatalogSnapshot;
pub const ResourceCatalogSnapshot = catalog_state.ResourceCatalogSnapshot;
pub const ResourceTemplateCatalogSnapshot = catalog_state.ResourceTemplateCatalogSnapshot;
pub const PromptCatalogSnapshot = catalog_state.PromptCatalogSnapshot;
pub const ResourceReadCacheEntry = catalog_state.ResourceReadCacheEntry;
pub const ServerCapabilities = catalog_state.ServerCapabilities;

const feature_result = @import("feature_result.zig");
pub const ResourceSummary = feature_result.ResourceSummary;
pub const ResourceCatalogResult = feature_result.ResourceCatalogResult;
pub const PromptSummary = feature_result.PromptSummary;
pub const PromptCatalogResult = feature_result.PromptCatalogResult;
pub const FeatureCallOptions = feature_result.FeatureCallOptions;
pub const ResourceReadResult = feature_result.ResourceReadResult;
pub const PromptGetResult = feature_result.PromptGetResult;
pub const CompletionResult = feature_result.CompletionResult;

const ServerAccessPrecommit = operation_authority.SendGuard;

const OperationAccessGuard = operation_authority.Guard;

const max_tool_display_title_bytes: usize = 200;

fn rulesHideMcpTool(
    alloc: Allocator,
    permission_rules: types.PermissionRuleSet,
    server_name: []const u8,
    tool: McpTool,
) Allocator.Error!bool {
    if (permission_rules.rules.len == 0) return false;
    const permission_name = try tool_names.permissionNameOf(alloc, server_name, tool.original_name);
    defer alloc.free(permission_name);
    return permissions.mcpRulesHide(permission_rules, .{
        .alias = tool.prefixed_name,
        .permission = permission_name,
    });
}

fn toolDisplayTitle(alloc: Allocator, tool: McpTool) Allocator.Error!?[]u8 {
    if (tool.title) |title| {
        if (usableDisplayTitle(title)) |value| return try alloc.dupe(u8, value);
    }
    const annotations = tool.annotations_json orelse return null;
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, annotations, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const title = parsed.value.object.get("title") orelse return null;
    if (title != .string) return null;
    const value = usableDisplayTitle(title.string) orelse return null;
    return try alloc.dupe(u8, value);
}

pub fn usableDisplayTitle(title: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, title, " \t\r\n");
    if (trimmed.len == 0 or !std.unicode.utf8ValidateSlice(trimmed)) return null;
    for (trimmed) |byte| if (byte < 0x20 or byte == 0x7f) return null;
    return text_utils.utf8PrefixByBytes(trimmed, max_tool_display_title_bytes);
}

const authorizeLiveAccess = operation_authority.authorizeLiveAccess;
const resolveLiveAuthority = operation_authority.resolveLiveAuthority;

const bindingForSnapshot = tool_snapshot.binding;

const snapshotServerHealthBeforeDiscoveryPublication = server_views.snapshotServerHealthBeforeDiscoveryPublication;
const snapshotServerHealth = server_views.snapshotServerHealth;
const configuredAuthenticationState = server_views.configuredAuthenticationState;
const serverAuthenticationState = server_views.serverAuthenticationState;
const snapshotServerModelSummary = server_views.snapshotServerModelSummary;
const terminalSafeOwned = server_views.terminalSafeOwned;
const healthFailureForState = server_views.healthFailureForState;

const DetachedTransport = server_connection.DetachedTransport;
pub const McpServer = server_connection.Server;

pub fn killAllStdioChildrenForProcessExit() bool {
    return stdio_dispatcher.killAllForProcessExit();
}

pub const McpRuntime = struct {
    alloc: Allocator,
    completions: legacy_url_completion.State,
    tool_aliases: tool_names.Registry,
    generation: u64,
    servers: std.ArrayList(*McpServer) = .empty,
    pending_servers: []const *McpServer = &.{},
    reload_mutex: std.Io.Mutex = .init,
    workspace_diagnostics: std.ArrayList(project_config.WorkspaceDiagnostic) = .empty,
    server_mutex: std.Io.RwLock = .init,
    catalog_mutex: std.Io.RwLock = .init,
    lifecycle_mutex: std.Io.Mutex = .init,
    lifecycle_cond: std.Io.Condition = .init,
    active_users: usize = 0,
    retiring: std.atomic.Value(bool) = .init(false),
    tool_registry: tool_dispatch.Registry = .{},
    legacy_elicitation_capabilities: elicitation.Capabilities = .{},
    message_carrier: ?message_carrier_mod.Carrier = null,
    discovery_state: std.atomic.Value(DiscoveryState) = .init(.idle),
    discovery_cancel_requested: std.atomic.Value(bool) = .init(false),
    discovery_thread: ?std.Thread = null,
    process_exiting: std.atomic.Value(bool) = .init(false),
    fn legacyInputs(self: *McpRuntime) legacy_elicitation_runtime.Coordination {
        return .{ .catalog_mutex = &self.catalog_mutex, .completions = &self.completions };
    }
    fn toolOperations(self: *McpRuntime) tool_operations.Operations {
        return .{ .lifecycle = self.lifecycle(), .generation = self.generation, .completions = &self.completions };
    }
    fn featureCatalogs(self: *McpRuntime) feature_catalog_runtime.Operations {
        return .{ .transport = self.featureTransport(), .lifecycle = self.lifecycle() };
    }
    fn featureTransport(self: *McpRuntime) feature_transport.Operations {
        return .{ .alloc = self.alloc, .generation = self.generation, .catalog_mutex = &self.catalog_mutex, .completions = &self.completions };
    }
    fn catalogRefresh(self: *McpRuntime) catalog_refresh.Context {
        return .{ .lifecycle = self.lifecycle(), .generation = self.generation };
    }
    fn lifecycle(self: *McpRuntime) server_lifecycle.Operations {
        return .{
            .alloc = self.alloc,
            .catalog_mutex = &self.catalog_mutex,
            .tool_aliases = &self.tool_aliases,
            .tool_registry = self.tool_registry,
        };
    }
    pub fn init(alloc: Allocator) McpRuntime {
        return .{ .alloc = alloc, .completions = .init(alloc), .tool_aliases = .init(alloc), .generation = allocateGeneration() };
    }
    pub fn initWithElicitation(
        alloc: Allocator,
        capabilities: elicitation.Capabilities,
    ) McpRuntime {
        return .{
            .alloc = alloc,
            .generation = allocateGeneration(),
            .completions = .init(alloc),
            .tool_aliases = .init(alloc),
            .legacy_elicitation_capabilities = capabilities,
        };
    }
    pub fn deinit(self: *McpRuntime) void {
        self.deinitWithMode(.immediate);
    }
    pub fn deinitForProcessExit(self: *McpRuntime) void {
        self.deinitWithMode(.process_exit);
    }
    fn deinitWithMode(self: *McpRuntime, shutdown_mode: ServerShutdownMode) void {
        self.discovery_cancel_requested.store(true, .seq_cst);
        if (self.discovery_thread) |thread| {
            self.discovery_thread = null;
            thread.join();
        }
        for (self.servers.items) |server| self.destroyServer(server, shutdown_mode);
        self.servers.deinit(self.alloc);
        for (self.workspace_diagnostics.items) |*diagnostic| {
            diagnostic.deinit(self.alloc);
        }
        self.workspace_diagnostics.deinit(self.alloc);
        self.completions.deinit();
        self.tool_aliases.deinit();
    }
    const ServerShutdownMode = enum { graceful, immediate, process_exit };
    pub fn prepareForProcessExit(self: *McpRuntime) void {
        self.process_exiting.store(true, .release);
    }
    fn retiredServerShutdownMode(self: *const McpRuntime) ServerShutdownMode {
        return if (self.process_exiting.load(.acquire)) .process_exit else .graceful;
    }
    fn stopRetiredServer(self: *McpRuntime, server: *McpServer, shutdown_mode: ServerShutdownMode) void {
        server.lifetime.retire();
        server.connection_lock.lockSharedUncancelable(io_mod.getIo());
        server.catalog_commit_lock.lockUncancelable(io_mod.getIo());
        server.signalToolSubscriptionStop();
        server.catalog_commit_lock.unlock(io_mod.getIo());
        server.connection_lock.unlockShared(io_mod.getIo());
        server.lifetime.wait(io_mod.getIo());
        server.subscription_lifecycle_lock.lockUncancelable(io_mod.getIo());
        server.connection_lock.lockUncancelable(io_mod.getIo());
        server.catalog_commit_lock.lockUncancelable(io_mod.getIo());
        self.catalog_mutex.lockUncancelable(io_mod.getIo());
        var detached = server_connection.detachPublishedConnection(server);
        self.catalog_mutex.unlock(io_mod.getIo());
        server.catalog_commit_lock.unlock(io_mod.getIo());
        switch (shutdown_mode) {
            .graceful => detached.deinitGracefully(self.alloc),
            .immediate => detached.deinitImmediate(self.alloc),
            .process_exit => detached.deinitForProcessExit(self.alloc),
        }
        server.connection_lock.unlock(io_mod.getIo());
        server.subscription_lifecycle_lock.unlock(io_mod.getIo());
    }
    fn destroyServer(self: *McpRuntime, server: *McpServer, shutdown_mode: ServerShutdownMode) void {
        self.stopRetiredServer(server, shutdown_mode);
        server.deinit(self.alloc);
        self.alloc.destroy(server);
    }
    fn releaseServersFiltered(self: *McpRuntime, servers: []const *McpServer, released: ?[]const bool) void {
        for (servers, 0..) |server, index| {
            if (released) |flags| if (flags[index]) continue;
            server.lifetime.release(io_mod.getIo());
        }
        self.alloc.free(servers);
    }
    fn stopNewServers(self: *McpRuntime, servers: []const *McpServer) void {
        for (servers) |server| {
            server.lifetime.retire();
            self.stopRetiredServer(server, self.retiredServerShutdownMode());
        }
    }
    fn restorePreStoppedServers(self: *McpRuntime, servers: []const *McpServer) void {
        for (servers) |server| {
            if (self.retiring.load(.acquire)) return;
            server.lifetime.reactivate(io_mod.getIo());
            if (!server.config.enabled) {
                server.state.store(.disabled, .release);
                continue;
            }
            const control = (ConnectionControl{
                .deadline = startupDeadline(std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake), server.config.startup_timeout_ms, null),
                .cancel_flag = null,
                .lifecycle_cancel_flag = server.cancellation(),
            }).withStartupSpan(std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake), server.config.startup_timeout_ms);
            server.connection_lock.lockUncancelable(io_mod.getIo());
            server.startup_state.store(.loading, .release);
            server_transport.start(
                self.alloc,
                self.tool_registry,
                server,
                &self.tool_aliases,
                control,
            ) catch |err| {
                debug_trace.logf(
                    "mcp",
                    "restoring previously active server failed server={s} err={s}",
                    .{ server.config.name, @errorName(err) },
                );
            };
            server.startup_state.store(.complete, .release);
            server.connection_lock.unlock(io_mod.getIo());
        }
    }
    pub fn legacyUrlCompletionRecorded(self: *McpRuntime, origin: tool_mcp_runtime.InputOrigin, id: []const u8) bool {
        return self.completions.legacyUrlCompletionRecorded(origin, id);
    }
    pub fn setMessageCarrier(self: *McpRuntime, carrier: ?message_carrier_mod.Carrier) void {
        self.message_carrier = carrier;
    }
    pub fn hasPendingHostChannelServers(self: *McpRuntime) bool {
        self.server_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.server_mutex.unlockShared(io_mod.getIo());
        for (self.servers.items) |server| {
            if (hostChannelPending(server)) return true;
        }
        return false;
    }
    fn hostChannelPending(server: *const McpServer) bool {
        if (server.config.acp_server_id == null or !server.config.enabled) return false;
        return server.startup_state.load(.acquire) != .complete or
            server.state.load(.acquire) == .disconnected;
    }
    pub fn connectHostChannelServers(self: *McpRuntime, tool_registry: tool_dispatch.Registry, cancel: *std.atomic.Value(bool)) !void {
        const server_handles = try self.acquireServers();
        defer self.releaseServers(server_handles);
        if (self.retiring.load(.acquire)) return error.McpRuntimeRetired;
        for (server_handles) |server| {
            if (!hostChannelPending(server)) continue;
            _ = server.startup_state.cmpxchgStrong(.complete, .idle, .acq_rel, .acquire);
        }
        self.connectAllControlled(tool_registry, cancel, null, .acp_host_channel);
        for (server_handles) |server| try self.waitForServerStartup(server, cancel);
    }
    pub fn setLegacyUrlCompletionSink(
        self: *McpRuntime,
        sink: ?tool_mcp_runtime.LegacyUrlCompletionSink,
    ) void {
        if (sink != null and self.completions.runtime_generation == 0) {
            self.completions.runtime_generation = allocateGeneration();
            std.debug.assert(self.completions.runtime_generation != 0);
        }
        self.completions.sink = sink;
    }
    pub fn acquireUse(self: *McpRuntime) bool {
        self.lifecycle_mutex.lockUncancelable(io_mod.getIo());
        if (self.retiring.load(.acquire)) {
            self.lifecycle_mutex.unlock(io_mod.getIo());
            return false;
        }
        self.active_users += 1;
        const active_users = self.active_users;
        self.lifecycle_mutex.unlock(io_mod.getIo());
        debug_trace.logf("mcp", "runtime lease acquired active_users={d}", .{active_users});
        return true;
    }
    pub fn releaseUse(self: *McpRuntime) void {
        self.lifecycle_mutex.lockUncancelable(io_mod.getIo());
        std.debug.assert(self.active_users > 0);
        self.active_users -= 1;
        if (self.active_users == 0) self.lifecycle_cond.broadcast(io_mod.getIo());
        const active_users = self.active_users;
        self.lifecycle_mutex.unlock(io_mod.getIo());
        debug_trace.logf("mcp", "runtime lease released active_users={d}", .{active_users});
    }
    pub fn retireAndWait(self: *McpRuntime) void {
        self.retiring.store(true, .release);
        self.server_mutex.lockSharedUncancelable(io_mod.getIo());
        for (self.servers.items) |server| server.lifetime.retire();
        for (self.pending_servers) |server| server.lifetime.retire();
        self.server_mutex.unlockShared(io_mod.getIo());
        self.discovery_cancel_requested.store(true, .release);
        self.completions.legacy_url_waiter_mutex.lockUncancelable(io_mod.getIo());
        self.completions.cancelAllLegacyUrlWaitersLocked();
        self.completions.legacy_url_waiter_mutex.unlock(io_mod.getIo());
        for (self.servers.items) |server| {
            server.connection_lock.lockSharedUncancelable(io_mod.getIo());
            server.catalog_commit_lock.lockUncancelable(io_mod.getIo());
            server.signalToolSubscriptionStop();
            server.catalog_commit_lock.unlock(io_mod.getIo());
            server.connection_lock.unlockShared(io_mod.getIo());
        }
        self.lifecycle_mutex.lockUncancelable(io_mod.getIo());
        const active_users = self.active_users;
        self.lifecycle_mutex.unlock(io_mod.getIo());
        debug_trace.logf("mcp", "runtime retirement signalled active_users={d}", .{active_users});
        self.lifecycle_mutex.lockUncancelable(io_mod.getIo());
        defer self.lifecycle_mutex.unlock(io_mod.getIo());
        while (self.active_users > 0) {
            self.lifecycle_cond.waitUncancelable(io_mod.getIo(), &self.lifecycle_mutex);
        }
    }
    fn registerCurrentLegacyUrlWaiter(self: *McpRuntime, waiter: *LegacyUrlWaiter) !void {
        if (self.retiring.load(.acquire)) return error.Cancelled;
        const server = self.acquireServer(waiter.binding.server_name) orelse return error.Cancelled;
        defer server.lifetime.release(io_mod.getIo());
        return self.legacyInputs().registerWaiter(server, waiter);
    }
    fn beginLegacyUrlCompletionWindow(
        self: *McpRuntime,
        source: tool_subscription.NotificationSource,
        runtime_generation: u64,
    ) !u64 {
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.catalog_mutex.unlockShared(io_mod.getIo());
        self.completions.legacy_url_waiter_mutex.lockUncancelable(io_mod.getIo());
        defer self.completions.legacy_url_waiter_mutex.unlock(io_mod.getIo());
        if (!self.legacyCompletionSourceCurrentLocked(
            source.server_name,
            runtime_generation,
            source.connection_generation,
            source.client_generation,
            source.auth_generation,
        )) return error.Cancelled;
        return self.completions.beginWindowLocked(source, runtime_generation);
    }
    fn registerLegacyUrlCompletionCandidates(
        self: *McpRuntime,
        source: tool_subscription.NotificationSource,
        runtime_generation: u64,
        window_generation: ?u64,
        ids: []const []const u8,
    ) !void {
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.catalog_mutex.unlockShared(io_mod.getIo());
        self.completions.legacy_url_waiter_mutex.lockUncancelable(io_mod.getIo());
        defer self.completions.legacy_url_waiter_mutex.unlock(io_mod.getIo());
        const source_state = self.legacyCompletionSourceStateLocked(
            source.server_name,
            runtime_generation,
            source.connection_generation,
            source.client_generation,
            source.auth_generation,
        );
        return self.completions.registerCandidatesLocked(source, runtime_generation, window_generation, ids, source_state, operation_control.awakeMillis(io_mod.getIo()));
    }
    fn legacyCompletionSourceCurrentLocked(
        self: *McpRuntime,
        server_name: []const u8,
        runtime_generation: u64,
        connection_generation: u64,
        client_generation: u64,
        auth_generation: u64,
    ) bool {
        return self.legacyCompletionSourceStateLocked(
            server_name,
            runtime_generation,
            connection_generation,
            client_generation,
            auth_generation,
        ) == .current;
    }
    const LegacyCompletionSourceState = legacy_url_completion.SourceState;
    fn legacyCompletionSourceStateLocked(
        self: *McpRuntime,
        server_name: []const u8,
        runtime_generation: u64,
        connection_generation: u64,
        client_generation: u64,
        auth_generation: u64,
    ) LegacyCompletionSourceState {
        if (self.retiring.load(.acquire) or self.completions.runtime_generation != runtime_generation) return .stale;
        const server = self.findServer(server_name) orelse return .stale;
        return server.legacySourceState(connection_generation, client_generation, auth_generation);
    }
    fn replayLogoutFencedLegacyUrlCompletions(
        self: *McpRuntime,
        server_name: []const u8,
    ) void {
        while (true) switch (self.replayLogoutFencedLegacyUrlCompletionStep(server_name)) {
            .done => return,
            .progressed => {},
            .publication => |publication| {
                publication.sink.publish(publication.sink.context, publication.id);
            },
        };
    }
    fn replayLogoutFencedLegacyUrlCompletionStep(
        self: *McpRuntime,
        server_name: []const u8,
    ) LegacyUrlCompletionReplayStep {
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.catalog_mutex.unlockShared(io_mod.getIo());
        self.completions.legacy_url_waiter_mutex.lockUncancelable(io_mod.getIo());
        defer self.completions.legacy_url_waiter_mutex.unlock(io_mod.getIo());
        for (self.completions.legacy_url_completion_candidates.items) |*candidate| {
            if (candidate.status != .logout_fenced or
                !std.mem.eql(u8, candidate.server_name, server_name) or
                !self.legacyCompletionSourceCurrentLocked(
                    candidate.server_name,
                    candidate.runtime_generation,
                    candidate.connection_generation,
                    candidate.client_generation,
                    candidate.auth_generation,
                ))
            {
                continue;
            }
            const completion = LegacyUrlWireCompletionIdentity{
                .server_name = candidate.server_name,
                .elicitation_id = candidate.elicitation_id,
                .runtime_generation = candidate.runtime_generation,
                .connection_generation = candidate.connection_generation,
                .client_generation = candidate.client_generation,
                .auth_generation = candidate.auth_generation,
            };
            const recorded = self.completions.recordLegacyUrlCompletionFromWireLocked(completion);
            if (recorded) candidate.status = .handled;
            const sink = self.completions.sink orelse {
                if (recorded) return .progressed;
                continue;
            };
            switch (sink.consume(sink.context, .{
                .server_name = completion.server_name,
                .elicitation_id = completion.elicitation_id,
                .runtime_generation = completion.runtime_generation,
                .connection_generation = completion.connection_generation,
                .client_generation = completion.client_generation,
                .auth_generation = completion.auth_generation,
            })) {
                .missing => if (recorded) return .progressed,
                .consumed => |maybe_id| {
                    if (!recorded) candidate.status = .handled;
                    if (maybe_id) |id| {
                        return .{ .publication = .{ .sink = sink, .id = id } };
                    }
                    return .progressed;
                },
            }
        }
        return .done;
    }
    pub fn reconcileLegacyUrlCompletion(
        self: *McpRuntime,
        origin: tool_mcp_runtime.InputOrigin,
        elicitation_id: []const u8,
        sink: tool_mcp_runtime.LegacyUrlCompletionSink,
    ) void {
        const publication = publication: {
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            defer self.catalog_mutex.unlockShared(io_mod.getIo());
            self.completions.legacy_url_waiter_mutex.lockUncancelable(io_mod.getIo());
            defer self.completions.legacy_url_waiter_mutex.unlock(io_mod.getIo());
            if (!self.legacyCompletionSourceCurrentLocked(
                origin.server_name,
                origin.runtime_generation,
                origin.connection_generation,
                origin.client_generation,
                origin.auth_generation,
            )) break :publication null;
            if (!self.completions.legacyUrlCompletionRecordedLocked(origin, elicitation_id) and
                !self.completions.earlyLegacyUrlCompletionRecordedLocked(origin, elicitation_id))
            {
                break :publication null;
            }
            const consumed = sink.consume(sink.context, .{
                .server_name = origin.server_name,
                .elicitation_id = elicitation_id,
                .runtime_generation = origin.runtime_generation,
                .connection_generation = origin.connection_generation,
                .client_generation = origin.client_generation,
                .auth_generation = origin.auth_generation,
            });
            break :publication switch (consumed) {
                .missing => null,
                .consumed => |id| consumed: {
                    self.completions.markLegacyUrlCompletionHandledLocked(origin, elicitation_id);
                    break :consumed id;
                },
            };
        };
        if (publication) |id| sink.publish(sink.context, id);
    }
    pub fn acceptLegacyUrlCompletion(
        self: *McpRuntime,
        origin: tool_mcp_runtime.InputOrigin,
        acp_id: []const u8,
        sink: tool_mcp_runtime.LegacyUrlCompletionSink,
    ) ?tool_mcp_runtime.LegacyUrlAcceptStatus {
        const accepted = accepted: {
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            defer self.catalog_mutex.unlockShared(io_mod.getIo());
            self.completions.legacy_url_waiter_mutex.lockUncancelable(io_mod.getIo());
            defer self.completions.legacy_url_waiter_mutex.unlock(io_mod.getIo());
            if (!self.legacyCompletionSourceCurrentLocked(
                origin.server_name,
                origin.runtime_generation,
                origin.connection_generation,
                origin.client_generation,
                origin.auth_generation,
            )) break :accepted tool_mcp_runtime.LegacyUrlAcceptTransition.missing;
            const server = self.findServer(origin.server_name) orelse
                break :accepted tool_mcp_runtime.LegacyUrlAcceptTransition.missing;
            if (server.catalog_generation != origin.catalog_generation) {
                break :accepted tool_mcp_runtime.LegacyUrlAcceptTransition.missing;
            }
            break :accepted sink.accept(sink.context, origin, acp_id);
        };
        return switch (accepted) {
            .missing => null,
            .awaiting_completion => .awaiting_completion,
            .completed => |id| completed: {
                sink.publish(sink.context, id);
                break :completed .completed;
            },
        };
    }
    pub fn addServer(
        self: *McpRuntime,
        config: McpServerConfig,
    ) (Allocator.Error || error{ McpConfigScopeMismatch, McpConfigAdmissionMismatch, McpRuntimeAlreadyStarted })!void {
        if (self.discovery_state.load(.acquire) != .idle) return error.McpRuntimeAlreadyStarted;
        if (!mcp_contract.sourceAllowsScope(config.source, config.scope)) {
            return error.McpConfigScopeMismatch;
        }
        if (!mcp_contract.sourceAllowsWorkspaceAdmission(
            config.source,
            config.workspace_admission,
        )) {
            return error.McpConfigAdmissionMismatch;
        }
        try self.appendOwnedServer(.{ .config = config });
        if (self.servers.items.len > 0) {
            server_auth.validateConfiguredEnvironmentHeaders(self.alloc, self.servers.items[self.servers.items.len - 1]) catch {};
        }
    }
    fn appendOwnedServer(self: *McpRuntime, value: McpServer) Allocator.Error!void {
        const server = try self.alloc.create(McpServer);
        errdefer self.alloc.destroy(server);
        server.* = value;
        self.bindServer(server);
        if (server.authority_id.load(.acquire) == 0) server.authority_id.store(allocateGeneration(), .release);
        try self.servers.append(self.alloc, server);
    }
    fn bindServer(self: *McpRuntime, server: *McpServer) void {
        server.owner_alloc = self.alloc;
        server.session_generation = self.generation;
        server.elicitation_capabilities = self.legacy_elicitation_capabilities;
        server.message_carrier = self.message_carrier;
        server.completion_state = &self.completions;
        server.legacy_notifications = .{ .context = self, .callback = handleLegacyCompletionNotification };
    }
    pub fn reconcile(
        self: *McpRuntime,
        candidate: ?*McpRuntime,
        cancel: *std.atomic.Value(bool),
        retain_on_required_failure: bool,
    ) !?[]u8 {
        self.reload_mutex.lockUncancelable(io_mod.getIo());
        defer self.reload_mutex.unlock(io_mod.getIo());
        if (cancel.load(.acquire) or self.retiring.load(.acquire)) return error.Cancelled;
        const current = try self.acquireServers();
        var released_early: ?[]bool = null;
        defer if (released_early) |flags| self.alloc.free(flags);
        var current_retained = true;
        defer if (current_retained) self.releaseServersFiltered(current, released_early);
        const configured = if (candidate) |next| next.servers.items else &.{};
        var authority_reduced = false;
        for (current) |server| {
            if (server.config.source != .workspace or server.config.workspace_admission != .approved) continue;
            const retained = for (configured) |next| {
                if (next.config.source == .workspace and next.config.enabled and
                    next.config.workspace_admission == .approved and
                    std.mem.eql(u8, next.config.name, server.config.name)) break true;
            } else false;
            if (!retained) {
                server.lifetime.retire();
                authority_reduced = true;
            }
        }
        var desired: std.ArrayList(*McpServer) = .empty;
        defer desired.deinit(self.alloc);
        var work: std.ArrayList(*McpServer) = .empty;
        defer work.deinit(self.alloc);
        try desired.ensureTotalCapacity(self.alloc, configured.len);
        try work.ensureTotalCapacity(self.alloc, configured.len);
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        for (configured) |next| {
            const reused = for (current) |existing| {
                if (!project_config.sameServerConfig(existing.config, next.config)) continue;
                if (!existing.isPublished() or existing.state.load(.acquire) != .ready) continue;
                if (existing.dispatcher) |dispatcher| if (!dispatcher.isRunning()) continue;
                break existing;
            } else null;
            if (reused) |server| {
                desired.appendAssumeCapacity(server);
            } else {
                self.bindServer(next);
                desired.appendAssumeCapacity(next);
                switch (startup_admission.decide(next.config.enabled, next.config.required, next.config.workspace_admission, .all)) {
                    .connect => {
                        next.startup_state.store(.loading, .release);
                        work.appendAssumeCapacity(next);
                    },
                    .disabled => next.state.store(.disabled, .release),
                    .deferred => {},
                }
            }
        }
        self.catalog_mutex.unlockShared(io_mod.getIo());
        var pre_stopped: std.ArrayList(*McpServer) = .empty;
        defer pre_stopped.deinit(self.alloc);
        var work_started = false;
        var restore_on_failure = true;
        defer if (restore_on_failure) {
            if (work_started) self.stopNewServers(work.items);
            self.restorePreStoppedServers(pre_stopped.items);
        };
        if (released_early == null) {
            released_early = try self.alloc.alloc(bool, current.len);
            @memset(released_early.?, false);
        }
        for (current, 0..) |server, index| {
            if (std.mem.findScalar(*McpServer, desired.items, server) != null) continue;
            if (server.lifetime.retiring.load(.acquire)) continue;
            if (server.dispatcher == null and server.legacy_http == null and
                server.legacy_sse == null and server.state.load(.acquire) != .ready) continue;
            try pre_stopped.append(self.alloc, server);
            server.lifetime.retire();
            server.lifetime.release(io_mod.getIo());
            released_early.?[index] = true;
            self.stopRetiredServer(server, self.retiredServerShutdownMode());
        }
        for (current) |server| {
            if (std.mem.findScalar(*McpServer, desired.items, server) == null) server.reload_pending.store(true, .release);
        }
        var reload_marks_active = true;
        defer if (reload_marks_active) {
            for (current) |server| server.reload_pending.store(false, .release);
        };
        self.server_mutex.lockUncancelable(io_mod.getIo());
        self.pending_servers = work.items;
        if (self.retiring.load(.acquire)) for (work.items) |server| server.lifetime.retire();
        self.server_mutex.unlock(io_mod.getIo());
        defer {
            self.server_mutex.lockUncancelable(io_mod.getIo());
            self.pending_servers = &.{};
            self.server_mutex.unlock(io_mod.getIo());
        }
        var batch = DiscoveryBatch{
            .runtime = self,
            .servers = work.items,
            .used_tool_names = &self.tool_aliases,
            .cancel_requested = cancel,
            .server_timeout = null,
            .phase = .all,
        };
        batch.runAndJoin();
        work_started = true;
        if (cancel.load(.acquire) or self.retiring.load(.acquire)) return error.Cancelled;
        if (retain_on_required_failure and !authority_reduced) {
            for (desired.items) |server| {
                if (!server.config.required) continue;
                server.status_lock.lockUncancelable(io_mod.getIo());
                defer server.status_lock.unlock(io_mod.getIo());
                if (server.state.load(.acquire) != .ready) {
                    const safe_name = try terminalSafeOwned(self.alloc, server.config.name, 256);
                    defer self.alloc.free(safe_name);
                    const failure = try healthFailureForState(self.alloc, true, switch (server.state.load(.acquire)) {
                        .disconnected => .disconnected,
                        .disabled => .disabled,
                        .ready => .ready,
                        .failed => .failed,
                    }, serverAuthenticationState(server), server.config.name, server.last_error);
                    defer if (failure) |message| self.alloc.free(message);
                    return try std.fmt.allocPrint(self.alloc, "Required MCP server '{s}' failed to start: {s}", .{ safe_name, failure orelse "Check the trusted profile configuration and retry." });
                }
            }
        }
        self.catalog_mutex.lockUncancelable(io_mod.getIo());
        self.server_mutex.lockUncancelable(io_mod.getIo());
        if (cancel.load(.acquire) or self.retiring.load(.acquire)) {
            self.server_mutex.unlock(io_mod.getIo());
            self.catalog_mutex.unlock(io_mod.getIo());
            return error.Cancelled;
        }
        var previous = self.servers;
        self.servers = desired;
        desired = .empty;
        for (previous.items) |server| {
            if (std.mem.findScalar(*McpServer, self.servers.items, server) == null) server.lifetime.retire();
        }
        if (candidate) |next| {
            var index: usize = 0;
            while (index < next.servers.items.len) {
                if (std.mem.findScalar(*McpServer, self.servers.items, next.servers.items[index]) != null) {
                    _ = next.servers.swapRemove(index);
                } else index += 1;
            }
            std.mem.swap(std.ArrayList(project_config.WorkspaceDiagnostic), &self.workspace_diagnostics, &next.workspace_diagnostics);
        } else {
            for (self.workspace_diagnostics.items) |*diagnostic| diagnostic.deinit(self.alloc);
            self.workspace_diagnostics.clearRetainingCapacity();
        }
        self.pending_servers = &.{};
        self.discovery_state.store(.complete, .release);
        self.server_mutex.unlock(io_mod.getIo());
        self.catalog_mutex.unlock(io_mod.getIo());
        for (current) |server| server.reload_pending.store(false, .release);
        reload_marks_active = false;
        self.releaseServersFiltered(current, released_early);
        current_retained = false;
        for (previous.items) |server| {
            if (std.mem.findScalar(*McpServer, self.servers.items, server) == null) self.destroyServer(server, self.retiredServerShutdownMode());
        }
        previous.deinit(self.alloc);
        restore_on_failure = false;
        return null;
    }
    pub fn revokeWorkspaceExceptNames(self: *McpRuntime, names: []const []const u8) bool {
        self.server_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.server_mutex.unlockShared(io_mod.getIo());
        var reduced = false;
        for (self.servers.items) |server| {
            if (server.config.source != .workspace or server.config.workspace_admission != .approved or
                server.lifetime.retiring.load(.acquire)) continue;
            const retained = for (names) |name| {
                if (std.mem.eql(u8, name, server.config.name)) break true;
            } else false;
            if (!retained) {
                server.lifetime.retire();
                reduced = true;
            }
        }
        return reduced;
    }
    pub fn drainRetiredServers(self: *McpRuntime) Allocator.Error!void {
        self.reload_mutex.lockUncancelable(io_mod.getIo());
        defer self.reload_mutex.unlock(io_mod.getIo());
        var retired: std.ArrayList(*McpServer) = .empty;
        defer retired.deinit(self.alloc);
        self.catalog_mutex.lockUncancelable(io_mod.getIo());
        self.server_mutex.lockUncancelable(io_mod.getIo());
        retired.ensureTotalCapacity(self.alloc, self.servers.items.len) catch |err| {
            self.server_mutex.unlock(io_mod.getIo());
            self.catalog_mutex.unlock(io_mod.getIo());
            return err;
        };
        var index: usize = 0;
        while (index < self.servers.items.len) {
            if (self.servers.items[index].lifetime.retiring.load(.acquire)) {
                retired.appendAssumeCapacity(self.servers.orderedRemove(index));
            } else index += 1;
        }
        self.server_mutex.unlock(io_mod.getIo());
        self.catalog_mutex.unlock(io_mod.getIo());
        for (retired.items) |server| self.destroyServer(server, self.retiredServerShutdownMode());
    }
    pub fn workspaceAuthorityReducedAgainstConfigs(
        self: *const McpRuntime,
        next: []const McpServerConfig,
        phase: startup_admission.Phase,
    ) bool {
        const table_lock = &@constCast(self).server_mutex;
        table_lock.lockSharedUncancelable(io_mod.getIo());
        defer table_lock.unlockShared(io_mod.getIo());
        for (self.servers.items) |current| {
            if (!project_config.configRetainsWorkspaceAuthority(
                current.config,
                next,
                phase,
            )) return true;
        }
        return false;
    }
    pub fn pendingWorkspaceNames(
        self: *const McpRuntime,
        alloc: Allocator,
    ) ![][]u8 {
        const table_lock = &@constCast(self).server_mutex;
        table_lock.lockSharedUncancelable(io_mod.getIo());
        defer table_lock.unlockShared(io_mod.getIo());
        var names: std.ArrayList([]u8) = .empty;
        errdefer {
            for (names.items) |name| alloc.free(name);
            names.deinit(alloc);
        }
        for (self.servers.items) |server| {
            if (!server.config.enabled or
                server.config.source != .workspace or
                server.config.workspace_admission != .pending) continue;
            const owned_name = try terminalSafeOwned(alloc, server.config.name, 256);
            errdefer mem_utils.free(alloc, owned_name);
            try names.append(alloc, owned_name);
        }
        return names.toOwnedSlice(alloc);
    }
    pub fn firstPendingWorkspaceName(
        self: *const McpRuntime,
        alloc: Allocator,
    ) !?[]u8 {
        const table_lock = &@constCast(self).server_mutex;
        table_lock.lockSharedUncancelable(io_mod.getIo());
        defer table_lock.unlockShared(io_mod.getIo());
        for (self.servers.items) |server| {
            if (!server.config.enabled or
                server.config.source != .workspace or
                server.config.workspace_admission != .pending) continue;
            return @as(?[]u8, try alloc.dupe(u8, server.config.name));
        }
        return null;
    }
    pub fn hasPendingWorkspace(self: *const McpRuntime) bool {
        const table_lock = &@constCast(self).server_mutex;
        table_lock.lockSharedUncancelable(io_mod.getIo());
        defer table_lock.unlockShared(io_mod.getIo());
        for (self.servers.items) |server| {
            if (server.config.enabled and
                server.config.source == .workspace and
                server.config.workspace_admission == .pending) return true;
        }
        return false;
    }
    pub fn takeWorkspaceDiagnostics(
        self: *McpRuntime,
        diagnostics: *std.ArrayList(project_config.WorkspaceDiagnostic),
    ) !void {
        try self.workspace_diagnostics.ensureUnusedCapacity(
            self.alloc,
            diagnostics.items.len,
        );
        self.workspace_diagnostics.appendSliceAssumeCapacity(diagnostics.items);
        diagnostics.clearRetainingCapacity();
    }
    pub fn waitForDiscovery(
        self: *McpRuntime,
        cancel_flag: ?*std.atomic.Value(bool),
    ) !void {
        while (self.isDiscovering()) {
            if (cancel_flag) |flag| {
                if (flag.load(.acquire)) return error.Cancelled;
            }
            if (self.retiring.load(.acquire)) return error.McpRuntimeUnavailable;
            try io_mod.getIo().sleep(.fromMilliseconds(5), .awake);
        }
    }
    pub fn waitForRequiredDiscovery(self: *McpRuntime, cancel_flag: ?*std.atomic.Value(bool)) !void {
        while (self.isDiscovering()) {
            if (cancel_flag) |flag| if (flag.load(.acquire)) return error.Cancelled;
            if (self.retiring.load(.acquire)) return error.McpRuntimeUnavailable;
            self.server_mutex.lockSharedUncancelable(io_mod.getIo());
            const pending = for (self.servers.items) |server| {
                if (!server.config.required) continue;
                if (startup_admission.decide(server.config.enabled, true, server.config.workspace_admission, .all) != .connect) continue;
                if (server.startup_state.load(.acquire) != .complete) break true;
            } else false;
            self.server_mutex.unlockShared(io_mod.getIo());
            if (!pending) return;
            try io_mod.getIo().sleep(.fromMilliseconds(5), .awake);
        }
    }
    pub fn snapshotHealth(
        self: *McpRuntime,
        alloc: Allocator,
        captured_at_ms: u64,
    ) !health.Snapshot {
        const server_handles = try self.acquireServers();
        defer self.releaseServers(server_handles);
        const items = try alloc.alloc(health.ServerSnapshot, server_handles.len);
        var initialized: usize = 0;
        errdefer {
            for (items[0..initialized]) |*item| item.deinit(alloc);
            alloc.free(items);
        }
        const discovery_state = self.discovery_state.load(.seq_cst);
        for (server_handles, 0..) |server, index| {
            if (!server.isPublished() or discovery_state == .idle or
                (discovery_state == .loading and server.startup_state.load(.acquire) == .idle))
            {
                items[index] = try snapshotServerHealthBeforeDiscoveryPublication(
                    alloc,
                    self.generation,
                    server,
                    discovery_state == .loading,
                );
                initialized += 1;
                continue;
            }
            if (!server.connection_lock.tryLockShared(io_mod.getIo())) {
                items[index] = try snapshotServerHealthBeforeDiscoveryPublication(alloc, self.generation, server, true);
                initialized += 1;
                continue;
            }
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            if (!server.isPublished()) {
                self.catalog_mutex.unlockShared(io_mod.getIo());
                server.connection_lock.unlockShared(io_mod.getIo());
                items[index] = try snapshotServerHealthBeforeDiscoveryPublication(alloc, self.generation, server, true);
                initialized += 1;
                continue;
            }
            server.status_lock.lockUncancelable(io_mod.getIo());
            items[index] = snapshotServerHealth(
                alloc,
                self.generation,
                server,
                operation_control.monotonicMillis(io_mod.getIo()),
            ) catch |err| {
                server.status_lock.unlock(io_mod.getIo());
                self.catalog_mutex.unlockShared(io_mod.getIo());
                server.connection_lock.unlockShared(io_mod.getIo());
                return err;
            };
            server.status_lock.unlock(io_mod.getIo());
            self.catalog_mutex.unlockShared(io_mod.getIo());
            server.connection_lock.unlockShared(io_mod.getIo());
            initialized += 1;
        }
        self.server_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.server_mutex.unlockShared(io_mod.getIo());
        const configuration_issues = try alloc.alloc(
            health.ConfigurationIssue,
            self.workspace_diagnostics.items.len,
        );
        var issues_initialized: usize = 0;
        errdefer {
            for (configuration_issues[0..issues_initialized]) |*issue| issue.deinit(alloc);
            alloc.free(configuration_issues);
        }
        for (self.workspace_diagnostics.items, 0..) |diagnostic, index| {
            configuration_issues[index] = .{
                .message = try project_config.renderWorkspaceDiagnostic(
                    alloc,
                    diagnostic,
                ),
            };
            issues_initialized += 1;
        }
        return .{
            .captured_at_ms = captured_at_ms,
            .servers = items,
            .configuration_issues = configuration_issues,
        };
    }
    pub fn snapshotModelCatalog(
        self: *McpRuntime,
        alloc: Allocator,
        permission_rules: types.PermissionRuleSet,
        include_ask_deferred: bool,
    ) !model_catalog.Snapshot {
        const server_handles = try self.acquireServers();
        defer self.releaseServers(server_handles);
        const servers = try alloc.alloc(model_catalog.ServerSummary, server_handles.len);
        var initialized: usize = 0;
        errdefer {
            for (servers[0..initialized]) |server| alloc.free(server.name);
            alloc.free(servers);
        }
        const discovery_state = self.discovery_state.load(.acquire);
        for (server_handles, 0..) |server, index| {
            if (!server.isPublished() or discovery_state == .idle or
                (discovery_state == .loading and server.startup_state.load(.acquire) == .idle))
            {
                const connection: health.ConnectionState = if (!server.config.enabled)
                    .disabled
                else if (discovery_state == .loading)
                    .connecting
                else
                    .disconnected;
                servers[index] = .{
                    .name = try alloc.dupe(u8, server.config.name),
                    .availability = model_catalog.classifyAvailability(
                        connection,
                        configuredAuthenticationState(server),
                        false,
                    ),
                };
                initialized += 1;
                continue;
            }
            if (!server.connection_lock.tryLockShared(io_mod.getIo())) {
                servers[index] = .{ .name = try alloc.dupe(u8, server.config.name), .availability = .discovering };
                initialized += 1;
                continue;
            }
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            if (!server.isPublished()) {
                self.catalog_mutex.unlockShared(io_mod.getIo());
                server.connection_lock.unlockShared(io_mod.getIo());
                servers[index] = .{ .name = try alloc.dupe(u8, server.config.name), .availability = .discovering };
                initialized += 1;
                continue;
            }
            server.status_lock.lockUncancelable(io_mod.getIo());
            servers[index] = snapshotServerModelSummary(
                alloc,
                server,
                permission_rules,
                include_ask_deferred and server.startup_state.load(.acquire) == .idle,
            ) catch |err| {
                server.status_lock.unlock(io_mod.getIo());
                self.catalog_mutex.unlockShared(io_mod.getIo());
                server.connection_lock.unlockShared(io_mod.getIo());
                return err;
            };
            server.status_lock.unlock(io_mod.getIo());
            self.catalog_mutex.unlockShared(io_mod.getIo());
            server.connection_lock.unlockShared(io_mod.getIo());
            initialized += 1;
        }
        return .{ .servers = servers };
    }
    pub fn hasRecordedFailure(self: *McpRuntime, name: []const u8) bool {
        const server = self.acquireServer(name) orelse return false;
        defer server.lifetime.release(io_mod.getIo());
        server.status_lock.lockUncancelable(io_mod.getIo());
        defer server.status_lock.unlock(io_mod.getIo());
        return server.state.load(.acquire) == .failed and server.last_error != null;
    }
    pub fn requiredStartupFailure(
        self: *McpRuntime,
        alloc: Allocator,
        captured_at_ms: u64,
    ) !?[]u8 {
        var snapshot = try self.snapshotHealth(alloc, captured_at_ms);
        defer snapshot.deinit(alloc);
        if (health.startupDecision(snapshot.servers) != .blocked) return null;
        for (snapshot.servers) |server| {
            if (!server.required or server.connection == .ready) continue;
            const message = try std.fmt.allocPrint(
                alloc,
                "Required MCP server '{s}' failed to start: {s}",
                .{
                    server.configured_name,
                    server.failure orelse "Check the trusted profile configuration and retry.",
                },
            );
            return message;
        }
        const fallback = try alloc.dupe(u8, "A required MCP server is unavailable.");
        return fallback;
    }
    pub fn startupDecision(
        self: *McpRuntime,
        alloc: Allocator,
        captured_at_ms: u64,
    ) !health.StartupDecision {
        var snapshot = try self.snapshotHealth(alloc, captured_at_ms);
        defer snapshot.deinit(alloc);
        return health.startupDecision(snapshot.servers);
    }
    pub const ServerDiagnostic = struct {
        name: []u8,
        command: []u8,
        state: health.ConnectionState,
        status: health.Status,
        tool_count: usize,
        last_error: ?[]u8,
        fn deinit(self: *ServerDiagnostic, alloc: Allocator) void {
            alloc.free(self.name);
            alloc.free(self.command);
            if (self.last_error) |value| alloc.free(value);
            self.* = undefined;
        }
    };
    pub const ServerDiagnostics = struct {
        items: []ServerDiagnostic,
        pub fn deinit(self: *ServerDiagnostics, alloc: Allocator) void {
            for (self.items) |*item| item.deinit(alloc);
            alloc.free(self.items);
            self.* = undefined;
        }
    };
    pub fn snapshotServerDiagnostics(self: *McpRuntime, alloc: Allocator) !ServerDiagnostics {
        var snapshot = try self.snapshotHealth(alloc, operation_control.monotonicMillis(io_mod.getIo()));
        defer snapshot.deinit(alloc);
        const items = try alloc.alloc(ServerDiagnostic, snapshot.servers.len);
        var initialized: usize = 0;
        errdefer {
            for (items[0..initialized]) |*item| item.deinit(alloc);
            alloc.free(items);
        }
        for (snapshot.servers, 0..) |observed, index| {
            const name = try alloc.dupe(u8, observed.identity());
            errdefer mem_utils.free(alloc, name);
            const server = self.acquireServer(observed.identity());
            defer if (server) |value| value.lifetime.release(io_mod.getIo());
            const command = try alloc.dupe(u8, if (server) |value| value.config.command orelse "" else "");
            errdefer mem_utils.free(alloc, command);
            items[index] = .{
                .name = name,
                .command = command,
                .state = observed.connection,
                .status = health.classify(observed.connection, observed.authentication, false),
                .tool_count = observed.counts.tools orelse 0,
                .last_error = if (observed.failure) |failure| try alloc.dupe(u8, failure) else null,
            };
            initialized += 1;
        }
        return .{ .items = items };
    }
    pub fn connectAll(self: *McpRuntime, tool_registry: tool_dispatch.Registry) void {
        self.tool_registry = tool_registry;
        self.discovery_cancel_requested.store(false, .seq_cst);
        self.connectAllCancellable(tool_registry, &self.discovery_cancel_requested);
    }
    pub fn connectAllForAcp(self: *McpRuntime, tool_registry: tool_dispatch.Registry) void {
        self.tool_registry = tool_registry;
        if (self.discovery_state.cmpxchgStrong(.idle, .loading, .seq_cst, .seq_cst) != null) return;
        self.discovery_cancel_requested.store(false, .seq_cst);
        self.connectAllControlled(
            tool_registry,
            &self.discovery_cancel_requested,
            null,
            .acp_startup,
        );
        self.discovery_state.store(.complete, .seq_cst);
    }
    pub fn connectAllCancellable(
        self: *McpRuntime,
        tool_registry: tool_dispatch.Registry,
        cancel_requested: *std.atomic.Value(bool),
    ) void {
        self.tool_registry = tool_registry;
        if (self.discovery_state.cmpxchgStrong(.idle, .loading, .seq_cst, .seq_cst) != null) return;
        self.connectAllControlled(tool_registry, cancel_requested, null, .all);
        self.discovery_state.store(.complete, .seq_cst);
    }
    pub fn connectRequiredForAsk(
        self: *McpRuntime,
        tool_registry: tool_dispatch.Registry,
        cancel: *std.atomic.Value(bool),
    ) void {
        self.tool_registry = tool_registry;
        if (self.discovery_state.cmpxchgStrong(.idle, .loading, .seq_cst, .seq_cst) != null) return;
        self.discovery_cancel_requested.store(false, .seq_cst);
        self.connectAllControlled(
            tool_registry,
            cancel,
            null,
            .ask_startup,
        );
        self.discovery_state.store(.complete, .seq_cst);
    }
    pub fn connectDeferredForAsk(self: *McpRuntime, tool_registry: tool_dispatch.Registry, cancel: *std.atomic.Value(bool)) !void {
        const server_handles = try self.acquireServers();
        defer self.releaseServers(server_handles);
        if (self.retiring.load(.acquire)) return error.McpRuntimeRetired;
        self.connectAllControlled(tool_registry, cancel, null, .ask_deferred);
        for (server_handles) |server| try self.waitForServerStartup(server, cancel);
    }
    fn waitForServerStartup(self: *McpRuntime, server: *const McpServer, cancel: *std.atomic.Value(bool)) !void {
        while (server.startup_state.load(.acquire) == .loading) {
            if (self.retiring.load(.acquire) or self.discovery_cancel_requested.load(.acquire) or cancel.load(.acquire)) return error.Cancelled;
            try io_mod.getIo().sleep(.fromMilliseconds(1), .awake);
        }
    }
    pub fn connectDeferredServerForAsk(self: *McpRuntime, tool_registry: tool_dispatch.Registry, name: []const u8, access: tool_mcp_runtime.Access, kind: enum { tools, features }, cancel: *std.atomic.Value(bool)) !void {
        var authority = try OperationAccessGuard.init(self.alloc, access, self.generation);
        defer authority.deinit();
        const target: access_policy.Target = if (kind == .tools) .{ .tool_server = name } else .{ .feature_server = name };
        try authority.authorize(target);
        const server = self.acquireServer(name) orelse return error.McpServerNotFound;
        defer server.lifetime.release(io_mod.getIo());
        if (startup_admission.decide(server.config.enabled, server.config.required, server.config.workspace_admission, .ask_deferred) != .connect) return;
        if (server.startup_state.load(.acquire) == .complete) return;
        try authority.refreshAndAuthorize(target);
        if (self.retiring.load(.acquire) or self.discovery_cancel_requested.load(.acquire) or cancel.load(.acquire)) return error.Cancelled;
        _ = tool_registry;
        if (server.startup_state.cmpxchgStrong(.idle, .loading, .acq_rel, .acquire) != null) return self.waitForServerStartup(server, cancel);
        defer server.startup_state.store(.complete, .release);
        server.connection_lock.lockUncancelable(io_mod.getIo());
        defer server.connection_lock.unlock(io_mod.getIo());
        const names = &self.tool_aliases;
        connectServerCancellable(self, server, names, cancel, null) catch |err| {
            if (server.last_error == null) {
                server.setFailed(self.alloc, @errorName(err));
            } else {
                server.state.store(.failed, .release);
            }
            return err;
        };
    }
    pub fn connectDeferredToolForAsk(self: *McpRuntime, tool_registry: tool_dispatch.Registry, name: []const u8, access: tool_mcp_runtime.Access, cancel: *std.atomic.Value(bool)) !void {
        const server_handles = try self.acquireServers();
        defer self.releaseServers(server_handles);
        if (!access.allowsTool(self.generation, name)) return error.McpAuthorityChanged;
        for (server_handles) |server| {
            if (tool_names.matchesServer(name, server.config.name)) {
                try self.connectDeferredServerForAsk(tool_registry, server.config.name, access, .tools, cancel);
            }
        }
    }
    pub fn startDiscovery(self: *McpRuntime, tool_registry: tool_dispatch.Registry) void {
        self.startDiscoveryControlled(tool_registry, null);
    }
    fn startDiscoveryWithServerTimeout(
        self: *McpRuntime,
        tool_registry: tool_dispatch.Registry,
        server_timeout: std.Io.Duration,
    ) void {
        self.startDiscoveryControlled(tool_registry, server_timeout);
    }
    fn startDiscoveryControlled(
        self: *McpRuntime,
        tool_registry: tool_dispatch.Registry,
        server_timeout: ?std.Io.Duration,
    ) void {
        self.tool_registry = tool_registry;
        if (self.discovery_state.cmpxchgStrong(.idle, .loading, .seq_cst, .seq_cst) != null) return;
        self.discovery_cancel_requested.store(false, .seq_cst);
        self.discovery_thread = std.Thread.spawn(.{}, discoveryThreadMain, .{ self, tool_registry, server_timeout }) catch |err| {
            debug_trace.logf("mcp", "discovery thread failed to start: {s}", .{@errorName(err)});
            self.discovery_state.store(.complete, .seq_cst);
            return;
        };
    }
    pub fn isDiscovering(self: *const McpRuntime) bool {
        return self.discovery_state.load(.seq_cst) == .loading;
    }
    fn discoveryThreadMain(
        self: *McpRuntime,
        tool_registry: tool_dispatch.Registry,
        server_timeout: ?std.Io.Duration,
    ) void {
        self.connectAllControlled(
            tool_registry,
            &self.discovery_cancel_requested,
            server_timeout,
            .all,
        );
        self.discovery_state.store(.complete, .seq_cst);
    }
    fn connectAllControlled(
        self: *McpRuntime,
        _: tool_dispatch.Registry,
        cancel_requested: *std.atomic.Value(bool),
        server_timeout: ?std.Io.Duration,
        phase: startup_admission.Phase,
    ) void {
        const used_tool_names = &self.tool_aliases;
        const server_handles = self.acquireServers() catch {
            debug_trace.logf("mcp", "startup batch could not retain servers", .{});
            return;
        };
        defer self.releaseServers(server_handles);
        const jobs = self.alloc.alloc(*McpServer, server_handles.len) catch {
            debug_trace.logf("mcp", "startup batch could not allocate server slots", .{});
            return;
        };
        defer self.alloc.free(jobs);
        var index_count: usize = 0;
        self.catalog_mutex.lockUncancelable(io_mod.getIo());
        for (server_handles) |server| {
            switch (startup_admission.decideServer(&server.config, phase)) {
                .connect => if (server.startup_state.cmpxchgStrong(.idle, .loading, .acq_rel, .acquire) == null) {
                    jobs[index_count] = server;
                    index_count += 1;
                },
                .disabled => server.state.store(.disabled, .release),
                .deferred => {},
            }
        }
        self.catalog_mutex.unlock(io_mod.getIo());
        defer {
            for (jobs[0..index_count]) |server| server.startup_state.store(.complete, .release);
        }
        var batch = DiscoveryBatch{
            .runtime = self,
            .servers = jobs[0..index_count],
            .used_tool_names = used_tool_names,
            .cancel_requested = cancel_requested,
            .server_timeout = server_timeout,
            .phase = phase,
        };
        batch.runAndJoin();
    }
    pub fn reloadCatalogs(self: *McpRuntime, cancel: *std.atomic.Value(bool)) !void {
        const servers = try self.acquireServers();
        defer self.releaseServers(servers);
        for (servers) |server| {
            if (server.isPublished() and server.state.load(.acquire) == .ready) server.reload_pending.store(true, .release);
        }
        defer for (servers) |server| server.reload_pending.store(false, .release);
        var batch = DiscoveryBatch{
            .runtime = self,
            .servers = servers,
            .used_tool_names = &self.tool_aliases,
            .cancel_requested = cancel,
            .server_timeout = null,
            .phase = .all,
            .refresh_catalogs = true,
        };
        batch.runAndJoin();
        if (cancel.load(.acquire)) return error.Cancelled;
    }
    const DiscoveryBatch = struct {
        runtime: *McpRuntime,
        servers: []const *McpServer,
        used_tool_names: *tool_names.Registry,
        cancel_requested: *std.atomic.Value(bool),
        server_timeout: ?std.Io.Duration,
        phase: startup_admission.Phase,
        refresh_catalogs: bool = false,
        next_index: std.atomic.Value(usize) = .init(0),
        fn runAndJoin(batch: *@This()) void {
            if (comptime builtin.single_threaded) {
                batch.run();
                return;
            }
            var workers: [7]std.Thread = undefined;
            var worker_count: usize = 0;
            defer for (workers[0..worker_count]) |worker| worker.join();
            for (0..@min(workers.len, batch.servers.len -| 1)) |_| {
                workers[worker_count] = std.Thread.spawn(.{}, run, .{batch}) catch break;
                worker_count += 1;
            }
            batch.run();
        }
        fn run(batch: *@This()) void {
            const self = batch.runtime;
            while (true) {
                const index = batch.next_index.fetchAdd(1, .monotonic);
                if (index >= batch.servers.len) return;
                const server = batch.servers[index];
                if (batch.cancel_requested.load(.acquire)) return;
                if (batch.refresh_catalogs) {
                    defer server.reload_pending.store(false, .release);
                    self.catalogRefresh().reload(server, batch.cancel_requested) catch |err| {
                        debug_trace.logf("mcp", "catalog reload failed server={s} err={s}", .{ server.config.name, @errorName(err) });
                    };
                    continue;
                }
                if (server.startup_state.load(.acquire) == .complete) continue;
                switch (startup_admission.decide(
                    server.config.enabled,
                    server.config.required,
                    server.config.workspace_admission,
                    batch.phase,
                )) {
                    .disabled => {
                        var name_buf: [256]u8 = undefined;
                        debug_trace.logf(
                            "mcp",
                            "skipped disabled server {s}",
                            .{debug_trace.terminalPreview(name_buf[0..], server.config.name)},
                        );
                        continue;
                    },
                    .deferred => continue,
                    .connect => {},
                }
                server.connection_lock.lockUncancelable(io_mod.getIo());
                defer server.connection_lock.unlock(io_mod.getIo());
                defer server.startup_state.store(.complete, .release);
                connectServerCancellable(
                    self,
                    server,
                    batch.used_tool_names,
                    batch.cancel_requested,
                    batch.server_timeout,
                ) catch |err| {
                    if (batch.cancel_requested.load(.acquire)) return;
                    var name_buf: [256]u8 = undefined;
                    debug_trace.logf(
                        "mcp",
                        "connection failed for server {s}: {s}",
                        .{
                            debug_trace.terminalPreview(name_buf[0..], server.config.name),
                            @errorName(err),
                        },
                    );
                    if (server.last_error == null) {
                        server.setFailed(self.alloc, @errorName(err));
                    } else {
                        server.state.store(.failed, .release);
                    }
                };
            }
        }
    };
    pub fn authenticateServer(
        self: *McpRuntime,
        name: []const u8,
        open_ctx: ?*anyopaque,
        open_url: mcp_auth.OpenUrlFn,
    ) !mcp_auth.AuthenticationResult {
        return self.authenticateServerControlled(
            name,
            open_ctx,
            open_url,
            null,
        );
    }
    pub fn authenticateServerControlled(
        self: *McpRuntime,
        name: []const u8,
        open_ctx: ?*anyopaque,
        open_url: mcp_auth.OpenUrlFn,
        cancel_flag: ?*const std.atomic.Value(bool),
    ) !mcp_auth.AuthenticationResult {
        const server = try self.authenticationServer(name);
        defer server.lifetime.release(io_mod.getIo());
        return server_auth.authenticate(self.alloc, server, open_ctx, open_url, cancel_flag);
    }
    pub fn reconnectAuthenticatedServer(self: *McpRuntime, name: []const u8, cancel: ?*std.atomic.Value(bool)) !void {
        const server = try self.authenticationServer(name);
        defer server.lifetime.release(io_mod.getIo());
        const deadline = startupDeadline(std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake), server.config.startup_timeout_ms, null);
        return self.lifecycle().reconnectRemote(server, deadline, cancel, .negotiate);
    }
    pub fn validateAuthenticationServer(self: *McpRuntime, name: []const u8) !void {
        const server = try self.authenticationServer(name);
        server.lifetime.release(io_mod.getIo());
    }
    fn authenticationServer(self: *McpRuntime, name: []const u8) !*McpServer {
        const server = self.acquireServer(name) orelse return error.McpServerNotFound;
        errdefer server.lifetime.release(io_mod.getIo());
        if (!server.isPublished()) return error.McpDiscoveryInProgress;
        if (server.config.transport == .stdio) return error.McpAuthenticationNotRemote;
        if (server.config.source == .workspace and
            server.config.workspace_admission != .approved)
        {
            return error.McpWorkspaceApprovalRequired;
        }
        return server;
    }
    pub const LogoutResult = server_auth.LogoutResult;
    const detachAuthForLogout = server_auth.detachAuthForLogout;
    pub fn logoutServer(self: *McpRuntime, name: []const u8) !LogoutResult {
        const server = self.acquireServer(name) orelse return error.McpServerNotFound;
        defer server.lifetime.release(io_mod.getIo());
        defer self.replayLogoutFencedLegacyUrlCompletions(server.config.name);
        return server_auth.logout(self.alloc, &self.catalog_mutex, &self.completions, server);
    }
    fn bindingForTool(self: *const McpRuntime, server: *const McpServer, tool: McpTool) tool_mcp_runtime.Binding {
        return bindingForSnapshot(self.generation, server, tool);
    }
    fn acquireServer(self: *McpRuntime, name: []const u8) ?*McpServer {
        self.server_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.server_mutex.unlockShared(io_mod.getIo());
        const server = self.findServer(name) orelse return null;
        return if (server.lifetime.acquire(io_mod.getIo())) server else null;
    }
    fn acquireServers(self: *McpRuntime) Allocator.Error![]*McpServer {
        self.server_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.server_mutex.unlockShared(io_mod.getIo());
        var servers: std.ArrayList(*McpServer) = .empty;
        errdefer servers.deinit(self.alloc);
        try servers.ensureTotalCapacity(self.alloc, self.servers.items.len);
        for (self.servers.items) |server| {
            if (server.lifetime.acquire(io_mod.getIo())) servers.appendAssumeCapacity(server);
        }
        return servers.toOwnedSlice(self.alloc) catch |err| {
            for (servers.items) |server| server.lifetime.release(io_mod.getIo());
            return err;
        };
    }
    fn releaseServers(self: *McpRuntime, servers: []const *McpServer) void {
        for (servers) |server| server.lifetime.release(io_mod.getIo());
        self.alloc.free(servers);
    }
    fn findServer(self: *McpRuntime, name: []const u8) ?*McpServer {
        for (self.servers.items) |server| {
            if (std.mem.eql(u8, server.config.name, name)) return server;
        }
        return null;
    }
    fn lookupTool(self: *McpRuntime, name: []const u8) ?struct { server: *McpServer, tool: McpTool } {
        for (self.servers.items) |server| {
            if (!server.isPublished() or server.state.load(.acquire) != .ready) continue;
            if (!tool_catalog.serverCatalogAvailable(server)) continue;
            for (server.tool_catalog.tools.items) |tool| {
                if (std.mem.eql(u8, tool.prefixed_name, name)) {
                    return .{ .server = server, .tool = tool };
                }
            }
        }
        return null;
    }
    pub const ToolIdentity = struct {
        server: []u8,
        tool: []u8,
        title: ?[]u8 = null,
        pub fn deinit(self: ToolIdentity, alloc: Allocator) void {
            alloc.free(self.server);
            alloc.free(self.tool);
            if (self.title) |title| alloc.free(title);
        }
    };
    pub fn toolIdentity(self: *McpRuntime, alloc: Allocator, name: []const u8) !?ToolIdentity {
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.catalog_mutex.unlockShared(io_mod.getIo());
        const match = self.lookupCallableTool(name) orelse return null;
        const server_name = try alloc.dupe(u8, match.server.config.name);
        errdefer alloc.free(server_name);
        const tool_name = try alloc.dupe(u8, match.tool.original_name);
        errdefer alloc.free(tool_name);
        return .{
            .server = server_name,
            .tool = tool_name,
            .title = try toolDisplayTitle(alloc, match.tool),
        };
    }
    fn lookupCallableTool(self: *McpRuntime, name: []const u8) ?struct { server: *McpServer, tool: McpTool } {
        for (self.servers.items) |server| {
            if (!server.isPublished() or (server.state.load(.acquire) != .ready and server.state.load(.acquire) != .failed)) continue;
            if (!tool_catalog.serverCatalogAvailable(server)) continue;
            for (server.tool_catalog.tools.items) |tool| {
                if (std.mem.eql(u8, tool.prefixed_name, name)) {
                    return .{ .server = server, .tool = tool };
                }
            }
        }
        return null;
    }
    fn refreshAllToolCatalogs(
        self: *McpRuntime,
        cancel_flag: ?*std.atomic.Value(bool),
        access: *const OperationAccessGuard,
        server_filter: ?[]const u8,
    ) void {
        const server_handles = self.acquireServers() catch |err| {
            debug_trace.logf("mcp", "tool refresh could not retain servers err={s}", .{@errorName(err)});
            return;
        };
        defer self.releaseServers(server_handles);
        for (server_handles) |server| {
            if (server_filter) |name| {
                if (!std.mem.eql(u8, server.config.name, name)) continue;
            }
            if (!access.allows(.{ .tool_server = server.config.name })) {
                continue;
            }
            _ = self.catalogRefresh().refresh(
                server,
                null,
                cancel_flag,
                access.access,
            ) catch |err| {
                debug_trace.logf(
                    "mcp",
                    "tool cache refresh check failed server={s} err={s}",
                    .{ server.config.name, @errorName(err) },
                );
            };
        }
    }
    fn refreshToolCatalogForName(
        self: *McpRuntime,
        name: []const u8,
        deadline: std.Io.Clock.Timestamp,
        cancel_flag: ?*std.atomic.Value(bool),
        access: tool_mcp_runtime.Access,
    ) !void {
        try lockRwSharedUntil(&self.catalog_mutex, deadline, cancel_flag);
        var matched_server: ?*McpServer = null;
        for (self.servers.items) |server| {
            if (!server.isPublished()) continue;
            for (server.tool_catalog.tools.items) |tool| {
                if (std.mem.eql(u8, tool.prefixed_name, name)) {
                    if (server.lifetime.acquire(io_mod.getIo())) matched_server = server;
                    break;
                }
            }
            if (matched_server != null) break;
        }
        self.catalog_mutex.unlockShared(io_mod.getIo());
        const server = matched_server orelse return;
        defer server.lifetime.release(io_mod.getIo());
        _ = try self.catalogRefresh().refresh(server, deadline, cancel_flag, access);
    }
    pub fn hasTool(self: *McpRuntime, name: []const u8) bool {
        return self.hasToolWithAccess(name, .unrestricted);
    }
    pub fn hasToolWithAccess(
        self: *McpRuntime,
        name: []const u8,
        access: tool_mcp_runtime.Access,
    ) bool {
        var operation_access = OperationAccessGuard.init(
            self.alloc,
            access,
            self.generation,
        ) catch return false;
        defer operation_access.deinit();
        operation_access.authorize(.{ .tool = name }) catch return false;
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        const available = self.lookupCallableTool(name) != null;
        self.catalog_mutex.unlockShared(io_mod.getIo());
        if (!available) return false;
        operation_access.refresh() catch return false;
        operation_access.authorize(.{ .tool = name }) catch return false;
        return true;
    }
    pub fn permissionOf(
        self: *McpRuntime,
        alloc: Allocator,
        name: []const u8,
        _: types.PermissionRuleSet,
        access: tool_mcp_runtime.Access,
    ) Allocator.Error!tool_mcp_runtime.PermissionLookup {
        var operation_access = OperationAccessGuard.init(self.alloc, access, self.generation) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .missing = null },
        };
        defer operation_access.deinit();
        if (!operation_access.allows(.{ .tool = name })) return .{ .missing = null };
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.catalog_mutex.unlockShared(io_mod.getIo());
        const found = self.lookupCallableTool(name) orelse return .{ .missing = null };
        const permission_name = try tool_names.permissionNameOf(alloc, found.server.config.name, found.tool.original_name);
        errdefer alloc.free(permission_name);
        const alias = try alloc.dupe(u8, found.tool.prefixed_name);
        errdefer alloc.free(alias);
        const identity = try std.fmt.allocPrint(
            alloc,
            "{d}:{s}{s}",
            .{ found.server.config.name.len, found.server.config.name, found.tool.original_name },
        );
        errdefer alloc.free(identity);
        var permission_holders: usize = 0;
        var alias_holders: usize = 0;
        for (self.servers.items) |server| {
            const loaded = server == found.server or
                (server.isPublished() and server.state.load(.acquire) == .ready and
                    tool_catalog.serverCatalogAvailable(server) and server.tool_catalog.metadata != null);
            if (loaded) {
                for (server.tool_catalog.tools.items) |tool| {
                    if (std.mem.eql(u8, tool.prefixed_name, permission_name) or
                        tool_names.permissionNameIs(permission_name, server.config.name, tool.original_name))
                    {
                        permission_holders += 1;
                    }
                    if (std.mem.eql(u8, tool.prefixed_name, name) or
                        tool_names.permissionNameIs(name, server.config.name, tool.original_name))
                    {
                        alias_holders += 1;
                    }
                }
                continue;
            }
            if (!server.config.enabled) continue;
            if (server.config.source == .workspace and server.config.workspace_admission != .approved) continue;
            if (tool_names.matchesServer(permission_name, server.config.name)) permission_holders = 2;
            if (tool_names.matchesServer(name, server.config.name)) alias_holders = 2;
        }
        return .{ .found = .{
            .name = permission_name,
            .alias = alias,
            .identity = identity,
            .unique = permission_holders == 1,
            .alias_unique = alias_holders == 1,
        } };
    }
    pub fn serverToolFreshness(self: *McpRuntime, name: []const u8) ?ToolFreshness {
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.catalog_mutex.unlockShared(io_mod.getIo());
        const server = self.findServer(name) orelse return null;
        const metadata = server.tool_catalog.metadata orelse return null;
        if (!tool_catalog.catalogAuthPartitionMatches(server, metadata)) return .stale;
        return catalog_freshness.effectiveFreshness(
            metadata,
            operation_control.monotonicMillis(io_mod.getIo()),
            if (server.tool_subscription) |subscription|
                subscription.hasInvalidation()
            else
                false,
        );
    }
    pub fn snapshotToolNames(
        self: *McpRuntime,
        alloc: Allocator,
        permission_rules: types.PermissionRuleSet,
    ) ![][]u8 {
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.catalog_mutex.unlockShared(io_mod.getIo());
        var names: std.ArrayList([]u8) = .empty;
        errdefer {
            for (names.items) |name| alloc.free(name);
            names.deinit(alloc);
        }
        for (self.servers.items) |server| {
            if (!server.isPublished() or server.state.load(.acquire) != .ready) continue;
            if (!tool_catalog.serverCatalogAvailable(server)) continue;
            for (server.tool_catalog.tools.items) |tool| {
                if (try rulesHideMcpTool(alloc, permission_rules, server.config.name, tool)) continue;
                try names.append(alloc, try alloc.dupe(u8, tool.prefixed_name));
            }
        }
        return names.toOwnedSlice(alloc);
    }
    pub const AlwaysLoadedTools = struct {
        tools: []tool_mcp_runtime.SelectedTool,
        notice: ?[]u8 = null,
        pub fn deinit(self: *AlwaysLoadedTools, alloc: Allocator) void {
            tool_mcp_runtime.freeSelectedTools(alloc, self.tools);
            if (self.notice) |notice| alloc.free(notice);
            self.* = undefined;
        }
    };
    pub fn snapshotAlwaysLoadedTools(
        self: *McpRuntime,
        alloc: Allocator,
        permission_rules: types.PermissionRuleSet,
        limits: context_limits.Values,
        access: tool_mcp_runtime.Access,
    ) !AlwaysLoadedTools {
        var selected: std.ArrayList(tool_mcp_runtime.SelectedTool) = .empty;
        errdefer {
            for (selected.items) |tool| tool.deinit(alloc);
            selected.deinit(alloc);
        }
        if (self.retiring.load(.acquire)) return .{ .tools = try selected.toOwnedSlice(alloc) };
        var guard = OperationAccessGuard.init(self.alloc, access, self.generation) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return .{ .tools = try selected.toOwnedSlice(alloc) },
        };
        defer guard.deinit();
        var remaining = limits.mcp_selected_schema_bytes.effectiveBytes();
        var omitted: usize = 0;
        {
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            defer self.catalog_mutex.unlockShared(io_mod.getIo());
            for (self.servers.items) |server| {
                if (!server.config.always_loaded) continue;
                if (!server.isPublished() or server.state.load(.acquire) != .ready) continue;
                if (!tool_catalog.serverCatalogAvailable(server)) continue;
                if (server.tool_subscription) |subscription| if (subscription.hasInvalidation()) continue;
                for (server.tool_catalog.tools.items) |tool| {
                    if (try rulesHideMcpTool(alloc, permission_rules, server.config.name, tool)) continue;
                    if (!guard.allows(.{ .tool = tool.prefixed_name })) continue;
                    if (omitted > 0) {
                        omitted += 1;
                        continue;
                    }
                    var projection = try selected_schema.project(alloc, tool, server.instructions, limits);
                    const payload = switch (projection) {
                        .selected, .rejected => |value| value,
                    };
                    if (projection == .rejected or payload.model_output.len > remaining) {
                        if (projection == .selected) omitted += 1;
                        projection.deinit(alloc);
                        continue;
                    }
                    if (payload.notice) |notice| alloc.free(notice);
                    errdefer alloc.free(payload.model_output);
                    const name = try alloc.dupe(u8, tool.prefixed_name);
                    errdefer alloc.free(name);
                    try selected.append(alloc, .{
                        .name = name,
                        .schema_json = payload.model_output,
                        .mcp_binding = self.bindingForTool(server, tool),
                    });
                    remaining -= payload.model_output.len;
                }
            }
        }
        const notice = if (omitted > 0) try std.fmt.allocPrint(
            alloc,
            "[context] {d} always-loaded MCP tool{s} exceeded the mcp_selected_schema_bytes budget and stay available through capability_search",
            .{ omitted, if (omitted == 1) "" else "s" },
        ) else null;
        errdefer if (notice) |value| alloc.free(value);
        return .{ .tools = try selected.toOwnedSlice(alloc), .notice = notice };
    }
    pub fn snapshotAccessView(
        self: *McpRuntime,
        alloc: Allocator,
        owner_id: []const u8,
        parent_id: []const u8,
        permission_rules: types.PermissionRuleSet,
        features_visible: bool,
    ) !access_policy.View {
        const owned_owner = try alloc.dupe(u8, owner_id);
        errdefer mem_utils.free(alloc, owned_owner);
        const owned_parent = try alloc.dupe(u8, parent_id);
        errdefer mem_utils.free(alloc, owned_parent);
        var servers: std.ArrayList(access_policy.ServerIdentity) = .empty;
        errdefer {
            for (servers.items) |*server| server.deinit(alloc);
            servers.deinit(alloc);
        }
        var tools: std.ArrayList(access_policy.ToolIdentity) = .empty;
        errdefer {
            for (tools.items) |*tool| tool.deinit(alloc);
            tools.deinit(alloc);
        }
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.catalog_mutex.unlockShared(io_mod.getIo());
        for (self.servers.items) |server| {
            if (!server.isPublished() or server.state.load(.acquire) != .ready) continue;
            const first_tool = tools.items.len;
            if (tool_catalog.serverCatalogAvailable(server)) {
                for (server.tool_catalog.tools.items) |tool| {
                    const permission_name = try tool_names.permissionNameOf(alloc, server.config.name, tool.original_name);
                    if (permissions.mcpRulesHide(permission_rules, .{
                        .alias = tool.prefixed_name,
                        .permission = permission_name,
                    })) {
                        alloc.free(permission_name);
                        continue;
                    }
                    const name = try alloc.dupe(u8, tool.prefixed_name);
                    const tool_server_name = alloc.dupe(u8, server.config.name) catch |err| {
                        alloc.free(name);
                        alloc.free(permission_name);
                        return err;
                    };
                    tools.append(alloc, .{
                        .name = name,
                        .server_name = tool_server_name,
                        .permission_name = permission_name,
                    }) catch |err| {
                        alloc.free(name);
                        alloc.free(tool_server_name);
                        alloc.free(permission_name);
                        return err;
                    };
                }
            }
            const admits_tools = tools.items.len != first_tool;
            const admits_features = features_visible and server.capabilities.exposesFeatures();
            if (!admits_tools and !admits_features) continue;
            const server_name = try alloc.dupe(u8, server.config.name);
            servers.append(alloc, .{
                .name = server_name,
                .source = server.config.source,
                .scope = server.config.scope,
                .connection_generation = server.connection_generation,
                .catalog_generation = server.catalog_generation,
                .auth_generation = server.auth_generation.load(.acquire),
            }) catch |err| {
                alloc.free(server_name);
                return err;
            };
        }
        const owned_servers = try servers.toOwnedSlice(alloc);
        errdefer {
            for (owned_servers) |*server| server.deinit(alloc);
            alloc.free(owned_servers);
        }
        const owned_tools = try tools.toOwnedSlice(alloc);
        return .{
            .runtime_generation = self.generation,
            .owner_id = owned_owner,
            .parent_id = owned_parent,
            .features_visible = features_visible,
            .servers = owned_servers,
            .tools = owned_tools,
        };
    }
    pub fn snapshotToolDefinition(self: *McpRuntime, alloc: Allocator, name: []const u8, known: tool_mcp_runtime.Binding, permission_rules: types.PermissionRuleSet, limits: context_limits.Values, access: tool_mcp_runtime.Access) !tool_mcp_runtime.DefinitionSnapshot {
        if (self.retiring.load(.acquire)) return .unavailable;
        var guard = OperationAccessGuard.init(self.alloc, access, self.generation) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return .unavailable,
        };
        defer guard.deinit();
        guard.authorize(.{ .tool = name }) catch return .unavailable;
        const result: tool_mcp_runtime.DefinitionSnapshot = result: {
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            defer self.catalog_mutex.unlockShared(io_mod.getIo());
            const match = self.lookupTool(name) orelse break :result .unavailable;
            if (try rulesHideMcpTool(alloc, permission_rules, match.server.config.name, match.tool)) break :result .unavailable;
            if (match.server.tool_subscription) |subscription| if (subscription.hasInvalidation()) break :result .unavailable;
            const current = self.bindingForTool(match.server, match.tool);
            if (std.meta.eql(known, current)) break :result .current;
            var projection = try selected_schema.project(alloc, match.tool, match.server.instructions, limits);
            errdefer projection.deinit(alloc);
            if (projection == .rejected) {
                projection.deinit(alloc);
                debug_trace.logf("mcp", "selected tool schema unavailable because of its context limit tool={s}", .{name});
                break :result .unavailable;
            }
            const owned_name = try alloc.dupe(u8, name);
            if (projection.selected.notice) |notice| alloc.free(notice);
            break :result .{ .updated = .{ .name = owned_name, .schema_json = projection.selected.model_output, .mcp_binding = current } };
        };
        guard.refreshAndAuthorize(.{ .tool = name }) catch |err| {
            if (result == .updated) result.updated.deinit(alloc);
            if (err == error.OutOfMemory) return err;
            return .unavailable;
        };
        return result;
    }
    pub fn toolSchemaJsonByName(
        self: *McpRuntime,
        alloc: Allocator,
        name: []const u8,
        permission_rules: types.PermissionRuleSet,
        limits: context_limits.Values,
    ) !?tool_mcp_runtime.ToolSchemaResult {
        return self.toolSchemaJsonByNameWithAccess(
            alloc,
            name,
            permission_rules,
            limits,
            .unrestricted,
            null,
        );
    }
    pub fn toolSchemaJsonByNameWithAccess(
        self: *McpRuntime,
        alloc: Allocator,
        name: []const u8,
        permission_rules: types.PermissionRuleSet,
        limits: context_limits.Values,
        access: tool_mcp_runtime.Access,
        cancel_flag: ?*std.atomic.Value(bool),
    ) !?tool_mcp_runtime.ToolSchemaResult {
        if (cancel_flag) |cancel| if (cancel.load(.acquire)) return error.Cancelled;
        var operation_access = try OperationAccessGuard.init(
            self.alloc,
            access,
            self.generation,
        );
        defer operation_access.deinit();
        try operation_access.authorize(.{ .tool = name });
        const deadline = self.catalogOperationDeadline(
            name,
            std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake),
        );
        try self.refreshToolCatalogForName(name, deadline, cancel_flag, access);
        try operation_access.refresh();
        try operation_access.authorize(.{ .tool = name });
        var result = result: {
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            defer self.catalog_mutex.unlockShared(io_mod.getIo());
            if (self.lookupTool(name)) |match| {
                const auth_witness = catalogAuthWitness(match.server);
                if (try rulesHideMcpTool(alloc, permission_rules, match.server.config.name, match.tool)) break :result null;
                var projection = try selected_schema.project(alloc, match.tool, match.server.instructions, limits);
                errdefer projection.deinit(alloc);
                if (projection == .selected) projection.selected.mcp_binding = self.bindingForTool(match.server, match.tool);
                try validateCatalogAuthWitness(match.server, auth_witness);
                break :result projection;
            }
            break :result null;
        };
        errdefer if (result) |*owned| owned.deinit(alloc);
        try operation_access.refreshAndAuthorize(.{ .tool = name });
        if (cancel_flag) |cancel| if (cancel.load(.acquire)) return error.Cancelled;
        return result;
    }
    pub fn searchTools(
        self: *McpRuntime,
        alloc: Allocator,
        query: []const u8,
        limit: usize,
        permission_rules: types.PermissionRuleSet,
        limits: context_limits.Values,
        access: tool_mcp_runtime.Access,
    ) !tool_mcp_runtime.SearchResult {
        const prepared_query = try lexical_relevance.prepare(query);
        return self.searchToolsPrepared(
            alloc,
            .{
                .query = &prepared_query,
                .kind = .mcp,
                .limit = @min(
                    if (limit == 0) default_mcp_search_limit else limit,
                    max_mcp_search_limit,
                ),
            },
            permission_rules,
            limits,
            access,
            null,
        );
    }
    pub fn searchToolsPrepared(
        self: *McpRuntime,
        alloc: Allocator,
        request: capability_retrieval.Request,
        permission_rules: types.PermissionRuleSet,
        limits: context_limits.Values,
        access: tool_mcp_runtime.Access,
        cancel_flag: ?*std.atomic.Value(bool),
    ) !tool_mcp_runtime.SearchResult {
        const server_handles = try self.acquireServers();
        defer self.releaseServers(server_handles);
        if (cancel_flag) |cancel| if (cancel.load(.acquire)) return error.Cancelled;
        if (self.isDiscovering()) {
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            const available = for (server_handles) |server| {
                if (server.isPublished() and server.state.load(.acquire) == .ready and tool_catalog.serverCatalogAvailable(server)) break true;
            } else false;
            self.catalog_mutex.unlockShared(io_mod.getIo());
            if (!available) return .{ .model_output = try alloc.dupe(u8, "{\"tools\":[],\"count\":0,\"state\":\"discovering\",\"retryable\":true}") };
        }
        var operation_access = try OperationAccessGuard.init(
            self.alloc,
            access,
            self.generation,
        );
        defer operation_access.deinit();
        self.refreshAllToolCatalogs(cancel_flag, &operation_access, request.server);
        try operation_access.refresh();
        var result = result: {
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            defer self.catalog_mutex.unlockShared(io_mod.getIo());
            break :result try tool_search.search(alloc, self.generation, server_handles, request, permission_rules, limits, &operation_access);
        };
        errdefer result.deinit(alloc);
        try operation_access.refresh();
        if (cancel_flag) |cancel| if (cancel.load(.acquire)) return error.Cancelled;
        return result;
    }
    pub fn callToolByName(self: *McpRuntime, arena: Allocator, name: []const u8, arguments_json: []const u8, max_tool_result_bytes: usize) !?tool_mcp_runtime.CallResult {
        return self.callToolByNameWithOptions(
            arena,
            name,
            arguments_json,
            max_tool_result_bytes,
            .{},
        );
    }
    pub fn inputIdentityWitness(
        self: *McpRuntime,
        server_name: []const u8,
    ) ?tool_mcp_runtime.InputIdentityWitness {
        if (self.retiring.load(.acquire)) return null;
        self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.catalog_mutex.unlockShared(io_mod.getIo());
        const server = self.findServer(server_name) orelse return null;
        if (!server.isPublished() or server.state.load(.acquire) != .ready) return null;
        return .{
            .runtime_generation = self.completions.runtime_generation,
            .connection_generation = server.connection_generation,
            .client_generation = if (server.dispatcher) |dispatcher|
                dispatcher.connectionGeneration()
            else
                server.connection_generation,
            .catalog_generation = server.catalog_generation,
            .auth_generation = server.auth_generation.load(.acquire),
        };
    }
    pub fn validateToolArgumentsByName(
        self: *McpRuntime,
        arena: Allocator,
        name: []const u8,
        arguments_json: []const u8,
    ) !tool_mcp_runtime.ValidationResult {
        return self.validateToolArgumentsByNameWithAccess(
            arena,
            name,
            arguments_json,
            .unrestricted,
        );
    }
    pub fn validateToolArgumentsByNameWithAccess(
        self: *McpRuntime,
        arena: Allocator,
        name: []const u8,
        arguments_json: []const u8,
        access: tool_mcp_runtime.Access,
    ) !tool_mcp_runtime.ValidationResult {
        var operation_access = try OperationAccessGuard.init(
            self.alloc,
            access,
            self.generation,
        );
        defer operation_access.deinit();
        try operation_access.authorize(.{ .tool = name });
        const result = result: {
            self.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
            defer self.catalog_mutex.unlockShared(io_mod.getIo());
            if (self.lookupCallableTool(name) == null) break :result @as(tool_mcp_runtime.ValidationResult, .not_available);
            tools_feature.validateArguments(arena, arguments_json, .{}) catch |err| {
                break :result @as(tool_mcp_runtime.ValidationResult, .{
                    .invalid = try std.fmt.allocPrint(arena, "Invalid arguments for MCP tool {s}: {s}", .{ name, @errorName(err) }),
                });
            };
            break :result @as(tool_mcp_runtime.ValidationResult, .{ .valid = self.generation });
        };
        try operation_access.refreshAndAuthorize(.{ .tool = name });
        return result;
    }
    pub fn callToolByNameWithOptions(
        self: *McpRuntime,
        arena: Allocator,
        name: []const u8,
        arguments_json: []const u8,
        max_tool_result_bytes: usize,
        options: tool_mcp_runtime.CallOptions,
    ) !?tool_mcp_runtime.CallResult {
        if (options.expected_binding) |binding| {
            if (binding.runtime_generation != self.generation) return error.McpAdvertisedToolChanged;
        }
        if (options.expected_runtime_generation) |expected| {
            if (expected != self.generation) return error.McpAuthorityChanged;
        }
        var operation_access = try OperationAccessGuard.init(
            self.alloc,
            options.access,
            self.generation,
        );
        defer operation_access.deinit();
        try operation_access.authorize(.{ .tool = name });
        const deadline = self.catalogOperationDeadline(
            name,
            std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake),
        );
        try self.refreshToolCatalogForName(
            name,
            deadline,
            options.cancel_flag,
            options.access,
        );
        try operation_access.refresh();
        try operation_access.authorize(.{ .tool = name });
        try lockRwSharedUntil(&self.catalog_mutex, deadline, options.cancel_flag);
        var catalog_locked = true;
        defer if (catalog_locked) self.catalog_mutex.unlockShared(io_mod.getIo());
        const match = self.lookupCallableTool(name) orelse {
            self.catalog_mutex.unlockShared(io_mod.getIo());
            catalog_locked = false;
            if (options.expected_binding != null) return error.McpAdvertisedToolChanged;
            return null;
        };
        if (options.expected_binding) |binding| {
            if (!binding.sameDefinition(self.bindingForTool(match.server, match.tool))) return error.McpAdvertisedToolChanged;
        }
        if (!match.server.lifetime.acquire(io_mod.getIo())) return error.McpToolCatalogChanged;
        defer match.server.lifetime.release(io_mod.getIo());
        var snapshot = try ToolCallSnapshot.init(arena, match.server, &match.tool);
        self.catalog_mutex.unlockShared(io_mod.getIo());
        catalog_locked = false;
        defer snapshot.deinit(arena);
        try tools_feature.validateArguments(arena, arguments_json, .{});
        return try self.toolOperations().callToolFromSnapshot(
            arena,
            match.server,
            &snapshot,
            arguments_json,
            max_tool_result_bytes,
            options,
            0,
            null,
        );
    }
    fn serverForSnapshotLocked(
        self: *McpRuntime,
        snapshot: *const ToolCallSnapshot,
    ) ?*McpServer {
        const server = self.findServer(snapshot.server_name) orelse return null;
        return if (tool_snapshot.current(server, snapshot)) server else null;
    }
    fn catalogOperationDeadline(
        self: *McpRuntime,
        name: []const u8,
        operation_started: std.Io.Clock.Timestamp,
    ) std.Io.Clock.Timestamp {
        const server_name = self.tool_aliases.serverName(name);
        self.server_mutex.lockSharedUncancelable(io_mod.getIo());
        defer self.server_mutex.unlockShared(io_mod.getIo());
        const timeout_ms = if (server_name) |owner| timeout: {
            for (self.servers.items) |server| {
                if (std.mem.eql(u8, server.config.name, owner)) break :timeout server.config.operation_timeout_ms;
            }
            break :timeout mcp_contract.default_operation_timeout_ms;
        } else mcp_contract.default_operation_timeout_ms;
        return operation_started.addDuration(.{ .clock = .awake, .raw = .fromMilliseconds(timeout_ms) });
    }
    pub fn loadStoredCredentialsForHealthSnapshot(self: *McpRuntime) !void {
        const server_handles = try self.acquireServers();
        defer self.releaseServers(server_handles);
        if (self.discovery_state.load(.acquire) != .idle) {
            return error.McpDiscoveryInProgress;
        }
        for (server_handles) |server| {
            try server_auth.loadStoredCredentials(self.alloc, server, .{
                .lifecycle_cancel_flag = server.cancellation(),
            });
        }
    }
    pub fn listServersAndTools(self: *McpRuntime, alloc: Allocator) ![]u8 {
        var snapshot = try self.snapshotHealth(alloc, operation_control.monotonicMillis(io_mod.getIo()));
        defer snapshot.deinit(alloc);
        return health.render(alloc, snapshot);
    }
    pub fn listResources(
        self: *McpRuntime,
        alloc: Allocator,
        server_name: []const u8,
        include_templates: bool,
        cancel_flag: ?*std.atomic.Value(bool),
        access: tool_mcp_runtime.Access,
    ) !ResourceCatalogResult {
        var operation_access = try OperationAccessGuard.init(
            self.alloc,
            access,
            self.generation,
        );
        defer operation_access.deinit();
        try operation_access.authorize(.{ .feature_server = server_name });
        const server = self.acquireServer(server_name) orelse return error.McpServerNotFound;
        defer server.lifetime.release(io_mod.getIo());
        const deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{
            .clock = .awake,
            .raw = .fromMilliseconds(server.config.operation_timeout_ms),
        });
        try awaitFeatureServer(self, server, deadline, cancel_flag);
        return feature_operations.listResources(self.featureCatalogs(), alloc, server, deadline, include_templates, cancel_flag, access);
    }
    pub fn listPrompts(
        self: *McpRuntime,
        alloc: Allocator,
        server_name: []const u8,
        cancel_flag: ?*std.atomic.Value(bool),
        access: tool_mcp_runtime.Access,
    ) !PromptCatalogResult {
        var operation_access = try OperationAccessGuard.init(
            self.alloc,
            access,
            self.generation,
        );
        defer operation_access.deinit();
        try operation_access.authorize(.{ .feature_server = server_name });
        const server = self.acquireServer(server_name) orelse return error.McpServerNotFound;
        defer server.lifetime.release(io_mod.getIo());
        const deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{
            .clock = .awake,
            .raw = .fromMilliseconds(server.config.operation_timeout_ms),
        });
        try awaitFeatureServer(self, server, deadline, cancel_flag);
        return feature_operations.listPrompts(self.featureCatalogs(), alloc, server, deadline, cancel_flag, access);
    }
    pub fn readResource(
        self: *McpRuntime,
        alloc: Allocator,
        server_name: []const u8,
        uri: []const u8,
        options: FeatureCallOptions,
    ) !ResourceReadResult {
        var operation_access = try OperationAccessGuard.init(
            self.alloc,
            options.access,
            self.generation,
        );
        defer operation_access.deinit();
        try operation_access.authorize(.{ .feature_server = server_name });
        const server = self.acquireServer(server_name) orelse return error.McpServerNotFound;
        defer server.lifetime.release(io_mod.getIo());
        const deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{
            .clock = .awake,
            .raw = .fromMilliseconds(server.config.operation_timeout_ms),
        });
        try awaitFeatureServer(self, server, deadline, options.cancel_flag);
        return feature_operations.readResource(self.featureCatalogs(), alloc, server, deadline, uri, options);
    }
    pub fn getPrompt(
        self: *McpRuntime,
        alloc: Allocator,
        server_name: []const u8,
        name: []const u8,
        arguments_json: []const u8,
        options: FeatureCallOptions,
    ) !PromptGetResult {
        var operation_access = try OperationAccessGuard.init(
            self.alloc,
            options.access,
            self.generation,
        );
        defer operation_access.deinit();
        try operation_access.authorize(.{ .feature_server = server_name });
        const server = self.acquireServer(server_name) orelse return error.McpServerNotFound;
        defer server.lifetime.release(io_mod.getIo());
        const deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{
            .clock = .awake,
            .raw = .fromMilliseconds(server.config.operation_timeout_ms),
        });
        try awaitFeatureServer(self, server, deadline, options.cancel_flag);
        return feature_operations.getPrompt(self.featureCatalogs(), alloc, server, deadline, name, arguments_json, options);
    }
    pub fn completePromptArgument(
        self: *McpRuntime,
        alloc: Allocator,
        server_name: []const u8,
        prompt_name: []const u8,
        argument: completion_feature.Argument,
        context_arguments: []const completion_feature.Argument,
        cancel_flag: ?*std.atomic.Value(bool),
        access: tool_mcp_runtime.Access,
    ) !CompletionResult {
        return completeFeatureArgument(
            self,
            alloc,
            server_name,
            .{ .prompt = prompt_name },
            argument,
            context_arguments,
            cancel_flag,
            access,
        );
    }
    pub fn completeResourceTemplateArgument(
        self: *McpRuntime,
        alloc: Allocator,
        server_name: []const u8,
        uri_template: []const u8,
        argument: completion_feature.Argument,
        context_arguments: []const completion_feature.Argument,
        cancel_flag: ?*std.atomic.Value(bool),
        access: tool_mcp_runtime.Access,
    ) !CompletionResult {
        return completeFeatureArgument(
            self,
            alloc,
            server_name,
            .{ .resource_template = uri_template },
            argument,
            context_arguments,
            cancel_flag,
            access,
        );
    }
    pub fn callFeatureForModel(
        self: *McpRuntime,
        alloc: Allocator,
        request: tool_mcp_runtime.FeatureRequest,
        options: tool_mcp_runtime.FeatureCallOptions,
    ) !tool_mcp_runtime.FeatureResult {
        var operation_access = try OperationAccessGuard.init(
            self.alloc,
            options.access,
            self.generation,
        );
        defer operation_access.deinit();
        try operation_access.authorize(.{ .feature_server = request.server_name });
        var images: []types.ToolImage = &.{};
        errdefer types.freeToolImages(alloc, images);
        const model_output = self.renderFeatureModelOutput(
            alloc,
            request,
            options,
            &images,
        ) catch |err| switch (err) {
            error.McpResourcesUnsupported, error.McpPromptsUnsupported => try renderUnsupportedForModel(
                alloc,
                request.action,
                request.server_name,
            ),
            else => return err,
        };
        errdefer mem_utils.free(alloc, model_output);
        if (model_output.len > options.output_limit_bytes) {
            return error.McpFeatureOutputLimitExceeded;
        }
        try operation_access.refresh();
        try operation_access.authorize(.{ .feature_server = request.server_name });
        return .{ .model_output = model_output, .images = images };
    }
    fn renderFeatureModelOutput(
        self: *McpRuntime,
        alloc: Allocator,
        request: tool_mcp_runtime.FeatureRequest,
        options: tool_mcp_runtime.FeatureCallOptions,
        images: *[]types.ToolImage,
    ) ![]u8 {
        return switch (request.action) {
            .resource_list, .resource_templates => output: {
                var result = try self.listResources(
                    alloc,
                    request.server_name,
                    request.action == .resource_templates,
                    options.cancel_flag,
                    options.access,
                );
                defer result.deinit(alloc);
                break :output try renderResourceCatalogForModel(
                    alloc,
                    request.action,
                    request.server_name,
                    result,
                );
            },
            .resource_read => output: {
                var protocol_diagnostic: ?[]u8 = null;
                defer if (protocol_diagnostic) |diagnostic| alloc.free(diagnostic);
                var result = self.readResource(
                    alloc,
                    request.server_name,
                    request.identity,
                    .{
                        .cancel_flag = options.cancel_flag,
                        .input_responder = options.input_responder,
                        .access = options.access,
                        .protocol_diagnostic = &protocol_diagnostic,
                    },
                ) catch |err| {
                    if (err == error.McpProtocolError) {
                        if (protocol_diagnostic) |diagnostic| {
                            protocol_diagnostic = null;
                            break :output diagnostic;
                        }
                    }
                    return err;
                };
                defer result.deinit(alloc);
                images.* = try feature_result.resourceImages(alloc, result);
                break :output try renderResourceReadForModel(alloc, result);
            },
            .prompt_list => output: {
                var result = try self.listPrompts(
                    alloc,
                    request.server_name,
                    options.cancel_flag,
                    options.access,
                );
                defer result.deinit(alloc);
                break :output try renderPromptCatalogForModel(
                    alloc,
                    request.server_name,
                    result,
                );
            },
            .prompt_get => output: {
                var protocol_diagnostic: ?[]u8 = null;
                defer if (protocol_diagnostic) |diagnostic| alloc.free(diagnostic);
                var result = self.getPrompt(
                    alloc,
                    request.server_name,
                    request.identity,
                    request.arguments_json,
                    .{
                        .cancel_flag = options.cancel_flag,
                        .input_responder = options.input_responder,
                        .access = options.access,
                        .protocol_diagnostic = &protocol_diagnostic,
                    },
                ) catch |err| {
                    if (err == error.McpProtocolError) {
                        if (protocol_diagnostic) |diagnostic| {
                            protocol_diagnostic = null;
                            break :output diagnostic;
                        }
                    }
                    return err;
                };
                defer result.deinit(alloc);
                images.* = try feature_result.promptImages(alloc, result);
                break :output try renderPromptGetForModel(alloc, result);
            },
            .prompt_complete, .resource_complete => output: {
                const context_arguments = try alloc.alloc(
                    completion_feature.Argument,
                    request.context_arguments.len,
                );
                defer alloc.free(context_arguments);
                for (request.context_arguments, 0..) |argument, index| {
                    context_arguments[index] = .{ .name = argument.name, .value = argument.value };
                }
                const argument = completion_feature.Argument{
                    .name = request.argument_name,
                    .value = request.value,
                };
                var result = if (request.action == .prompt_complete)
                    try self.completePromptArgument(
                        alloc,
                        request.server_name,
                        request.identity,
                        argument,
                        context_arguments,
                        options.cancel_flag,
                        options.access,
                    )
                else
                    try self.completeResourceTemplateArgument(
                        alloc,
                        request.server_name,
                        request.identity,
                        argument,
                        context_arguments,
                        options.cancel_flag,
                        options.access,
                    );
                defer result.deinit(alloc);
                break :output try renderCompletionForModel(
                    alloc,
                    request.action,
                    request,
                    result,
                );
            },
        };
    }
};

const renderResourceCatalogForModel = feature_result.renderResourceCatalogForModel;
const renderUnsupportedForModel = feature_result.renderUnsupportedForModel;
const renderResourceReadForModel = feature_result.renderResourceReadForModel;
const renderPromptCatalogForModel = feature_result.renderPromptCatalogForModel;
const renderPromptGetForModel = feature_result.renderPromptGetForModel;
const renderCompletionForModel = feature_result.renderCompletionForModel;

const currentAuthPartition = server_auth.currentAuthPartition;

fn connectServerCancellable(
    runtime: *McpRuntime,
    server: *McpServer,
    used_tool_names: *tool_names.Registry,
    cancel_requested: *std.atomic.Value(bool),
    timeout_override: ?std.Io.Duration,
) !void {
    const now = std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake);
    const control = (connection_control.Control{
        .deadline = startupDeadline(now, server.config.startup_timeout_ms, timeout_override),
        .cancel_flag = cancel_requested,
        .lifecycle_cancel_flag = server.cancellation(),
    }).withStartupSpan(now, server.config.startup_timeout_ms);
    return server_transport.start(
        runtime.alloc,
        runtime.tool_registry,
        server,
        used_tool_names,
        control,
    ) catch |err| switch (err) {
        error.McpRequestTimedOut => error.McpConnectionTimedOut,
        else => err,
    };
}

fn parseAndStoreTools(
    alloc: Allocator,
    server: *McpServer,
    tool_registry: tool_dispatch.Registry,
    response: []const u8,
    used_tool_names: *tool_names.Registry,
) !void {
    return parseAndStoreToolsForProtocol(alloc, server, tool_registry, response, used_tool_names, .legacy);
}

fn parseAndStoreToolsForProtocol(
    alloc: Allocator,
    server: *McpServer,
    tool_registry: tool_dispatch.Registry,
    response: []const u8,
    used_tool_names: *tool_names.Registry,
    protocol: StdioProtocol,
) !void {
    const received_at_ms = operation_control.monotonicMillis(io_mod.getIo());
    var page = tools_feature.parseListPage(
        alloc,
        response,
        featureProtocol(protocol),
        .{},
    ) catch |err| {
        server.setFailed(alloc, @errorName(err));
        return err;
    };
    defer page.deinit(alloc);
    var builder = tools_feature.CatalogBuilder.init(alloc, featureProtocol(protocol));
    defer builder.deinit(alloc);
    try builder.appendPage(alloc, &page, received_at_ms, .{});
    var catalog = try builder.finish(alloc);
    defer catalog.deinit(alloc);
    try tool_catalog.install(
        alloc,
        server,
        tool_registry,
        catalog,
        used_tool_names,
        protocol,
        null,
    );
}

const operationDeadline = server_connection.operationDeadline;

fn handleLegacyCompletionNotification(
    raw_context: *anyopaque,
    source: tool_subscription.NotificationSource,
    value: std.json.Value,
) void {
    const runtime: *McpRuntime = @ptrCast(@alignCast(raw_context));
    routeLegacyCompletionNotification(runtime, source, value);
}

fn routeLegacyCompletionNotification(
    runtime: *McpRuntime,
    source: tool_subscription.NotificationSource,
    value: std.json.Value,
) void {
    const notification = elicitation.classifyLegacyUrlCompletionNotification(value, .{}) orelse return;
    const sink = runtime.completions.sink;
    const publication = publication: {
        runtime.catalog_mutex.lockSharedUncancelable(io_mod.getIo());
        defer runtime.catalog_mutex.unlockShared(io_mod.getIo());
        runtime.completions.legacy_url_waiter_mutex.lockUncancelable(io_mod.getIo());
        defer runtime.completions.legacy_url_waiter_mutex.unlock(io_mod.getIo());
        const completion = LegacyUrlWireCompletionIdentity{
            .server_name = source.server_name,
            .elicitation_id = notification.elicitation_id,
            .runtime_generation = runtime.completions.runtime_generation,
            .connection_generation = source.connection_generation,
            .client_generation = source.client_generation,
            .auth_generation = source.auth_generation,
        };
        switch (runtime.legacyCompletionSourceStateLocked(
            source.server_name,
            runtime.completions.runtime_generation,
            source.connection_generation,
            source.client_generation,
            source.auth_generation,
        )) {
            .stale => break :publication null,
            .logout_fenced => {
                runtime.completions.journalEarlyLegacyUrlCompletionLocked(completion, true);
                break :publication null;
            },
            .current => {},
        }
        const recorded = runtime.completions.recordLegacyUrlCompletionFromWireLocked(completion);
        if (recorded) runtime.completions.markWireLegacyUrlCompletionHandledLocked(completion);
        const consumer = sink orelse {
            if (!recorded) runtime.completions.journalEarlyLegacyUrlCompletionLocked(completion, false);
            break :publication null;
        };
        break :publication switch (consumer.consume(consumer.context, .{
            .server_name = completion.server_name,
            .elicitation_id = completion.elicitation_id,
            .runtime_generation = completion.runtime_generation,
            .connection_generation = completion.connection_generation,
            .client_generation = completion.client_generation,
            .auth_generation = completion.auth_generation,
        })) {
            .missing => missing: {
                if (!recorded) runtime.completions.journalEarlyLegacyUrlCompletionLocked(completion, false);
                break :missing null;
            },
            .consumed => |id| consumed: {
                if (!recorded) runtime.completions.markWireLegacyUrlCompletionHandledLocked(completion);
                break :consumed id;
            },
        };
    };
    if (publication) |id| sink.?.publish(sink.?.context, id);
}

const authorizePendingChallengeIfAutomated = server_auth.authorizePendingChallengeIfAutomated;

const CatalogAuthWitness = tool_catalog.CatalogAuthWitness;
const catalogAuthWitness = tool_catalog.catalogAuthWitness;
const validateCatalogAuthWitness = tool_catalog.validateCatalogAuthWitness;
const validateCatalogAuthWitnesses = tool_catalog.validateCatalogAuthWitnesses;

fn checkAllocateToolNameCollisionAllocFailures(alloc: Allocator) !void {
    var used = tool_names.Registry.init(alloc);
    defer used.deinit();
    const existing = try used.name(alloc, .{}, "a/b", "c");
    defer alloc.free(existing);
    const name = try used.name(alloc, .{}, "a b", "c");
    defer alloc.free(name);
    try std.testing.expectEqualStrings("mcp_a_b_c_2", name);
}

fn shellMcpConfigForTest(alloc: Allocator, name: []const u8, script: []const u8) !McpServerConfig {
    const owned_name = try alloc.dupe(u8, name);
    errdefer alloc.free(owned_name);
    const command = try alloc.dupe(u8, "sh");
    errdefer alloc.free(command);
    const args = try alloc.alloc([]const u8, 2);
    errdefer alloc.free(args);
    args[0] = try alloc.dupe(u8, "-c");
    errdefer alloc.free(args[0]);
    args[1] = try alloc.dupe(u8, script);
    errdefer alloc.free(args[1]);
    const env = try alloc.alloc(mcp_contract.McpEnvVar, 1);
    errdefer alloc.free(env);
    const key = try alloc.dupe(u8, protocol_negotiation.protocol_version_environment);
    errdefer alloc.free(key);
    const value = try alloc.dupe(u8, modern_protocol_version);
    env[0] = .{ .key = key, .value = value };
    return .{
        .env = env,
        .name = owned_name,
        .command = command,
        .args = args,
    };
}

fn shellMcpConfigWithModeForTest(
    alloc: Allocator,
    name: []const u8,
    script: []const u8,
    mode: []const u8,
) !McpServerConfig {
    var config = try shellMcpConfigForTest(alloc, name, script);
    errdefer config.deinit(alloc);
    const args = try alloc.alloc([]const u8, 3);
    errdefer alloc.free(args);
    args[0] = config.args[0];
    args[1] = config.args[1];
    args[2] = try alloc.dupe(u8, mode);
    errdefer alloc.free(args[2]);
    alloc.free(config.args);
    config.args = args;
    return config;
}

const resource_resolution_shell_server =
    \\mode=$0
    \\while IFS= read -r line; do
    \\  id=${line#*'"id":'}
    \\  id=${id%%,*}
    \\  case "$line" in
    \\    *'"method":"server/discover"'*)
    \\      printf '%s\n' '{"jsonrpc":"2.0","id":0,"result":{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{},"resources":{}}}}'
    \\      ;;
    \\    *'"method":"tools/list"'*)
    \\      printf '{"jsonrpc":"2.0","id":%s,"result":{"resultType":"complete","ttlMs":60000,"tools":[]}}\n' "$id"
    \\      ;;
    \\    *'"method":"resources/list"'*)
    \\      if [ "$mode" = exact ]; then
    \\        printf '{"jsonrpc":"2.0","id":%s,"result":{"resultType":"complete","ttlMs":60000,"resources":[{"uri":"memory://exact","name":"exact"}]}}\n' "$id"
    \\      else
    \\        printf '{"jsonrpc":"2.0","id":%s,"result":{"resultType":"complete","ttlMs":60000,"resources":[]}}\n' "$id"
    \\      fi
    \\      ;;
    \\    *'"method":"resources/templates/list"'*)
    \\      case "$mode" in
    \\        exact) exit 7 ;;
    \\        invalid) printf '{"jsonrpc":"2.0","id":%s,"result":{"resultType":"complete","nextCursor":"","resourceTemplates":[]}}\n' "$id" ;;
    \\        cancel) sleep 1; printf '{"jsonrpc":"2.0","id":%s,"result":{"resultType":"complete","resourceTemplates":[]}}\n' "$id" ;;
    \\        missing) printf '{"jsonrpc":"2.0","id":%s,"result":{"resultType":"complete","ttlMs":60000,"resourceTemplates":[]}}\n' "$id" ;;
    \\        *) exit 9 ;;
    \\      esac
    \\      ;;
    \\    *'"method":"notifications/cancelled"'*)
    \\      ;;
    \\    *'"method":"resources/read"'*'memory://exact'*)
    \\      if [ "$mode" != exact ]; then exit 8; fi
    \\      printf '{"jsonrpc":"2.0","id":%s,"result":{"resultType":"complete","contents":[{"uri":"memory://exact","text":"exact-resource"}]}}\n' "$id"
    \\      ;;
    \\    *'"method":"resources/read"'*)
    \\      exit 8
    \\      ;;
    \\    *)
    \\      exit 3
    \\      ;;
    \\  esac
    \\done
;

fn acceptResourceInputForTest(
    context: *anyopaque,
    alloc: Allocator,
    origin: tool_mcp_runtime.InputOrigin,
    required: tool_mcp_runtime.InputRequired,
) anyerror![]const u8 {
    const calls: *usize = @ptrCast(@alignCast(context));
    calls.* += 1;
    if (std.mem.find(u8, required.input_requests_json, "confirm") == null or
        required.request_state_json == null)
    {
        return error.TestUnexpectedResult;
    }
    if (!std.mem.eql(u8, origin.server_name, "mrtr-cache") or
        origin.operation != .resources_read)
    {
        return error.TestUnexpectedResult;
    }
    return alloc.dupe(u8, "{\"confirm\":{\"action\":\"accept\",\"content\":{\"confirmed\":true}}}");
}

fn expectResourceText(result: ResourceReadResult, expected: []const u8) !void {
    try std.testing.expectEqual(@as(usize, 1), result.contents.len);
    switch (result.contents[0].data) {
        .text => |text| try std.testing.expectEqualStrings(expected, text),
        .blob => return error.TestUnexpectedResult,
    }
}

fn expectTestProcessExited(pid: i32) !void {
    for (0..200) |_| {
        std.posix.kill(pid, @enumFromInt(0)) catch |err| switch (err) {
            error.ProcessNotFound => return,
            else => {},
        };
        if (builtin.os.tag == .linux and testProcessIsZombie(pid)) return;
        io_mod.sleep(10 * std.time.ns_per_ms);
    }
    return error.TestProcessStillRunning;
}

fn testProcessIsZombie(pid: i32) bool {
    var path_buf: [64]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "/proc/{d}/status", .{pid}) catch return false;
    var file = std.Io.Dir.openFileAbsolute(io_mod.getIo(), path, .{}) catch return false;
    defer file.close(io_mod.getIo());
    var reader_buf: [512]u8 = undefined;
    var status_buf: [512]u8 = undefined;
    var reader = file.reader(io_mod.getIo(), &reader_buf);
    const read_len = reader.interface.readSliceShort(&status_buf) catch return false;
    return std.mem.find(u8, status_buf[0..read_len], "\nState:\tZ") != null;
}

fn resourceTemplateSnapshotServerForTest(
    templates: []resources_feature.Template,
) McpServer {
    const digest = catalog_freshness.authIdentity(&.{});
    const template_metadata = catalog_freshness.SnapshotMetadata{
        .key = catalog_freshness.authPartition(.public, digest),
        .connection_generation = 0,
        .catalog_generation = 1,
        .fetched_at_ms = 1,
        .expires_at_ms = std.math.maxInt(u64),
        .scope = .public,
        .content_digest = digest,
    };
    return .{
        .config = .{ .name = "allocation-fixture" },
        .resource_catalog = .{
            .catalog = .{
                .items = &.{},
                .fetched_at_ms = 1,
                .expires_at_ms = std.math.maxInt(u64),
                .cache_scope = .public,
            },
            .metadata = catalog_freshness.SnapshotMetadata{
                .key = catalog_freshness.authPartition(.public, digest),
                .connection_generation = 0,
                .catalog_generation = 1,
                .fetched_at_ms = 1,
                .expires_at_ms = std.math.maxInt(u64),
                .scope = .public,
                .content_digest = digest,
            },
            .available = true,
        },
        .resource_template_catalog = .{
            .catalog = .{
                .items = templates,
                .fetched_at_ms = 1,
                .expires_at_ms = std.math.maxInt(u64),
                .cache_scope = .public,
            },
            .metadata = template_metadata,
            .available = true,
        },
    };
}

fn resourceReadPublicationServerForTest(
    descriptors: []resources_feature.Descriptor,
) McpServer {
    const digest = catalog_freshness.authIdentity(&.{});
    const metadata = catalog_freshness.SnapshotMetadata{
        .key = catalog_freshness.authPartition(.public, digest),
        .connection_generation = 1,
        .catalog_generation = 1,
        .fetched_at_ms = 1,
        .expires_at_ms = std.math.maxInt(u64),
        .scope = .public,
        .content_digest = digest,
    };
    return .{
        .config = .{ .name = "resource-read-publication" },
        .connection_generation = 1,
        .stdio_protocol = .modern,
        .negotiated_protocol_version = modern_protocol_version,
        .resource_catalog = .{
            .catalog = .{
                .items = descriptors,
                .fetched_at_ms = 1,
                .expires_at_ms = std.math.maxInt(u64),
                .cache_scope = .public,
            },
            .metadata = metadata,
            .available = true,
        },
    };
}

fn resourceReadPublicationSnapshotForTest(
    server: *const McpServer,
) FeatureIdentitySnapshot {
    return .{
        .server_name = @constCast(server.config.name),
        .identity = @constCast("memory://owned"),
        .kind = .resource,
        .auth_partition = server.resource_catalog.metadata.?.key,
        .connection_generation = server.connection_generation,
        .catalog_generation = server.resource_catalog.metadata.?.catalog_generation,
    };
}

fn fetchedResourceReadForTest(
    alloc: Allocator,
    cache_eligible: bool,
) !FetchedResourceRead {
    const contents = try alloc.alloc(resources_feature.ResourceContent, 1);
    errdefer alloc.free(contents);
    const uri = try alloc.dupe(u8, "memory://owned");
    errdefer alloc.free(uri);
    const text = try alloc.dupe(u8, "owned contents");
    contents[0] = .{ .uri = uri, .data = .{ .text = text } };
    return .{
        .result = .{
            .contents = contents,
            .cache = .{ .ttl_ms = 60_000, .ttl_present = true, .scope = .public },
            .cache_eligible = cache_eligible,
        },
        .auth_identity = null,
        .received_at_ms = 1,
    };
}

fn deinitResourceReadCacheForTest(server: *McpServer, alloc: Allocator) void {
    for (server.resource_read_cache.items) |*entry| entry.deinit(alloc);
    server.resource_read_cache.deinit(alloc);
    server.resource_read_cache = .empty;
}

fn checkResourceReadFinishAllocationFailures(
    alloc: Allocator,
    cache_eligible: bool,
) !void {
    var descriptors = [_]resources_feature.Descriptor{.{
        .uri = @constCast("memory://owned"),
        .name = @constCast("owned"),
    }};
    var server = resourceReadPublicationServerForTest(&descriptors);
    defer deinitResourceReadCacheForTest(&server, alloc);
    var runtime = McpRuntime.init(alloc);
    defer runtime.deinit();
    const snapshot = resourceReadPublicationSnapshotForTest(&server);
    const fetched = try fetchedResourceReadForTest(alloc, cache_eligible);
    var result = try feature_operations.finishFetchedResourceRead(
        runtime.featureCatalogs(),
        alloc,
        &server,
        &snapshot,
        "memory://owned",
        fetched,
        std.Io.Clock.Timestamp.fromNow(std.testing.io, .{
            .clock = .awake,
            .raw = .fromSeconds(1),
        }),
        null,
        .unrestricted,
    );
    defer result.deinit(alloc);
    try std.testing.expectEqual(
        @as(usize, @intFromBool(cache_eligible)),
        server.resource_read_cache.items.len,
    );
    try expectResourceText(result, "owned contents");
}

fn checkResourceSnapshotWithTemplatesAllocationFailures(alloc: Allocator) !void {
    var templates = [_]resources_feature.Template{.{
        .uri_template = @constCast("memory://{value}"),
        .name = @constCast("value"),
    }};
    var server = resourceTemplateSnapshotServerForTest(&templates);
    var runtime = McpRuntime.init(std.testing.allocator);
    defer runtime.deinit();
    const deadline = std.Io.Clock.Timestamp.fromNow(std.testing.io, .{
        .clock = .awake,
        .raw = .fromSeconds(1),
    });
    var snapshot = try feature_snapshot.snapshotResourceIdentityWithTemplates(
        &runtime.catalog_mutex,
        alloc,
        &server,
        "memory://accepted",
        deadline,
        null,
    );
    defer snapshot.deinit(alloc);
    try std.testing.expectEqualStrings("memory://accepted", snapshot.requested_uri.?);
}

fn checkModelCatalogSnapshotAllocationFailures(alloc: Allocator) !void {
    var runtime = McpRuntime.init(std.testing.allocator);
    defer runtime.deinit();
    try runtime.addServer(.{
        .name = try std.testing.allocator.dupe(u8, "one"),
        .command = try std.testing.allocator.dupe(u8, "fixture"),
        .enabled = false,
    });
    try runtime.addServer(.{
        .name = try std.testing.allocator.dupe(u8, "two"),
        .command = try std.testing.allocator.dupe(u8, "fixture"),
        .enabled = false,
    });
    runtime.discovery_state.store(.complete, .release);
    for (runtime.servers.items) |server| server.state.store(.disabled, .release);
    var snapshot = try runtime.snapshotModelCatalog(alloc, .{}, false);
    snapshot.deinit(alloc);
}

fn checkHealthSnapshotAllocationFailures(alloc: Allocator) !void {
    var runtime = McpRuntime.init(std.testing.allocator);
    defer runtime.deinit();
    try runtime.addServer(.{
        .name = try std.testing.allocator.dupe(u8, "server"),
        .command = try std.testing.allocator.dupe(u8, "fixture"),
        .enabled = false,
    });
    var snapshot = try runtime.snapshotHealth(alloc, 42);
    defer snapshot.deinit(alloc);
}

fn checkToolSnapshotBuildAllocationFailures(alloc: Allocator) !void {
    var used = tool_names.Registry.init(alloc);
    defer used.deinit();
    const server = McpServer{
        .config = .{ .name = "snapshot", .transport = .http, .url = "https://example.test/mcp" },
    };
    const protocol_tools = [_]tools_feature.Tool{.{
        .name = @constCast("echo"),
        .title = @constCast("Echo"),
        .description = @constCast("Echo input"),
        .input_schema_json = @constCast("{\"type\":\"object\"}"),
        .output_schema_json = @constCast("{\"type\":\"object\"}"),
        .icons_json = @constCast("[]"),
        .annotations_json = @constCast("{}"),
        .metadata_json = @constCast("{}"),
    }};
    var snapshot = try tool_catalog.prepare(
        alloc,
        &server,
        .{},
        &protocol_tools,
        &used,
        .modern,
    );
    defer snapshot.deinit(alloc);
}

fn checkCursorReplacementAllocationFailures(alloc: Allocator) !void {
    var cursor: ?[]u8 = null;
    defer if (cursor) |value| alloc.free(value);
    cursor = try alloc.dupe(u8, "first");
    try replaceOwnedCursor(alloc, &cursor, "second");
    try std.testing.expectEqualStrings("second", cursor.?);
}

fn checkServerDiagnosticSnapshotAllocationFailures(alloc: Allocator) !void {
    var runtime = McpRuntime.init(alloc);
    defer runtime.servers.deinit(alloc);
    var server = McpServer{
        .config = .{ .name = "fixture", .command = "fixture-command" },
        .state = .init(.failed),
    };
    server.last_error = try alloc.dupe(u8, "fixture-error");
    defer alloc.free(server.last_error.?);
    try runtime.servers.append(alloc, &server);
    runtime.discovery_state.store(.complete, .release);
    var snapshot = try runtime.snapshotServerDiagnostics(alloc);
    defer snapshot.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 1), snapshot.items.len);
    try std.testing.expectEqualStrings("fixture", snapshot.items[0].name);
    try std.testing.expectEqualStrings("fixture-error", snapshot.items[0].last_error.?);
}

fn checkAccessSnapshotAllocationFailures(alloc: Allocator) !void {
    var runtime = McpRuntime.init(std.testing.allocator);
    defer runtime.deinit();
    try runtime.addServer(.{
        .name = try std.testing.allocator.dupe(u8, "fixture"),
        .command = try std.testing.allocator.dupe(u8, "cmd"),
    });
    runtime.servers.items[0].state.store(.ready, .release);
    var used = tool_names.Registry.init(std.testing.allocator);
    defer used.deinit();
    const response =
        \\{"jsonrpc":"2.0","id":1,"result":{"tools":[{"name":"echo","inputSchema":{"type":"object"}}]}}
    ;
    try parseAndStoreTools(
        std.testing.allocator,
        runtime.servers.items[0],
        .{},
        response,
        &used,
    );
    var view = try runtime.snapshotAccessView(alloc, "child", "parent", .{}, true);
    defer view.deinit(alloc);
}

fn checkConfigurationReloadAllocationFailures(alloc: Allocator) !void {
    var runtime = McpRuntime.init(alloc);
    defer runtime.deinit();
    {
        var config = try shellMcpConfigForTest(alloc, "previous", "exit 1");
        errdefer config.deinit(alloc);
        config.enabled = false;
        try runtime.addServer(config);
    }
    var candidate = McpRuntime.init(alloc);
    defer candidate.deinit();
    {
        var config = try shellMcpConfigForTest(alloc, "candidate", "exit 1");
        errdefer config.deinit(alloc);
        config.enabled = false;
        try candidate.addServer(config);
    }
    var cancel = std.atomic.Value(bool).init(false);
    try std.testing.expectEqual(@as(?[]u8, null), try runtime.reconcile(&candidate, &cancel, false));
}

const boundedEncodedScalar = tool_search.boundedEncodedScalar;
const renderAuthenticationRequired = tool_search.renderAuthenticationRequired;
const renderServerFailure = tool_search.renderServerFailure;

const digestResources = feature_catalog_runtime.digestResources;

const digestResourceTemplates = feature_catalog_runtime.digestResourceTemplates;

const digestPrompts = feature_catalog_runtime.digestPrompts;

const replaceOwnedCursor = feature_catalog_runtime.replaceOwnedCursor;

const FetchedResourceRead = feature_operations.FetchedResourceRead;

const mcpResponseFrameCap = tool_operations.Operations.mcpResponseFrameCap;

const terminalOutcomeForCallStatus = tool_operations.Operations.terminalOutcomeForCallStatus;

const handleMcpResponseFrameTooLarge = tool_operations.Operations.handleMcpResponseFrameTooLarge;

const LegacyElicitationContext = legacy_elicitation_runtime.Context;

test "a changed server stops before a replacement starts" {
    const alloc = std.testing.allocator;
    var runtime = McpRuntime.init(alloc);
    defer runtime.deinit();
    const old_config = McpServerConfig{
        .name = try alloc.dupe(u8, "same"),
        .command = try alloc.dupe(u8, "old-command"),
        .enabled = false,
    };
    try runtime.addServer(old_config);
    const old_server = runtime.servers.items[0];
    old_server.state.store(.ready, .release);
    try std.testing.expect(old_server.lifetime.acquire(io_mod.getIo()));
    var released = false;
    defer if (!released) old_server.lifetime.release(io_mod.getIo());
    var candidate = McpRuntime.init(alloc);
    defer candidate.deinit();
    try candidate.addServer(.{
        .name = try alloc.dupe(u8, "same"),
        .command = try alloc.dupe(u8, "new-command"),
        .enabled = false,
    });
    var cancel = std.atomic.Value(bool).init(false);
    const Thread = struct {
        runtime: *McpRuntime,
        candidate: *McpRuntime,
        cancel: *std.atomic.Value(bool),
        done: std.atomic.Value(bool) = .init(false),
        failure: ?anyerror = null,
        fn run(self: *@This()) void {
            _ = self.runtime.reconcile(self.candidate, self.cancel, false) catch |err| {
                self.failure = err;
            };
            self.done.store(true, .release);
        }
    };
    var thread_state = Thread{ .runtime = &runtime, .candidate = &candidate, .cancel = &cancel };
    const thread = try std.Thread.spawn(.{}, Thread.run, .{&thread_state});
    defer thread.join();
    io_mod.sleep(50 * std.time.ns_per_ms);
    try std.testing.expect(!thread_state.done.load(.acquire));
    old_server.lifetime.release(io_mod.getIo());
    released = true;
    for (0..200) |_| {
        if (thread_state.done.load(.acquire)) break;
        io_mod.sleep(std.time.ns_per_ms);
    }
    try std.testing.expect(thread_state.done.load(.acquire));
    try std.testing.expect(thread_state.failure == null);
}
