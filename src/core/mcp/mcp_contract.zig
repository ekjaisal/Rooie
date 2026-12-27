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

const Allocator = std.mem.Allocator;

pub const default_startup_timeout_ms: u32 = 30_000;
pub const default_operation_timeout_ms: u32 = 60_000;
pub const default_elicitation_timeout_ms: u32 = 30 * 60_000;
pub const default_restart_limit: u8 = 1;

pub const max_profile_config_warning_key_bytes: usize = 128;

pub const ProfileConfigWarningCause = enum {
    ignored_mcp_servers_alias,
    suspicious_server_key,
    suspicious_key_scan_indeterminate,
};

pub const ProfileConfigWarning = struct {
    cause: ProfileConfigWarningCause,
    key_bytes: [max_profile_config_warning_key_bytes]u8 = undefined,
    key_len: u16 = 0,
    additional_matches: usize = 0,
    pub fn init(
        cause: ProfileConfigWarningCause,
        key_value: ?[]const u8,
        additional_matches: usize,
    ) ProfileConfigWarning {
        var result = ProfileConfigWarning{
            .cause = cause,
            .additional_matches = additional_matches,
        };
        if (key_value) |value| {
            const len = @min(value.len, max_profile_config_warning_key_bytes);
            @memcpy(result.key_bytes[0..len], value[0..len]);
            result.key_len = @intCast(len);
        }
        return result;
    }
    pub fn key(self: *const ProfileConfigWarning) ?[]const u8 {
        return if (self.key_len == 0) null else self.key_bytes[0..self.key_len];
    }
};

pub const ProfileConfigDiagnostic = union(enum) {
    clear,
    warning: ProfileConfigWarning,
    failed: anyerror,
};

pub const InspectProfileConfigFn = *const fn (
    Allocator,
) error{OutOfMemory}!ProfileConfigDiagnostic;

pub const McpEnvVar = struct {
    key: []u8,
    value: []u8,
};

pub const McpHttpHeader = struct {
    name: []u8,
    value: []u8,
};

pub const McpHttpHeaderEnv = struct {
    name: []u8,
    env: []u8,
};

pub const McpAuthConfig = struct {
    resource: ?[]u8 = null,
    issuer: ?[]u8 = null,
    client_id: ?[]u8 = null,
    client_secret_env: ?[]u8 = null,
    client_metadata_url: ?[]u8 = null,
    scopes: [][]u8 = &.{},
    scopes_configured: bool = false,
    callback_port: ?u16 = null,
    pub fn deinit(self: *McpAuthConfig, alloc: Allocator) void {
        if (self.resource) |value| alloc.free(value);
        if (self.issuer) |value| alloc.free(value);
        if (self.client_id) |value| alloc.free(value);
        if (self.client_secret_env) |value| alloc.free(value);
        if (self.client_metadata_url) |value| alloc.free(value);
        freeOwnedStrings(alloc, self.scopes);
        self.* = .{};
    }
};

pub const Progress = struct {
    progress: f64,
    total: ?f64 = null,
    message: ?[]const u8 = null,
};

pub const ProgressSink = struct {
    context: *anyopaque,
    callback: *const fn (*anyopaque, Progress) void,
};

pub const NotificationSink = struct {
    context: *anyopaque,
    callback: *const fn (*anyopaque, std.json.Value) void,
};

pub const ResponseObserver = struct {
    context: *anyopaque,
    callback: *const fn (*anyopaque, Allocator, std.json.Value) anyerror!void,
};

pub const ServerRequestSink = struct {
    context: *anyopaque,
    prepare_callback: ?*const fn (*anyopaque, Allocator, []const u8) anyerror!void = null,
    callback: *const fn (*anyopaque, Allocator, []const u8) anyerror!void,
};

pub const TransportPrecommit = struct {
    context: *anyopaque,
    acquire_callback: *const fn (*anyopaque) anyerror!void,
    release_callback: *const fn (*anyopaque) void,
    acquired: bool = false,
    pub fn acquire(self: *TransportPrecommit) !void {
        if (self.acquired) return;
        try self.acquire_callback(self.context);
        self.acquired = true;
    }
    pub fn release(self: *TransportPrecommit) void {
        if (!self.acquired) return;
        self.acquired = false;
        self.release_callback(self.context);
    }
};

pub const McpTransport = enum { stdio, http, sse };

pub const ConfigSource = enum {
    profile,
    acp,
    workspace,
};

pub const ConfigScope = enum {
    profile,
    acp_session,
    workspace,
};

pub fn sourceAllowsScope(source: ConfigSource, scope: ConfigScope) bool {
    return switch (source) {
        .profile => scope == .profile,
        .acp => scope == .acp_session,
        .workspace => scope == .workspace,
    };
}

pub const WorkspaceAdmission = enum {
    pending,
    approved,
    rejected,
};

pub fn sourceAllowsWorkspaceAdmission(
    source: ConfigSource,
    admission: ?WorkspaceAdmission,
) bool {
    return switch (source) {
        .workspace => admission != null,
        .profile, .acp => admission == null,
    };
}

pub fn validateJsonRpcResponseEnvelope(value: std.json.Value) !void {
    if (value != .object) return error.McpInvalidJson;
    const object = value.object;
    const jsonrpc = object.get("jsonrpc") orelse return error.McpInvalidJson;
    if (jsonrpc != .string or !std.mem.eql(u8, jsonrpc.string, "2.0")) {
        return error.McpInvalidJson;
    }
    if (object.contains("result") == object.contains("error")) {
        return error.McpInvalidJson;
    }
}

pub const McpServerConfig = struct {
    name: []const u8,
    source: ConfigSource = .profile,
    scope: ConfigScope = .profile,
    required: bool = false,
    always_loaded: bool = false,
    acp_server_id: ?[]const u8 = null,
    transport: McpTransport = .stdio,
    command: ?[]const u8 = null,
    args: []const []const u8 = &.{},
    cwd: ?[]const u8 = null,
    url: ?[]const u8 = null,
    env: []McpEnvVar = &.{},
    headers: []McpHttpHeader = &.{},
    header_env: []McpHttpHeaderEnv = &.{},
    bearer_token_env: ?[]u8 = null,
    auth: ?McpAuthConfig = null,
    allow_stored_credentials: bool = false,
    enabled: bool = true,
    workspace_admission: ?WorkspaceAdmission = null,
    startup_timeout_ms: u32 = default_startup_timeout_ms,
    operation_timeout_ms: u32 = default_operation_timeout_ms,
    restart_limit: u8 = default_restart_limit,
    pub fn stdioCommand(self: *const McpServerConfig) error{McpInvalidServerConfig}![]const u8 {
        if (self.transport != .stdio) return error.McpInvalidServerConfig;
        const command = self.command orelse return error.McpInvalidServerConfig;
        if (command.len == 0) return error.McpInvalidServerConfig;
        return command;
    }
    pub fn remoteUrl(self: *const McpServerConfig) error{McpInvalidServerConfig}![]const u8 {
        if (self.transport == .stdio) return error.McpInvalidServerConfig;
        const url = self.url orelse return error.McpInvalidServerConfig;
        if (url.len == 0) return error.McpInvalidServerConfig;
        return url;
    }
    pub fn deinit(self: *McpServerConfig, alloc: Allocator) void {
        alloc.free(self.name);
        if (self.command) |command| alloc.free(command);
        freeOwnedStrings(alloc, self.args);
        if (self.cwd) |cwd| alloc.free(cwd);
        if (self.url) |url| alloc.free(url);
        if (self.acp_server_id) |server_id| alloc.free(server_id);
        freeEnvVars(alloc, self.env);
        freeHttpHeaders(alloc, self.headers);
        freeHttpHeaderEnv(alloc, self.header_env);
        if (self.bearer_token_env) |value| alloc.free(value);
        if (self.auth) |*auth| auth.deinit(alloc);
        self.* = undefined;
    }
};

pub fn freeOwnedStrings(alloc: Allocator, values: []const []const u8) void {
    if (values.len == 0) return;
    for (values) |value| alloc.free(value);
    alloc.free(values);
}

pub fn freeHttpHeaderEnv(alloc: Allocator, headers: []const McpHttpHeaderEnv) void {
    if (headers.len == 0) return;
    for (headers) |header| {
        alloc.free(header.name);
        alloc.free(header.env);
    }
    alloc.free(headers);
}

pub fn freeEnvVars(alloc: Allocator, vars: []const McpEnvVar) void {
    if (vars.len == 0) return;
    for (vars) |entry| {
        alloc.free(entry.key);
        alloc.free(entry.value);
    }
    alloc.free(vars);
}

pub fn freeHttpHeaders(alloc: Allocator, headers: []const McpHttpHeader) void {
    if (headers.len == 0) return;
    for (headers) |header| {
        alloc.free(header.name);
        alloc.free(header.value);
    }
    alloc.free(headers);
}
