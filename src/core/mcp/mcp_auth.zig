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
const debug_trace = @import("../shared/debug_trace.zig");
const io_mod = @import("../shared/io.zig");
const io_wait = @import("../shared/io_wait.zig");
const mem_utils = @import("../shared/mem_utils.zig");
const operation_control = @import("operation_control.zig");
const browser_callback = @import("../auth/browser_callback.zig");
const oauth = @import("../auth/oauth.zig");
const secret = @import("../auth/secret.zig");
const tls_verify = @import("../shared/tls_verify.zig");

const Allocator = std.mem.Allocator;
const Form = oauth.FormBody;
const percentEncode = oauth.percentEncode;
const queryValueAlloc = oauth.queryValueAlloc;

pub const max_document_bytes: usize = 256 * 1024;
pub const expiry_skew_ms: i64 = 60 * 1000;
pub const max_scope_reauthorizations: u8 = 2;
const request_timeout_seconds: i64 = 30;
const callback_io_timeout_seconds: i64 = 30;
const max_scope_tokens: usize = 64;
const max_scope_token_bytes: usize = 256;

pub const RefreshControl = struct {
    deadline: std.Io.Clock.Timestamp,
    cancel_flag: ?*std.atomic.Value(bool) = null,
    lifecycle_cancel_flag: ?*const std.atomic.Value(bool) = null,
    pub fn cancellation(self: RefreshControl) operation_control.CancellationSources {
        return .{
            .caller = self.cancel_flag,
            .runtime = self.lifecycle_cancel_flag,
        };
    }
};

pub const Challenge = struct {
    resource_metadata: ?[]u8 = null,
    scope: ?[]u8 = null,
    insufficient_scope: bool = false,
    pub fn deinit(self: *Challenge, alloc: Allocator) void {
        if (self.resource_metadata) |value| alloc.free(value);
        if (self.scope) |value| alloc.free(value);
        self.* = .{};
    }
    pub fn clone(self: Challenge, alloc: Allocator) !Challenge {
        const resource_metadata = if (self.resource_metadata) |value|
            try alloc.dupe(u8, value)
        else
            null;
        errdefer if (resource_metadata) |value| mem_utils.free(alloc, value);
        return .{
            .resource_metadata = resource_metadata,
            .scope = if (self.scope) |value| try alloc.dupe(u8, value) else null,
            .insufficient_scope = self.insufficient_scope,
        };
    }
};

pub const ClientConfig = struct {
    resource: ?[]const u8 = null,
    issuer: ?[]const u8 = null,
    client_id: ?[]const u8 = null,
    client_secret: ?[]const u8 = null,
    client_metadata_url: ?[]const u8 = null,
    scopes: []const []const u8 = &.{},
    scopes_configured: bool = false,
    callback_port: ?u16 = null,
};

pub const Credentials = struct {
    endpoint: []u8,
    resource: []u8,
    issuer: []u8,
    client_id: []u8,
    client_secret: ?[]u8 = null,
    access_token: []u8,
    refresh_token: ?[]u8 = null,
    scope: []u8,
    token_type: []u8,
    token_endpoint_auth_method: []u8,
    expires_at_ms: i64,
    authorization_endpoint: []u8,
    token_endpoint: []u8,
    revocation_endpoint: ?[]u8 = null,
    pub fn deinit(self: *Credentials, alloc: Allocator) void {
        alloc.free(self.endpoint);
        alloc.free(self.resource);
        alloc.free(self.issuer);
        alloc.free(self.client_id);
        if (self.client_secret) |value| secret.zeroAndFree(alloc, value);
        secret.zeroAndFree(alloc, self.access_token);
        if (self.refresh_token) |value| secret.zeroAndFree(alloc, value);
        alloc.free(self.scope);
        alloc.free(self.token_type);
        alloc.free(self.token_endpoint_auth_method);
        alloc.free(self.authorization_endpoint);
        alloc.free(self.token_endpoint);
        if (self.revocation_endpoint) |value| alloc.free(value);
        self.* = undefined;
    }
    pub fn needsRefresh(self: Credentials, now_ms: i64) bool {
        return self.expires_at_ms -| expiry_skew_ms <= now_ms;
    }
    pub fn clone(self: Credentials, alloc: Allocator) !Credentials {
        const endpoint = try alloc.dupe(u8, self.endpoint);
        errdefer mem_utils.free(alloc, endpoint);
        const resource = try alloc.dupe(u8, self.resource);
        errdefer mem_utils.free(alloc, resource);
        const issuer = try alloc.dupe(u8, self.issuer);
        errdefer mem_utils.free(alloc, issuer);
        const client_id = try alloc.dupe(u8, self.client_id);
        errdefer mem_utils.free(alloc, client_id);
        const client_secret = if (self.client_secret) |value|
            try alloc.dupe(u8, value)
        else
            null;
        errdefer if (client_secret) |value| secret.zeroAndFree(alloc, value);
        const access_token = try alloc.dupe(u8, self.access_token);
        errdefer secret.zeroAndFree(alloc, access_token);
        const refresh_token = if (self.refresh_token) |value|
            try alloc.dupe(u8, value)
        else
            null;
        errdefer if (refresh_token) |value| secret.zeroAndFree(alloc, value);
        const scope = try alloc.dupe(u8, self.scope);
        errdefer mem_utils.free(alloc, scope);
        const token_type = try alloc.dupe(u8, self.token_type);
        errdefer mem_utils.free(alloc, token_type);
        const auth_method = try alloc.dupe(u8, self.token_endpoint_auth_method);
        errdefer mem_utils.free(alloc, auth_method);
        const authorization_endpoint = try alloc.dupe(u8, self.authorization_endpoint);
        errdefer mem_utils.free(alloc, authorization_endpoint);
        const token_endpoint = try alloc.dupe(u8, self.token_endpoint);
        errdefer mem_utils.free(alloc, token_endpoint);
        const revocation_endpoint = if (self.revocation_endpoint) |value|
            try alloc.dupe(u8, value)
        else
            null;
        return .{
            .endpoint = endpoint,
            .resource = resource,
            .issuer = issuer,
            .client_id = client_id,
            .client_secret = client_secret,
            .access_token = access_token,
            .refresh_token = refresh_token,
            .scope = scope,
            .token_type = token_type,
            .token_endpoint_auth_method = auth_method,
            .expires_at_ms = self.expires_at_ms,
            .authorization_endpoint = authorization_endpoint,
            .token_endpoint = token_endpoint,
            .revocation_endpoint = revocation_endpoint,
        };
    }
};

pub const IssuerMismatchSource = enum {
    authorization_metadata,
    authorization_response,
};

pub const IssuerMismatch = struct {
    owner_alloc: Allocator,
    source: IssuerMismatchSource,
    expected: []u8,
    returned: []u8,
    pub fn init(
        alloc: Allocator,
        source: IssuerMismatchSource,
        expected: []const u8,
        returned: []const u8,
    ) !IssuerMismatch {
        const owned_expected = try alloc.dupe(u8, expected);
        errdefer mem_utils.free(alloc, owned_expected);
        return .{
            .owner_alloc = alloc,
            .source = source,
            .expected = owned_expected,
            .returned = try alloc.dupe(u8, returned),
        };
    }
    pub fn deinit(self: *IssuerMismatch) void {
        self.owner_alloc.free(self.expected);
        self.owner_alloc.free(self.returned);
        self.* = undefined;
    }
};

pub const AuthorizationResult = union(enum) {
    credentials: Credentials,
    issuer_mismatch: IssuerMismatch,
};

pub const AuthenticationResult = union(enum) {
    authenticated: struct {
        repaired_entries: usize = 0,
    },
    issuer_mismatch: IssuerMismatch,
    pub fn deinit(self: *AuthenticationResult) void {
        switch (self.*) {
            .authenticated => {},
            .issuer_mismatch => |*mismatch| mismatch.deinit(),
        }
        self.* = undefined;
    }
};

pub const AutomatedAuthorizationOptions = struct {
    endpoint: []const u8,
    challenge: Challenge,
    config: ClientConfig = .{},
    previous_scope: ?[]const u8 = null,
    cancel_flag: ?*const std.atomic.Value(bool) = null,
    lifecycle_cancel_flag: ?*const std.atomic.Value(bool) = null,
    fn cancellation(self: AutomatedAuthorizationOptions) operation_control.CancellationSources {
        return .{
            .caller = self.cancel_flag,
            .runtime = self.lifecycle_cancel_flag,
        };
    }
};

pub const OpenUrlFn = *const fn (
    ctx: ?*anyopaque,
    alloc: Allocator,
    url: []const u8,
) anyerror!bool;

pub const InteractiveAuthorizationOptions = struct {
    endpoint: []const u8,
    challenge: Challenge,
    config: ClientConfig = .{},
    previous_scope: ?[]const u8 = null,
    open_ctx: ?*anyopaque = null,
    open_url: OpenUrlFn,
    cancel_flag: ?*const std.atomic.Value(bool) = null,
    lifecycle_cancel_flag: ?*const std.atomic.Value(bool) = null,
};


pub const ResourceMetadata = struct {
    resource: []u8,
    authorization_servers: [][]u8,
    scopes_supported: [][]u8,
    pub fn deinit(self: *ResourceMetadata, alloc: Allocator) void {
        alloc.free(self.resource);
        freeStrings(alloc, self.authorization_servers);
        freeStrings(alloc, self.scopes_supported);
        self.* = undefined;
    }
};

pub const AuthorizationMetadata = struct {
    issuer: []u8,
    authorization_endpoint: []u8,
    token_endpoint: []u8,
    registration_endpoint: ?[]u8,
    revocation_endpoint: ?[]u8,
    scopes_supported: [][]u8,
    grant_types_supported: [][]u8,
    token_endpoint_auth_methods_supported: [][]u8,
    code_challenge_methods_supported: [][]u8,
    client_id_metadata_document_supported: bool,
    authorization_response_iss_parameter_supported: bool,
    pub fn deinit(self: *AuthorizationMetadata, alloc: Allocator) void {
        alloc.free(self.issuer);
        alloc.free(self.authorization_endpoint);
        alloc.free(self.token_endpoint);
        if (self.registration_endpoint) |value| alloc.free(value);
        if (self.revocation_endpoint) |value| alloc.free(value);
        freeStrings(alloc, self.scopes_supported);
        freeStrings(alloc, self.grant_types_supported);
        freeStrings(alloc, self.token_endpoint_auth_methods_supported);
        freeStrings(alloc, self.code_challenge_methods_supported);
        self.* = undefined;
    }
    pub fn supports(self: AuthorizationMetadata, field: enum {
        s256,
        refresh_token,
        client_secret_basic,
        client_secret_post,
        none,
    }) bool {
        return switch (field) {
            .s256 => contains(self.code_challenge_methods_supported, "S256"),
            .refresh_token => contains(self.grant_types_supported, "refresh_token"),
            .client_secret_basic => contains(self.token_endpoint_auth_methods_supported, "client_secret_basic"),
            .client_secret_post => contains(self.token_endpoint_auth_methods_supported, "client_secret_post"),
            .none => contains(self.token_endpoint_auth_methods_supported, "none"),
        };
    }
};

pub const AuthorizationResponse = struct {
    code: []u8,
    state: []u8,
    issuer: ?[]u8,
    pub fn deinit(self: *AuthorizationResponse, alloc: Allocator) void {
        secret.zeroAndFree(alloc, self.code);
        secret.zeroAndFree(alloc, self.state);
        if (self.issuer) |value| alloc.free(value);
        self.* = undefined;
    }
};

pub fn collectAuthenticateHeader(
    alloc: Allocator,
    head: std.http.Client.Response.Head,
) !?[]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var found = false;
    var iterator = head.iterateHeaders();
    while (iterator.next()) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, "www-authenticate")) continue;
        const value = std.mem.trim(u8, header.value, " \t\r\n");
        if (found) try out.writer.writeAll(", ");
        try out.writer.writeAll(value);
        found = true;
    }
    return if (found) try out.toOwnedSlice() else null;
}

pub fn parseChallenge(alloc: Allocator, value: []const u8) !Challenge {
    var result: Challenge = .{};
    errdefer result.deinit(alloc);
    var cursor = findBearerParameters(value) orelse return result;
    while (cursor < value.len) {
        while (cursor < value.len and
            (value[cursor] == ' ' or value[cursor] == '\t' or value[cursor] == ','))
        {
            cursor += 1;
        }
        const key_start = cursor;
        while (cursor < value.len and (std.ascii.isAlphanumeric(value[cursor]) or
            value[cursor] == '_' or value[cursor] == '-'))
        {
            cursor += 1;
        }
        if (cursor == key_start) break;
        const key = value[key_start..cursor];
        while (cursor < value.len and (value[cursor] == ' ' or value[cursor] == '\t')) cursor += 1;
        if (cursor >= value.len or value[cursor] != '=') break;
        cursor += 1;
        while (cursor < value.len and (value[cursor] == ' ' or value[cursor] == '\t')) cursor += 1;
        const parsed = try parseChallengeValue(alloc, value, &cursor);
        if (std.ascii.eqlIgnoreCase(key, "resource_metadata")) {
            if (result.resource_metadata) |old| alloc.free(old);
            result.resource_metadata = parsed;
        } else if (std.ascii.eqlIgnoreCase(key, "scope")) {
            if (result.scope) |old| alloc.free(old);
            result.scope = parsed;
        } else {
            if (std.ascii.eqlIgnoreCase(key, "error") and
                std.mem.eql(u8, parsed, "insufficient_scope"))
            {
                result.insufficient_scope = true;
            }
            alloc.free(parsed);
        }
    }
    return result;
}

fn findBearerParameters(value: []const u8) ?usize {
    const scheme = "bearer";
    if (value.len < scheme.len) return null;
    for (0..value.len - scheme.len + 1) |index| {
        if (!std.ascii.eqlIgnoreCase(value[index..][0..scheme.len], scheme)) {
            continue;
        }
        if (index > 0 and value[index - 1] != ',' and
            value[index - 1] != ' ' and value[index - 1] != '\t')
        {
            continue;
        }
        const after = index + scheme.len;
        if (after < value.len and value[after] != ' ' and value[after] != '\t') {
            continue;
        }
        return after;
    }
    return null;
}

fn parseChallengeValue(alloc: Allocator, input: []const u8, cursor: *usize) ![]u8 {
    if (cursor.* >= input.len) return error.InvalidAuthenticateChallenge;
    if (input[cursor.*] != '"') {
        const start = cursor.*;
        while (cursor.* < input.len and input[cursor.*] != ',' and input[cursor.*] != ' ') cursor.* += 1;
        return alloc.dupe(u8, input[start..cursor.*]);
    }
    cursor.* += 1;
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    while (cursor.* < input.len) {
        const byte = input[cursor.*];
        cursor.* += 1;
        if (byte == '"') return out.toOwnedSlice();
        if (byte == '\\') {
            if (cursor.* >= input.len) return error.InvalidAuthenticateChallenge;
            try out.writer.writeByte(input[cursor.*]);
            cursor.* += 1;
        } else {
            try out.writer.writeByte(byte);
        }
    }
    return error.InvalidAuthenticateChallenge;
}

pub fn canonicalResource(alloc: Allocator, endpoint: []const u8) ![]u8 {
    const uri = std.Uri.parse(endpoint) catch return error.InvalidMcpAuthEndpoint;
    if (uri.user != null or uri.password != null or uri.fragment != null) {
        return error.InvalidMcpAuthEndpoint;
    }
    if (!isSecureOrLoopback(uri)) return error.InsecureMcpAuthEndpoint;
    const origin = try originAlloc(alloc, uri);
    defer alloc.free(origin);
    const path = rawPathAlloc(alloc, uri) catch return error.InvalidMcpAuthEndpoint;
    defer alloc.free(path);
    return std.fmt.allocPrint(alloc, "{s}{s}", .{ origin, path });
}

pub fn isLoopbackEndpoint(endpoint: []const u8) bool {
    const uri = std.Uri.parse(endpoint) catch return false;
    return isLoopbackUri(uri);
}

fn isLoopbackUri(uri: std.Uri) bool {
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "http") or uri.port == null) return false;
    return isLoopbackHost(uri);
}

fn uriHostName(uri: std.Uri, buffer: *[std.Io.net.HostName.max_len]u8) ?[]const u8 {
    const host_component = uri.host orelse return null;
    return host_component.toRaw(buffer) catch null;
}

fn isLoopbackHost(uri: std.Uri) bool {
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const host = uriHostName(uri, &host_buf) orelse return false;
    return isLoopbackHostName(host);
}

fn stripHostBrackets(host: []const u8) []const u8 {
    if (host.len >= 2 and host[0] == '[' and host[host.len - 1] == ']') {
        return host[1 .. host.len - 1];
    }
    return host;
}

const Ipv4Cidr = struct {
    prefix: [4]u8,
    bits: u6,
};

const internal_ipv4_ranges = [_]Ipv4Cidr{
    .{ .prefix = .{ 0, 0, 0, 0 }, .bits = 8 },
    .{ .prefix = .{ 10, 0, 0, 0 }, .bits = 8 },
    .{ .prefix = .{ 100, 64, 0, 0 }, .bits = 10 },
    .{ .prefix = .{ 127, 0, 0, 0 }, .bits = 8 },
    .{ .prefix = .{ 169, 254, 0, 0 }, .bits = 16 },
    .{ .prefix = .{ 172, 16, 0, 0 }, .bits = 12 },
    .{ .prefix = .{ 192, 0, 0, 0 }, .bits = 24 },
    .{ .prefix = .{ 192, 0, 2, 0 }, .bits = 24 },
    .{ .prefix = .{ 192, 88, 99, 0 }, .bits = 24 },
    .{ .prefix = .{ 192, 168, 0, 0 }, .bits = 16 },
    .{ .prefix = .{ 198, 18, 0, 0 }, .bits = 15 },
    .{ .prefix = .{ 198, 51, 100, 0 }, .bits = 24 },
    .{ .prefix = .{ 203, 0, 113, 0 }, .bits = 24 },
    .{ .prefix = .{ 224, 0, 0, 0 }, .bits = 4 },
    .{ .prefix = .{ 240, 0, 0, 0 }, .bits = 4 },
};

fn ipv4InCidr(bytes: [4]u8, prefix: [4]u8, bits: u6) bool {
    const value = std.mem.readInt(u32, &bytes, .big);
    const prefix_value = std.mem.readInt(u32, &prefix, .big);
    const mask: u32 = if (bits == 0) 0 else blk: {
        const shift: u8 = @intCast(32 - bits);
        break :blk std.math.shl(u32, std.math.maxInt(u32), shift);
    };
    return (value & mask) == (prefix_value & mask);
}

fn isLoopbackIp4(bytes: [4]u8) bool {
    return bytes[0] == 127;
}

fn isInternalIp4(bytes: [4]u8) bool {
    for (internal_ipv4_ranges) |range| {
        if (ipv4InCidr(bytes, range.prefix, range.bits)) return true;
    }
    return false;
}

fn embeddedIpv4(bytes: [16]u8) ?[4]u8 {
    for (bytes[0..10]) |byte| if (byte != 0) return null;
    if (bytes[10] == 0xff and bytes[11] == 0xff) {
        return .{ bytes[12], bytes[13], bytes[14], bytes[15] };
    }
    if (bytes[10] == 0 and bytes[11] == 0) {
        return .{ bytes[12], bytes[13], bytes[14], bytes[15] };
    }
    return null;
}

fn isLoopbackIp6(bytes: [16]u8) bool {
    const loopback = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 };
    if (std.mem.eql(u8, &bytes, &loopback)) return true;
    if (embeddedIpv4(bytes)) |ip4| return isLoopbackIp4(ip4);
    return false;
}

fn isInternalIp6(bytes: [16]u8) bool {
    if (isLoopbackIp6(bytes)) return true;
    if (embeddedIpv4(bytes)) |ip4| return isInternalIp4(ip4);
    if ((bytes[0] & 0xe0) != 0x20) return true;
    if (bytes[0] == 0x20 and bytes[1] == 0x01) {
        if ((bytes[2] & 0xfe) == 0x00) return true;
        if (bytes[2] == 0x0d and bytes[3] == 0xb8) return true;
    }
    if (bytes[0] == 0x20 and bytes[1] == 0x02) return true;
    if (bytes[0] == 0x3f and bytes[1] == 0xff and (bytes[2] & 0xf0) == 0) return true;
    return false;
}

fn parseDottedIpv6(host: []const u8) ?std.Io.net.Ip6Address {
    const colon = std.mem.lastIndexOfScalar(u8, host, ':') orelse return null;
    const ipv4_text = host[colon + 1 ..];
    if (std.mem.findScalar(u8, ipv4_text, '.') == null) return null;
    const ip4 = std.Io.net.Ip4Address.parse(ipv4_text, 0) catch return null;
    const high: u16 = (@as(u16, ip4.bytes[0]) << 8) | ip4.bytes[1];
    const low: u16 = (@as(u16, ip4.bytes[2]) << 8) | ip4.bytes[3];
    var buffer: [std.Io.net.HostName.max_len]u8 = undefined;
    const converted = std.fmt.bufPrint(&buffer, "{s}:{x}:{x}", .{ host[0..colon], high, low }) catch return null;
    return std.Io.net.Ip6Address.parse(converted, 0) catch null;
}

fn parseHostAddress(host: []const u8) ?std.Io.net.IpAddress {
    if (host.len == 0) return null;
    const bare = if (std.mem.findScalar(u8, host, '%')) |index| host[0..index] else host;
    if (bare.len == 0) return null;
    if (std.Io.net.IpAddress.parse(bare, 0)) |address| return address else |_| {}
    if (std.ascii.startsWithIgnoreCase(bare, "::ffff:")) {
        var buffer: [std.Io.net.HostName.max_len]u8 = undefined;
        const converted = std.fmt.bufPrint(&buffer, "0{s}", .{bare}) catch return null;
        if (std.Io.net.Ip6Address.parse(converted, 0)) |ip6| return .{ .ip6 = ip6 } else |_| {}
    }
    const ip6 = parseDottedIpv6(bare) orelse return null;
    return .{ .ip6 = ip6 };
}

fn normalizedHost(raw_host: []const u8) []const u8 {
    return std.mem.trimEnd(u8, stripHostBrackets(raw_host), ".");
}

fn isAmbiguousNumericHost(host: []const u8) bool {
    if (host.len == 0) return false;
    if (std.ascii.startsWithIgnoreCase(host, "0x")) {
        if (host.len == 2) return false;
        for (host[2..]) |byte| if (!std.ascii.isHex(byte)) return false;
        return true;
    }
    var has_digit = false;
    for (host) |byte| {
        if (std.ascii.isDigit(byte)) {
            has_digit = true;
        } else if (byte != '.') {
            return false;
        }
    }
    return has_digit;
}

pub fn isLoopbackHostName(raw_host: []const u8) bool {
    const host = normalizedHost(raw_host);
    if (std.ascii.eqlIgnoreCase(host, "localhost") or
        std.ascii.endsWithIgnoreCase(host, ".localhost")) return true;
    const address = parseHostAddress(host) orelse return false;
    return switch (address) {
        .ip4 => |ip4| isLoopbackIp4(ip4.bytes),
        .ip6 => |ip6| isLoopbackIp6(ip6.bytes),
    };
}

fn isInternalHostName(raw_host: []const u8) bool {
    const host = normalizedHost(raw_host);
    if (isLoopbackHostName(host)) return true;
    for ([_][]const u8{ "metadata", "metadata.google.internal", "metadata.azure.internal" }) |name| {
        if (std.ascii.eqlIgnoreCase(host, name)) return true;
    }
    const address = parseHostAddress(host) orelse return isAmbiguousNumericHost(host) or
        std.mem.findScalar(u8, host, ':') != null;
    return switch (address) {
        .ip4 => |ip4| isInternalIp4(ip4.bytes),
        .ip6 => |ip6| isInternalIp6(ip6.bytes),
    };
}

/// Whether every byte is printable ASCII, 0x20..0x7E, as an access token
/// sent in an `Authorization` header must be.
pub fn validAccessToken(token: []const u8) bool {
    if (token.len == 0) return false;
    for (token) |byte| if (byte < 0x20 or byte > 0x7e) return false;
    return true;
}

pub const Refusal = enum { insecure, internal };

/// Why `candidate` may not be contacted for the MCP server at `resource`,
/// or null when it may. It must be HTTPS or loopback HTTP; internal hosts
/// are refused unless both the candidate and the MCP server are loopback.
pub fn endpointRefusal(candidate: []const u8, resource: []const u8) ?Refusal {
    const candidate_uri = std.Uri.parse(candidate) catch return .insecure;
    if (!isSecureOrLoopback(candidate_uri)) return .insecure;
    var candidate_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const candidate_host = uriHostName(candidate_uri, &candidate_buf) orelse return .insecure;
    if (!isInternalHostName(candidate_host)) return null;
    const resource_uri = std.Uri.parse(resource) catch return .internal;
    var resource_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const resource_host = uriHostName(resource_uri, &resource_buf) orelse return .internal;
    return if (isLoopbackHostName(resource_host) and isLoopbackHostName(candidate_host)) null else .internal;
}

pub fn endpointAllowedForResource(candidate: []const u8, resource: []const u8) bool {
    return endpointRefusal(candidate, resource) == null;
}

fn isContactedMetadataEndpoint(url: []const u8) bool {
    const uri = std.Uri.parse(url) catch return false;
    if (!isSecureOrLoopback(uri)) return false;
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const host = uriHostName(uri, &host_buf) orelse return false;
    if (!isInternalHostName(host)) return true;
    return isLoopbackHostName(host);
}

pub fn protectedResourceMetadataUrls(
    alloc: Allocator,
    resource: []const u8,
) ![][]u8 {
    const uri = std.Uri.parse(resource) catch return error.InvalidMcpAuthEndpoint;
    const origin = try originAlloc(alloc, uri);
    defer alloc.free(origin);
    const path = rawPathAlloc(alloc, uri) catch return error.InvalidMcpAuthEndpoint;
    defer alloc.free(path);
    var urls: std.ArrayList([]u8) = .empty;
    errdefer freeStringList(alloc, &urls);
    if (!std.mem.eql(u8, path, "/")) {
        const suffix = if (path[0] == '/') path else try std.fmt.allocPrint(alloc, "/{s}", .{path});
        defer if (suffix.ptr != path.ptr) alloc.free(suffix);
        try urls.append(alloc, try std.fmt.allocPrint(
            alloc,
            "{s}/.well-known/oauth-protected-resource{s}",
            .{ origin, suffix },
        ));
    }
    try urls.append(alloc, try std.fmt.allocPrint(
        alloc,
        "{s}/.well-known/oauth-protected-resource",
        .{origin},
    ));
    return urls.toOwnedSlice(alloc);
}

pub fn authorizationMetadataUrls(
    alloc: Allocator,
    issuer: []const u8,
) ![][]u8 {
    const uri = std.Uri.parse(issuer) catch return error.InvalidAuthorizationIssuer;
    if (!isSecureOrLoopback(uri) or uri.query != null or uri.fragment != null) {
        return error.InvalidAuthorizationIssuer;
    }
    const origin = try originAlloc(alloc, uri);
    defer alloc.free(origin);
    const path = try rawPathAlloc(alloc, uri);
    defer alloc.free(path);
    const trimmed_path = std.mem.trim(u8, path, "/");
    var urls: std.ArrayList([]u8) = .empty;
    errdefer freeStringList(alloc, &urls);
    if (trimmed_path.len == 0) {
        try urls.append(alloc, try std.fmt.allocPrint(
            alloc,
            "{s}/.well-known/oauth-authorization-server",
            .{origin},
        ));
        try urls.append(alloc, try std.fmt.allocPrint(
            alloc,
            "{s}/.well-known/openid-configuration",
            .{origin},
        ));
    } else {
        try urls.append(alloc, try std.fmt.allocPrint(
            alloc,
            "{s}/.well-known/oauth-authorization-server/{s}",
            .{ origin, trimmed_path },
        ));
        try urls.append(alloc, try std.fmt.allocPrint(
            alloc,
            "{s}/.well-known/openid-configuration/{s}",
            .{ origin, trimmed_path },
        ));
        try urls.append(alloc, try std.fmt.allocPrint(
            alloc,
            "{s}/.well-known/openid-configuration",
            .{issuer},
        ));
    }
    return urls.toOwnedSlice(alloc);
}

pub fn parseResourceMetadata(
    alloc: Allocator,
    bytes: []const u8,
    expected_resource: []const u8,
) !ResourceMetadata {
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, bytes, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidProtectedResourceMetadata;
    const object = parsed.value.object;
    const resource = try requiredString(object, "resource");
    const canonical_resource = try canonicalResource(alloc, resource);
    errdefer mem_utils.free(alloc, canonical_resource);
    if (!resourceCoversEndpoint(canonical_resource, expected_resource)) {
        return error.McpAuthResourceMismatch;
    }
    const authorization_servers = try dupeRequiredStringArray(
        alloc,
        object,
        "authorization_servers",
    );
    errdefer freeStrings(alloc, authorization_servers);
    if (authorization_servers.len == 0) return error.InvalidProtectedResourceMetadata;
    const scopes_supported = try dupeOptionalStringArray(alloc, object, "scopes_supported");
    errdefer freeStrings(alloc, scopes_supported);
    return .{
        .resource = canonical_resource,
        .authorization_servers = authorization_servers,
        .scopes_supported = scopes_supported,
    };
}

pub fn parseAuthorizationMetadata(
    alloc: Allocator,
    bytes: []const u8,
    expected_issuer: []const u8,
) !AuthorizationMetadata {
    return switch (try parseAuthorizationMetadataOutcome(
        alloc,
        bytes,
        expected_issuer,
    )) {
        .metadata => |metadata| metadata,
        .issuer_mismatch => |owned_mismatch| {
            var mismatch = owned_mismatch;
            mismatch.deinit();
            return error.AuthorizationMetadataIssuerMismatch;
        },
    };
}

const AuthorizationMetadataOutcome = union(enum) {
    metadata: AuthorizationMetadata,
    issuer_mismatch: IssuerMismatch,
};

fn issuerWithoutTrailingSlash(issuer: []const u8) []const u8 {
    if (issuer.len > 1 and issuer[issuer.len - 1] == '/') return issuer[0 .. issuer.len - 1];
    return issuer;
}

fn authorizationMetadataIssuersEqual(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, issuerWithoutTrailingSlash(a), issuerWithoutTrailingSlash(b));
}

fn parseAuthorizationMetadataOutcome(
    alloc: Allocator,
    bytes: []const u8,
    expected_issuer: []const u8,
) !AuthorizationMetadataOutcome {
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, bytes, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidAuthorizationMetadata;
    const object = parsed.value.object;
    const issuer = try requiredString(object, "issuer");
    if (!authorizationMetadataIssuersEqual(issuer, expected_issuer)) {
        return .{ .issuer_mismatch = try IssuerMismatch.init(
            alloc,
            .authorization_metadata,
            expected_issuer,
            issuer,
        ) };
    }
    const authorization_endpoint = try dupeRequiredUrl(alloc, object, "authorization_endpoint");
    errdefer mem_utils.free(alloc, authorization_endpoint);
    const token_endpoint = try dupeRequiredUrl(alloc, object, "token_endpoint");
    errdefer mem_utils.free(alloc, token_endpoint);
    if (!isContactedMetadataEndpoint(token_endpoint)) return error.InternalMcpAuthEndpoint;
    const registration_endpoint = try dupeOptionalUrl(alloc, object, "registration_endpoint");
    errdefer if (registration_endpoint) |value| mem_utils.free(alloc, value);
    if (registration_endpoint) |url| if (!isContactedMetadataEndpoint(url)) return error.InternalMcpAuthEndpoint;
    const revocation_endpoint = try dupeOptionalUrl(alloc, object, "revocation_endpoint");
    errdefer if (revocation_endpoint) |value| mem_utils.free(alloc, value);
    if (revocation_endpoint) |url| if (!isContactedMetadataEndpoint(url)) return error.InternalMcpAuthEndpoint;
    const scopes_supported = try dupeOptionalStringArray(alloc, object, "scopes_supported");
    errdefer freeStrings(alloc, scopes_supported);
    const grant_types_supported = try dupeOptionalStringArray(alloc, object, "grant_types_supported");
    errdefer freeStrings(alloc, grant_types_supported);
    const token_endpoint_auth_methods_supported = try dupeOptionalStringArrayDefault(
        alloc,
        object,
        "token_endpoint_auth_methods_supported",
        "client_secret_basic",
    );
    errdefer freeStrings(alloc, token_endpoint_auth_methods_supported);
    const code_challenge_methods_supported = try dupeOptionalStringArray(
        alloc,
        object,
        "code_challenge_methods_supported",
    );
    errdefer freeStrings(alloc, code_challenge_methods_supported);
    return .{ .metadata = .{
        .issuer = try alloc.dupe(u8, issuer),
        .authorization_endpoint = authorization_endpoint,
        .token_endpoint = token_endpoint,
        .registration_endpoint = registration_endpoint,
        .revocation_endpoint = revocation_endpoint,
        .scopes_supported = scopes_supported,
        .grant_types_supported = grant_types_supported,
        .token_endpoint_auth_methods_supported = token_endpoint_auth_methods_supported,
        .code_challenge_methods_supported = code_challenge_methods_supported,
        .client_id_metadata_document_supported = optionalBool(
            object,
            "client_id_metadata_document_supported",
        ) orelse false,
        .authorization_response_iss_parameter_supported = optionalBool(
            object,
            "authorization_response_iss_parameter_supported",
        ) orelse false,
    } };
}

pub fn requestedScope(
    alloc: Allocator,
    configured: []const []const u8,
    challenge_scope: ?[]const u8,
    metadata_scopes: []const []const u8,
    previous_scope: ?[]const u8,
    request_offline_access: bool,
) !?[]u8 {
    var tokens: std.ArrayList([]const u8) = .empty;
    defer tokens.deinit(alloc);
    try appendScopeTokens(alloc, &tokens, previous_scope);
    if (challenge_scope) |scope| {
        try appendScopeTokens(alloc, &tokens, scope);
    } else if (configured.len > 0) {
        for (configured) |scope| try appendScopeTokens(alloc, &tokens, scope);
    } else {
        for (metadata_scopes) |scope| try appendScopeTokens(alloc, &tokens, scope);
    }
    if (request_offline_access) try appendUnique(&tokens, alloc, "offline_access");
    if (tokens.items.len == 0) return null;
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    for (tokens.items, 0..) |token, index| {
        if (index > 0) try out.writer.writeByte(' ');
        try out.writer.writeAll(token);
    }
    return try out.toOwnedSlice();
}

pub fn validateAuthorizationResponse(
    expected_state: []const u8,
    expected_issuer: []const u8,
    issuer_parameter_required: bool,
    response: AuthorizationResponse,
) !void {
    if (!std.mem.eql(u8, expected_state, response.state)) return error.OAuthStateMismatch;
    if (issuer_parameter_required and response.issuer == null) {
        return error.AuthorizationResponseIssuerMissing;
    }
    if (response.issuer) |issuer| {
        if (!std.mem.eql(u8, expected_issuer, issuer)) {
            return error.AuthorizationResponseIssuerMismatch;
        }
    }
}

pub fn parseAuthorizationRedirect(
    alloc: Allocator,
    location: []const u8,
) !AuthorizationResponse {
    const question = std.mem.indexOfScalar(u8, location, '?') orelse
        return error.InvalidAuthorizationRedirect;
    const fragment = std.mem.indexOfScalarPos(u8, location, question + 1, '#') orelse location.len;
    const query = location[question + 1 .. fragment];
    const code = try queryValueAlloc(alloc, query, "code");
    errdefer secret.zeroAndFree(alloc, code);
    const state = try queryValueAlloc(alloc, query, "state");
    errdefer secret.zeroAndFree(alloc, state);
    const issuer = queryValueAlloc(alloc, query, "iss") catch |err| switch (err) {
        error.MissingQueryParameter => null,
        else => return err,
    };
    return .{ .code = code, .state = state, .issuer = issuer };
}

fn encodeBase64UrlNoPad(output: []u8, input: []const u8) []const u8 {
    const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    const complete_groups = input.len / 3;
    const remainder = input.len % 3;
    const tail_len: usize = switch (remainder) {
        0 => 0,
        1 => 2,
        2 => 3,
        else => unreachable,
    };
    const encoded_len = complete_groups * 4 + tail_len;
    std.debug.assert(output.len >= encoded_len);
    var input_index: usize = 0;
    var output_index: usize = 0;
    while (input_index + 3 <= input.len) : (input_index += 3) {
        const value = (@as(u24, input[input_index]) << 16) |
            (@as(u24, input[input_index + 1]) << 8) |
            input[input_index + 2];
        output[output_index] = alphabet[(value >> 18) & 0x3f];
        output[output_index + 1] = alphabet[(value >> 12) & 0x3f];
        output[output_index + 2] = alphabet[(value >> 6) & 0x3f];
        output[output_index + 3] = alphabet[value & 0x3f];
        output_index += 4;
    }
    if (remainder != 0) {
        const value = @as(u24, input[input_index]) << 16 |
            (if (remainder == 2) @as(u24, input[input_index + 1]) << 8 else 0);
        output[output_index] = alphabet[(value >> 18) & 0x3f];
        output[output_index + 1] = alphabet[(value >> 12) & 0x3f];
        if (remainder == 2) {
            output[output_index + 2] = alphabet[(value >> 6) & 0x3f];
        }
    }
    return output[0..encoded_len];
}

pub fn bearerHeaderAlloc(alloc: Allocator, access_token: []const u8) ![]u8 {
    if (!validAccessToken(access_token)) return error.InvalidBearerToken;
    return std.fmt.allocPrint(alloc, "Bearer {s}", .{access_token});
}

pub const validToken = validAccessToken;

pub fn validateClientMetadataUrl(url: []const u8) !void {
    const uri = std.Uri.parse(url) catch return error.InvalidClientMetadataUrl;
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "https") or uri.host == null or
        uri.user != null or uri.password != null or uri.fragment != null)
    {
        return error.InvalidClientMetadataUrl;
    }
    var path_buffer: [4096]u8 = undefined;
    const path = uri.path.toRaw(&path_buffer) catch
        return error.InvalidClientMetadataUrl;
    if (std.mem.trim(u8, path, "/").len == 0) {
        return error.InvalidClientMetadataUrl;
    }
}

pub fn refreshCredentials(
    alloc: Allocator,
    credentials: Credentials,
    control: RefreshControl,
) !Credentials {
    const cancellation = control.cancellation();
    if (cancellation.cancelled()) return error.Cancelled;
    const now = std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake);
    if (!std.Io.Clock.Timestamp.compare(now, .lt, control.deadline)) {
        return error.McpRequestTimedOut;
    }
    const Operation = struct {
        alloc: Allocator,
        credentials: Credentials,
        fn run(self: @This()) anyerror!Credentials {
            return refreshCredentialsCore(self.alloc, self.credentials);
        }
    };
    const Event = union(enum) {
        refresh: anyerror!Credentials,
        cancelled: anyerror!void,
        deadline: anyerror!void,
    };
    const Cleanup = struct {
        fn drain(result_alloc: Allocator, select: *std.Io.Select(Event)) void {
            while (select.cancel()) |item| switch (item) {
                .refresh => |result| {
                    var refreshed = result catch continue;
                    refreshed.deinit(result_alloc);
                },
                .cancelled, .deadline => {},
            };
        }
    };
    var select_buffer: [3]Event = undefined;
    var select: std.Io.Select(Event) = .init(io_mod.getIo(), &select_buffer);
    select.concurrent(.cancelled, waitForRefreshCancellation, .{cancellation}) catch |err|
        return err;
    select.concurrent(.deadline, waitForRefreshDeadline, .{control.deadline}) catch |err| {
        select.cancelDiscard();
        return err;
    };
    select.concurrent(.refresh, Operation.run, .{Operation{
        .alloc = alloc,
        .credentials = credentials,
    }}) catch |err| {
        select.cancelDiscard();
        return err;
    };
    const event = select.await() catch |err| {
        Cleanup.drain(alloc, &select);
        return err;
    };
    switch (event) {
        .refresh => |result| {
            Cleanup.drain(alloc, &select);
            if (cancellation.cancelled()) {
                var refreshed = result catch return error.Cancelled;
                refreshed.deinit(alloc);
                return error.Cancelled;
            }
            return result;
        },
        .cancelled => |result| {
            result catch |err| {
                Cleanup.drain(alloc, &select);
                return err;
            };
            Cleanup.drain(alloc, &select);
            return error.Cancelled;
        },
        .deadline => |result| {
            result catch |err| {
                Cleanup.drain(alloc, &select);
                return err;
            };
            Cleanup.drain(alloc, &select);
            if (cancellation.cancelled()) return error.Cancelled;
            return error.McpRequestTimedOut;
        },
    }
}

fn refreshCredentialsCore(
    alloc: Allocator,
    credentials: Credentials,
) !Credentials {
    try validateOAuthUrlForResource(credentials.token_endpoint, credentials.endpoint);
    const refresh_token = credentials.refresh_token orelse
        return error.McpRefreshTokenMissing;
    var form_writer: std.Io.Writer.Allocating = .init(alloc);
    defer {
        @memset(form_writer.written(), 0);
        form_writer.deinit();
    }
    var form: Form = .{};
    try form.append(&form_writer.writer, "grant_type", "refresh_token");
    try form.append(&form_writer.writer, "refresh_token", refresh_token);
    try form.append(&form_writer.writer, "resource", credentials.resource);
    var auth = try tokenEndpointAuthentication(
        alloc,
        &form,
        &form_writer.writer,
        credentials.token_endpoint_auth_method,
        credentials.client_id,
        credentials.client_secret,
    );
    defer auth.deinit(alloc);
    var response = try request(
        alloc,
        .POST,
        credentials.token_endpoint,
        form_writer.written(),
        "application/x-www-form-urlencoded",
        auth.headers(),
    );
    defer response.deinit(alloc);
    if (response.status != .ok) {
        if (response.status == .bad_request and try refreshRejectionIsFinal(alloc, response.body)) {
            return error.McpRefreshRejected;
        }
        return error.McpRefreshUnavailable;
    }
    try validateJsonContentType(response.content_type);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, response.body, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidTokenResponse;
    const object = parsed.value.object;
    const access_token = try dupeRequiredSecret(alloc, object, "access_token");
    errdefer secret.zeroAndFree(alloc, access_token);
    if (!validAccessToken(access_token)) return error.InvalidTokenResponse;
    const refresh_replacement = try dupeOptionalSecret(alloc, object, "refresh_token");
    errdefer if (refresh_replacement) |value| secret.zeroAndFree(alloc, value);
    const scope_replacement = try dupeOptionalString(alloc, object, "scope");
    errdefer if (scope_replacement) |value| mem_utils.free(alloc, value);
    const token_type_replacement = try dupeOptionalString(alloc, object, "token_type");
    errdefer if (token_type_replacement) |value| mem_utils.free(alloc, value);
    if (token_type_replacement) |value| {
        if (!std.ascii.eqlIgnoreCase(value, "Bearer")) {
            return error.InvalidTokenResponse;
        }
    }
    const expires_at_ms = try tokenExpiresAt(object, io_mod.milliTimestamp());
    var next = try credentials.clone(alloc);
    errdefer next.deinit(alloc);
    secret.zeroAndFree(alloc, next.access_token);
    next.access_token = access_token;
    if (refresh_replacement) |value| {
        if (next.refresh_token) |old| secret.zeroAndFree(alloc, old);
        next.refresh_token = value;
    }
    if (scope_replacement) |value| {
        alloc.free(next.scope);
        next.scope = value;
    }
    if (token_type_replacement) |value| {
        alloc.free(next.token_type);
        next.token_type = value;
    }
    next.expires_at_ms = expires_at_ms;
    return next;
}

fn waitForRefreshCancellation(
    cancellation: operation_control.CancellationSources,
) anyerror!void {
    while (!cancellation.cancelled()) {
        try io_mod.getIo().sleep(.fromMilliseconds(5), .awake);
    }
}

fn waitForRefreshDeadline(deadline: std.Io.Clock.Timestamp) anyerror!void {
    try deadline.wait(io_mod.getIo());
}

fn refreshRejectionIsFinal(alloc: Allocator, body: []const u8) !bool {
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, body, .{}) catch return false;
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    const error_value = parsed.value.object.get("error") orelse return false;
    return error_value == .string and std.mem.eql(u8, error_value.string, "invalid_grant");
}

pub fn revokeCredentials(alloc: Allocator, credentials: Credentials) !void {
    const endpoint = credentials.revocation_endpoint orelse
        return error.RevocationEndpointMissing;
    try validateOAuthUrlForResource(endpoint, credentials.endpoint);
    var first_error: ?anyerror = null;
    if (credentials.refresh_token) |token| {
        revokeToken(
            alloc,
            credentials,
            endpoint,
            token,
            "refresh_token",
        ) catch |err| {
            first_error = err;
        };
    }
    revokeToken(
        alloc,
        credentials,
        endpoint,
        credentials.access_token,
        "access_token",
    ) catch |err| if (first_error == null) {
        first_error = err;
    };
    if (first_error) |err| return err;
}

pub fn authorizeAutomated(
    alloc: Allocator,
    options: AutomatedAuthorizationOptions,
) !AuthorizationResult {
    return authorizeWithRedirect(
        alloc,
        options,
        "http://localhost:3000/callback",
        null,
        requestAutomatedAuthorization,
    );
}

fn callbackRedirectUri(alloc: Allocator, configured_port: ?u16, bound_port: u16) ![]u8 {
    if (configured_port) |port| {
        return std.fmt.allocPrint(alloc, "http://localhost:{d}/callback", .{port});
    }
    return std.fmt.allocPrint(alloc, "http://127.0.0.1:{d}/callback", .{bound_port});
}

const CallbackSocketCreation = struct {
    flags: u32,
    needs_cloexec_fallback: bool,
};

fn callbackSocketCreation(comptime os_tag: std.Target.Os.Tag) CallbackSocketCreation {
    const needs_fallback = os_tag.isDarwin() or os_tag == .haiku;
    return .{
        .flags = std.posix.SOCK.STREAM |
            if (needs_fallback) 0 else std.posix.SOCK.CLOEXEC,
        .needs_cloexec_fallback = needs_fallback,
    };
}

fn listenPinnedCallback(address: std.Io.net.IpAddress) std.Io.net.IpAddress.ListenError!std.Io.net.Server {
    const posix = std.posix;
    const SocketAddress = extern union {
        any: posix.sockaddr,
        ip4: posix.sockaddr.in,
        ip6: posix.sockaddr.in6,
    };
    const AddressDetails = struct {
        family: posix.sa_family_t,
        len: posix.socklen_t,
    };
    var socket_address: SocketAddress = undefined;
    const details: AddressDetails = switch (address) {
        .ip4 => |value| values: {
            socket_address.ip4 = .{
                .port = std.mem.nativeToBig(u16, value.port),
                .addr = @bitCast(value.bytes),
            };
            break :values .{ .family = posix.AF.INET, .len = @sizeOf(posix.sockaddr.in) };
        },
        .ip6 => |value| values: {
            socket_address.ip6 = .{
                .port = std.mem.nativeToBig(u16, value.port),
                .flowinfo = value.flow,
                .addr = value.bytes,
                .scope_id = value.interface.index,
            };
            break :values .{ .family = posix.AF.INET6, .len = @sizeOf(posix.sockaddr.in6) };
        },
    };
    const socket_creation = comptime callbackSocketCreation(builtin.os.tag);
    const socket_fd = while (true) {
        const rc = posix.system.socket(details.family, socket_creation.flags, 0);
        switch (posix.errno(rc)) {
            .SUCCESS => break @as(posix.socket_t, @intCast(rc)),
            .INTR => continue,
            .AFNOSUPPORT => return error.AddressFamilyUnsupported,
            .INVAL => return error.ProtocolUnsupportedBySystem,
            .MFILE => return error.ProcessFdQuotaExceeded,
            .NFILE => return error.SystemFdQuotaExceeded,
            .NOBUFS, .NOMEM => return error.SystemResources,
            .PROTONOSUPPORT => return error.ProtocolUnsupportedByAddressFamily,
            .PROTOTYPE => return error.SocketModeUnsupported,
            else => |err| return posix.unexpectedErrno(err),
        }
    };
    const socket: std.Io.net.Socket = .{ .handle = socket_fd, .address = address };
    errdefer socket.close(io_mod.getIo());
    if (comptime socket_creation.needs_cloexec_fallback) {
        while (true) switch (posix.errno(posix.system.fcntl(
            socket_fd,
            posix.F.SETFD,
            @as(usize, posix.FD_CLOEXEC),
        ))) {
            .SUCCESS => break,
            .INTR => continue,
            else => |err| return posix.unexpectedErrno(err),
        };
    }
    const reuse_address: u32 = 1;
    const reuse_bytes = std.mem.asBytes(&reuse_address);
    while (true) switch (posix.errno(posix.system.setsockopt(
        socket_fd,
        posix.SOL.SOCKET,
        posix.SO.REUSEADDR,
        reuse_bytes.ptr,
        @intCast(reuse_bytes.len),
    ))) {
        .SUCCESS => break,
        .INTR => continue,
        .NOPROTOOPT => return error.OptionUnsupported,
        else => |err| return posix.unexpectedErrno(err),
    };
    while (true) switch (posix.errno(posix.system.bind(
        socket_fd,
        &socket_address.any,
        details.len,
    ))) {
        .SUCCESS => break,
        .INTR => continue,
        .ADDRINUSE => return error.AddressInUse,
        .ADDRNOTAVAIL => return error.AddressUnavailable,
        .AFNOSUPPORT => return error.AddressFamilyUnsupported,
        .NOBUFS, .NOMEM => return error.SystemResources,
        else => |err| return posix.unexpectedErrno(err),
    };
    while (true) switch (posix.errno(posix.system.listen(
        socket_fd,
        std.Io.net.default_kernel_backlog,
    ))) {
        .SUCCESS => break,
        .INTR => continue,
        .ADDRINUSE => return error.AddressInUse,
        else => |err| return posix.unexpectedErrno(err),
    };
    return .{
        .socket = socket,
        .options = if (std.Io.net.Server.AcceptOptions != void) .{
            .mode = .stream,
            .protocol = .tcp,
        },
    };
}

fn isUnavailableIpv6CallbackError(err: std.Io.net.IpAddress.ListenError) bool {
    return err == error.AddressFamilyUnsupported or err == error.AddressUnavailable;
}

pub fn authorizeInteractive(
    alloc: Allocator,
    options: InteractiveAuthorizationOptions,
) !AuthorizationResult {
    const configured_port = options.config.callback_port;
    var address = try std.Io.net.IpAddress.parse("127.0.0.1", configured_port orelse 0);
    var listener = if (configured_port != null) blk: {
        if (comptime builtin.os.tag == .windows) {
            break :blk address.listen(io_mod.getIo(), .{ .reuse_address = true }) catch
                return error.McpCallbackPortUnavailable;
        }
        break :blk listenPinnedCallback(address) catch return error.McpCallbackPortUnavailable;
    } else try address.listen(io_mod.getIo(), .{ .reuse_address = true });
    defer listener.deinit(io_mod.getIo());
    var ipv6_listener: ?std.Io.net.Server = null;
    if (configured_port) |port| {
        const ipv6_address = try std.Io.net.IpAddress.parse("::1", port);
        if (comptime builtin.os.tag == .windows) {
            ipv6_listener = ipv6_address.listen(io_mod.getIo(), .{ .reuse_address = true }) catch |err| fallback: {
                if (isUnavailableIpv6CallbackError(err)) break :fallback null;
                return error.McpCallbackPortUnavailable;
            };
        } else {
            ipv6_listener = listenPinnedCallback(ipv6_address) catch |err| fallback: {
                if (isUnavailableIpv6CallbackError(err)) break :fallback null;
                return error.McpCallbackPortUnavailable;
            };
        }
    }
    defer if (ipv6_listener) |*value| value.deinit(io_mod.getIo());
    const redirect_uri = try callbackRedirectUri(
        alloc,
        configured_port,
        listener.socket.address.getPort(),
    );
    defer alloc.free(redirect_uri);
    var context = InteractiveAuthorizationContext{
        .listener = &listener,
        .ipv6_listener = if (ipv6_listener) |*value| value else null,
        .open_ctx = options.open_ctx,
        .open_url = options.open_url,
        .cancellation = .{
            .caller = options.cancel_flag,
            .runtime = options.lifecycle_cancel_flag,
        },
    };
    return authorizeWithRedirect(
        alloc,
        .{
            .endpoint = options.endpoint,
            .challenge = options.challenge,
            .config = options.config,
            .previous_scope = options.previous_scope,
            .cancel_flag = options.cancel_flag,
            .lifecycle_cancel_flag = options.lifecycle_cancel_flag,
        },
        redirect_uri,
        &context,
        requestInteractiveAuthorization,
    );
}



pub fn authentication_error_message(err: anyerror) []const u8 {
    if (tls_verify.errorText(err)) |text| return text;
    return switch (err) {
        error.McpAuthorizationDenied => "Authorization was declined. Run the connection command again to retry",
        error.McpAuthorizationCallbackTimedOut => "Authorization timed out. Run the connection command again and finish authorization in your browser while rooie stays open",
        else => @errorName(err),
    };
}

const AuthorizationRequest = struct {
    url: []const u8,
    redirect_uri: []const u8,
    endpoint: []const u8,
    resource: []const u8,
    state: []const u8,
    code_challenge: []const u8,
    client_id: []const u8,
    scope: ?[]const u8,
};

const AuthorizationRequestFn = *const fn (
    ctx: ?*anyopaque,
    alloc: Allocator,
    request: AuthorizationRequest,
) anyerror!AuthorizationResponse;

fn authorizeWithRedirect(
    alloc: Allocator,
    options: AutomatedAuthorizationOptions,
    redirect_uri: []const u8,
    authorization_ctx: ?*anyopaque,
    request_authorization: AuthorizationRequestFn,
) !AuthorizationResult {
    try checkAuthorizationCancellation(options.cancellation());
    const endpoint = try canonicalResource(alloc, options.endpoint);
    errdefer mem_utils.free(alloc, endpoint);
    var resource = if (options.config.resource) |configured|
        try canonicalResource(alloc, configured)
    else
        try alloc.dupe(u8, endpoint);
    errdefer mem_utils.free(alloc, resource);
    var prm = try discoverResourceMetadata(
        alloc,
        resource,
        options.challenge.resource_metadata,
    );
    defer prm.deinit(alloc);
    try checkAuthorizationCancellation(options.cancellation());
    if (!std.mem.eql(u8, resource, prm.resource)) {
        const replacement = try alloc.dupe(u8, prm.resource);
        mem_utils.free(alloc, resource);
        resource = replacement;
    }
    const issuer = options.config.issuer orelse prm.authorization_servers[0];
    try validateOAuthUrlForResource(issuer, resource);
    var metadata = switch (try discoverAuthorizationMetadata(alloc, issuer)) {
        .metadata => |value| value,
        .issuer_mismatch => |mismatch| return .{ .issuer_mismatch = mismatch },
    };
    defer metadata.deinit(alloc);
    try checkAuthorizationCancellation(options.cancellation());
    try validateAuthorizationMetadataUrls(metadata, resource);
    if (!metadata.supports(.s256)) return error.PkceS256NotSupported;
    var registration = try resolveClientRegistration(
        alloc,
        metadata,
        resource,
        options.config,
        redirect_uri,
    );
    defer registration.deinit(alloc);
    try checkAuthorizationCancellation(options.cancellation());
    const scope = try requestedScope(
        alloc,
        options.config.scopes,
        options.challenge.scope,
        prm.scopes_supported,
        options.previous_scope,
        contains(metadata.scopes_supported, "offline_access"),
    );
    defer if (scope) |value| alloc.free(value);
    var verifier_entropy: [48]u8 = undefined;
    try io_mod.getIo().randomSecure(&verifier_entropy);
    var verifier_buf: [64]u8 = undefined;
    const verifier = encodeBase64UrlNoPad(
        &verifier_buf,
        &verifier_entropy,
    );
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(verifier, &digest, .{});
    var challenge_buf: [43]u8 = undefined;
    const code_challenge = encodeBase64UrlNoPad(
        &challenge_buf,
        &digest,
    );
    var state_entropy: [32]u8 = undefined;
    try io_mod.getIo().randomSecure(&state_entropy);
    var state_buf: [43]u8 = undefined;
    const state = encodeBase64UrlNoPad(
        &state_buf,
        &state_entropy,
    );
    const authorization_url = try buildAuthorizationUrl(
        alloc,
        metadata.authorization_endpoint,
        registration.client_id,
        redirect_uri,
        resource,
        state,
        code_challenge,
        scope,
    );
    defer secret.zeroAndFree(alloc, authorization_url);
    try checkAuthorizationCancellation(options.cancellation());
    var callback = try request_authorization(
        authorization_ctx,
        alloc,
        .{
            .url = authorization_url,
            .redirect_uri = redirect_uri,
            .endpoint = metadata.authorization_endpoint,
            .resource = resource,
            .state = state,
            .code_challenge = code_challenge,
            .client_id = registration.client_id,
            .scope = scope,
        },
    );
    defer callback.deinit(alloc);
    try checkAuthorizationCancellation(options.cancellation());
    validateAuthorizationResponse(
        state,
        metadata.issuer,
        metadata.authorization_response_iss_parameter_supported,
        callback,
    ) catch |err| switch (err) {
        error.AuthorizationResponseIssuerMismatch => return .{
            .issuer_mismatch = try IssuerMismatch.init(
                alloc,
                .authorization_response,
                metadata.issuer,
                callback.issuer.?,
            ),
        },
        else => return err,
    };
    var grant = try exchangeAuthorizationCode(
        alloc,
        metadata,
        registration,
        callback.code,
        verifier,
        redirect_uri,
        resource,
        scope,
    );
    errdefer grant.deinit(alloc);
    try checkAuthorizationCancellation(options.cancellation());
    const owned_issuer = try alloc.dupe(u8, metadata.issuer);
    errdefer mem_utils.free(alloc, owned_issuer);
    const authorization_endpoint = try alloc.dupe(u8, metadata.authorization_endpoint);
    errdefer mem_utils.free(alloc, authorization_endpoint);
    const token_endpoint = try alloc.dupe(u8, metadata.token_endpoint);
    errdefer mem_utils.free(alloc, token_endpoint);
    const revocation_endpoint = if (metadata.revocation_endpoint) |value|
        try alloc.dupe(u8, value)
    else
        null;
    const credentials = Credentials{
        .endpoint = endpoint,
        .resource = resource,
        .issuer = owned_issuer,
        .client_id = grant.client_id,
        .client_secret = grant.client_secret,
        .access_token = grant.access_token,
        .refresh_token = grant.refresh_token,
        .scope = grant.scope,
        .token_type = grant.token_type,
        .token_endpoint_auth_method = grant.token_endpoint_auth_method,
        .expires_at_ms = grant.expires_at_ms,
        .authorization_endpoint = authorization_endpoint,
        .token_endpoint = token_endpoint,
        .revocation_endpoint = revocation_endpoint,
    };
    grant = undefined;
    return .{ .credentials = credentials };
}

fn requestAutomatedAuthorization(
    _: ?*anyopaque,
    alloc: Allocator,
    authorization: AuthorizationRequest,
) !AuthorizationResponse {
    try validateOAuthUrlForResource(authorization.url, authorization.resource);
    var response = try request(
        alloc,
        .GET,
        authorization.url,
        null,
        null,
        &.{},
    );
    defer response.deinit(alloc);
    if (response.status.class() != .redirect) {
        return error.AuthorizationRedirectMissing;
    }
    const location = response.location orelse
        return error.AuthorizationRedirectMissing;
    try validateRedirectTarget(location, authorization.redirect_uri);
    return parseAuthorizationRedirect(alloc, location);
}

const InteractiveAuthorizationContext = struct {
    listener: *std.Io.net.Server,
    ipv6_listener: ?*std.Io.net.Server,
    open_ctx: ?*anyopaque,
    open_url: OpenUrlFn,
    cancellation: operation_control.CancellationSources,
};

const interactive_callback_timeout_ms: i32 = 5 * 60 * 1000;
const interactive_callback_poll_ms: i32 = 50;
const interactive_callback_max_accepts: usize = 16;

fn checkAuthorizationCancellation(
    cancellation: operation_control.CancellationSources,
) !void {
    if (cancellation.cancelled()) return error.Cancelled;
}

fn waitForInteractiveCallback(
    listener: *std.Io.net.Server,
    ipv6_listener: ?*std.Io.net.Server,
    cancellation: operation_control.CancellationSources,
) !*std.Io.net.Server {
    if (comptime builtin.os.tag == .windows) return error.McpAuthorizationUnsupported;
    var fds = [_]std.posix.pollfd{ .{
        .fd = listener.socket.handle,
        .events = std.posix.POLL.IN,
        .revents = 0,
    }, undefined };
    const listeners = [_]*std.Io.net.Server{ listener, ipv6_listener orelse listener };
    const listener_count: usize = if (ipv6_listener == null) 1 else 2;
    if (ipv6_listener) |value| {
        fds[1] = .{
            .fd = value.socket.handle,
            .events = std.posix.POLL.IN,
            .revents = 0,
        };
    }
    var remaining_ms = interactive_callback_timeout_ms;
    while (remaining_ms > 0) {
        try checkAuthorizationCancellation(cancellation);
        for (fds[0..listener_count]) |*fd| fd.revents = 0;
        const wait_ms = @min(remaining_ms, interactive_callback_poll_ms);
        const ready = try std.posix.poll(fds[0..listener_count], wait_ms);
        if (ready > 0) {
            for (fds[0..listener_count], listeners[0..listener_count]) |fd, ready_listener| {
                if ((fd.revents & std.posix.POLL.IN) != 0) {
                    try checkAuthorizationCancellation(cancellation);
                    return ready_listener;
                }
            }
            return error.McpAuthorizationCallbackTimedOut;
        }
        remaining_ms -= wait_ms;
    }
    return error.McpAuthorizationCallbackTimedOut;
}

fn requestInteractiveAuthorization(
    raw_ctx: ?*anyopaque,
    alloc: Allocator,
    authorization: AuthorizationRequest,
) !AuthorizationResponse {
    const ctx: *InteractiveAuthorizationContext = @ptrCast(@alignCast(raw_ctx.?));
    try checkAuthorizationCancellation(ctx.cancellation);
    if (!try ctx.open_url(ctx.open_ctx, alloc, authorization.url)) {
        return error.McpAuthorizationBrowserOpenFailed;
    }
    const max_accepts = if (ctx.ipv6_listener == null)
        1
    else
        interactive_callback_max_accepts;
    var accepts: usize = 0;
    while (accepts < max_accepts) : (accepts += 1) {
        var stream = if (comptime builtin.os.tag == .windows) blk: {
            const waited = try waitForInteractiveCallbackWindows(ctx);
            switch (waited) {
                .accepted => |accepted| break :blk accepted.stream,
                .failed => |failure| {
                    if (ctx.ipv6_listener != null and
                        (failure.err == error.ConnectionAborted or failure.err == error.WouldBlock))
                    {
                        continue;
                    }
                    return failure.err;
                },
                .timeout => return error.McpAuthorizationCallbackTimedOut,
                .cancelled => return error.Cancelled,
            }
        } else blk: {
            const listener = try waitForInteractiveCallback(ctx.listener, ctx.ipv6_listener, ctx.cancellation);
            break :blk listener.accept(io_mod.getIo()) catch |err| {
                if (ctx.ipv6_listener != null and
                    (err == error.ConnectionAborted or err == error.WouldBlock))
                {
                    continue;
                }
                return err;
            };
        };
        const response = readInteractiveAuthorizationCallback(alloc, stream) catch |err| {
            stream.close(io_mod.getIo());
            if (ctx.ipv6_listener != null and err == error.ReadFailed) continue;
            return err;
        };
        stream.close(io_mod.getIo());
        return response;
    }
    return error.InvalidAuthorizationCallback;
}

fn waitForInteractiveCallbackWindows(ctx: *InteractiveAuthorizationContext) !io_wait.AcceptWait {
    var listeners: [2]*std.Io.net.Server = .{ ctx.listener, ctx.ipv6_listener orelse ctx.listener };
    const listener_count: usize = if (ctx.ipv6_listener == null) 1 else 2;
    return io_wait.acceptAny(
        io_mod.getIo(),
        listeners[0..listener_count],
        @intCast(interactive_callback_timeout_ms),
        .{
            .primary = ctx.cancellation.caller,
            .secondary = ctx.cancellation.runtime,
        },
    );
}


fn readInteractiveAuthorizationCallback(
    alloc: Allocator,
    stream: std.Io.net.Stream,
) !AuthorizationResponse {
    setSocketTimeouts(stream.socket.handle, callback_io_timeout_seconds);
    var socket_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io_mod.getIo(), &socket_buffer);
    var request_bytes: [16 * 1024]u8 = undefined;
    var request_len: usize = 0;
    while (request_len < request_bytes.len) {
        request_bytes[request_len] = reader.interface.takeByte() catch |err| switch (err) {
            error.EndOfStream => return error.InvalidAuthorizationCallback,
            else => return err,
        };
        request_len += 1;
        if (std.mem.endsWith(u8, request_bytes[0..request_len], "\r\n\r\n")) break;
    }
    if (request_len == request_bytes.len) return error.AuthorizationCallbackTooLarge;
    const line_end = std.mem.indexOf(u8, request_bytes[0..request_len], "\r\n") orelse
        return error.InvalidAuthorizationCallback;
    const request_line = request_bytes[0..line_end];
    if (!std.mem.startsWith(u8, request_line, "GET ")) {
        return error.InvalidAuthorizationCallback;
    }
    const target_end = std.mem.indexOfScalarPos(u8, request_line, 4, ' ') orelse
        return error.InvalidAuthorizationCallback;
    const target = request_line[4..target_end];
    if (!std.mem.startsWith(u8, target, "/callback?")) {
        return error.InvalidAuthorizationCallback;
    }
    var response = parseAuthorizationRedirect(alloc, target) catch |err| {
        browser_callback.writeResponse(stream, .failed, null) catch {};
        return err;
    };
    errdefer response.deinit(alloc);
    try browser_callback.writeResponse(stream, .ok, null);
    return response;
}

fn validateRedirectTarget(location: []const u8, redirect_uri: []const u8) !void {
    const query = std.mem.indexOfScalar(u8, location, '?') orelse
        std.mem.indexOfScalar(u8, location, '#') orelse location.len;
    if (!std.mem.eql(u8, location[0..query], redirect_uri)) {
        return error.InvalidAuthorizationCallback;
    }
}

const ClientRegistration = struct {
    client_id: []u8,
    client_secret: ?[]u8,
    token_endpoint_auth_method: []u8,
    fn deinit(self: *ClientRegistration, alloc: Allocator) void {
        alloc.free(self.client_id);
        if (self.client_secret) |value| secret.zeroAndFree(alloc, value);
        alloc.free(self.token_endpoint_auth_method);
        self.* = undefined;
    }
};

const HttpResponse = struct {
    status: std.http.Status,
    body: []u8,
    location: ?[]u8 = null,
    content_type: ?[]u8 = null,
    fn deinit(self: *HttpResponse, alloc: Allocator) void {
        secret.zeroAndFree(alloc, self.body);
        if (self.location) |value| secret.zeroAndFree(alloc, value);
        if (self.content_type) |value| alloc.free(value);
        self.* = undefined;
    }
};

fn discoverResourceMetadata(
    alloc: Allocator,
    resource: []const u8,
    challenged_url: ?[]const u8,
) !ResourceMetadata {
    if (challenged_url) |url| {
        try validateOAuthUrlForResource(url, resource);
        var response = try request(alloc, .GET, url, null, null, &.{});
        defer response.deinit(alloc);
        if (response.status != .ok) return error.ProtectedResourceMetadataUnavailable;
        try validateJsonContentType(response.content_type);
        return parseResourceMetadata(alloc, response.body, resource);
    }
    const urls = try protectedResourceMetadataUrls(alloc, resource);
    defer freeStrings(alloc, urls);
    for (urls) |url| {
        var response = request(alloc, .GET, url, null, null, &.{}) catch continue;
        defer response.deinit(alloc);
        if (response.status != .ok) continue;
        try validateJsonContentType(response.content_type);
        return parseResourceMetadata(alloc, response.body, resource);
    }
    return error.ProtectedResourceMetadataUnavailable;
}

fn discoverAuthorizationMetadata(
    alloc: Allocator,
    issuer: []const u8,
) !AuthorizationMetadataOutcome {
    const urls = try authorizationMetadataUrls(alloc, issuer);
    defer freeStrings(alloc, urls);
    for (urls) |url| {
        var response = request(alloc, .GET, url, null, null, &.{}) catch continue;
        defer response.deinit(alloc);
        if (response.status != .ok) continue;
        try validateJsonContentType(response.content_type);
        return parseAuthorizationMetadataOutcome(alloc, response.body, issuer);
    }
    return error.AuthorizationMetadataUnavailable;
}

fn resolveClientRegistration(
    alloc: Allocator,
    metadata: AuthorizationMetadata,
    resource: []const u8,
    config: ClientConfig,
    redirect_uri: []const u8,
) !ClientRegistration {
    if (config.client_id) |client_id| {
        const owned_client_id = try alloc.dupe(u8, client_id);
        errdefer mem_utils.free(alloc, owned_client_id);
        const client_secret = if (config.client_secret) |value|
            try alloc.dupe(u8, value)
        else
            null;
        errdefer if (client_secret) |value| secret.zeroAndFree(alloc, value);
        const auth_method = try alloc.dupe(
            u8,
            try chooseTokenEndpointAuthMethod(
                metadata,
                config.client_secret != null,
            ),
        );
        return .{
            .client_id = owned_client_id,
            .client_secret = client_secret,
            .token_endpoint_auth_method = auth_method,
        };
    }
    if (metadata.client_id_metadata_document_supported) {
        if (config.client_metadata_url) |url| {
            try validateOAuthUrlForResource(url, resource);
            const client_id = try alloc.dupe(u8, url);
            errdefer mem_utils.free(alloc, client_id);
            return .{
                .client_id = client_id,
                .client_secret = null,
                .token_endpoint_auth_method = try alloc.dupe(
                    u8,
                    try chooseTokenEndpointAuthMethod(metadata, false),
                ),
            };
        }
    }
    const registration_endpoint = metadata.registration_endpoint orelse
        return error.ClientRegistrationUnavailable;
    try validateOAuthUrlForResource(registration_endpoint, resource);
    const auth_method = try chooseTokenEndpointAuthMethod(metadata, false);
    var payload: std.Io.Writer.Allocating = .init(alloc);
    defer payload.deinit();
    try payload.writer.writeAll(
        "{\"client_name\":\"rooie\",\"application_type\":\"native\",\"redirect_uris\":[",
    );
    try std.json.Stringify.value(redirect_uri, .{}, &payload.writer);
    try payload.writer.writeAll("],\"response_types\":[\"code\"],\"grant_types\":[\"authorization_code\"");
    if (metadata.supports(.refresh_token)) {
        try payload.writer.writeAll(",\"refresh_token\"");
    }
    try payload.writer.writeAll("],\"token_endpoint_auth_method\":");
    try std.json.Stringify.value(auth_method, .{}, &payload.writer);
    try payload.writer.writeByte('}');
    var response = try request(
        alloc,
        .POST,
        registration_endpoint,
        payload.written(),
        "application/json",
        &.{},
    );
    defer response.deinit(alloc);
    if (response.status != .created and response.status != .ok) {
        return error.ClientRegistrationFailed;
    }
    try validateJsonContentType(response.content_type);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, response.body, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.ClientRegistrationFailed;
    const object = parsed.value.object;
    const client_id = try dupeRequiredSecret(alloc, object, "client_id");
    errdefer mem_utils.free(alloc, client_id);
    const client_secret = try dupeOptionalSecret(alloc, object, "client_secret");
    errdefer if (client_secret) |value| secret.zeroAndFree(alloc, value);
    const returned_method = if (object.get("token_endpoint_auth_method")) |value|
        if (value == .string and value.string.len > 0)
            value.string
        else
            auth_method
    else
        auth_method;
    const owned_method = try alloc.dupe(u8, returned_method);
    return .{
        .client_id = client_id,
        .client_secret = client_secret,
        .token_endpoint_auth_method = owned_method,
    };
}

fn chooseTokenEndpointAuthMethod(
    metadata: AuthorizationMetadata,
    has_secret: bool,
) ![]const u8 {
    if (has_secret and metadata.supports(.client_secret_basic)) return "client_secret_basic";
    if (has_secret and metadata.supports(.client_secret_post)) return "client_secret_post";
    if (metadata.supports(.none)) return "none";
    if (!has_secret and metadata.supports(.s256)) return "none";
    if (metadata.supports(.client_secret_basic)) return "client_secret_basic";
    if (metadata.supports(.client_secret_post)) return "client_secret_post";
    return error.UnsupportedTokenEndpointAuthenticationMethod;
}

fn buildAuthorizationUrl(
    alloc: Allocator,
    endpoint: []const u8,
    client_id: []const u8,
    redirect_uri: []const u8,
    resource: []const u8,
    state: []const u8,
    code_challenge: []const u8,
    scope: ?[]const u8,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    try out.writer.writeAll(endpoint);
    try out.writer.writeByte(if (std.mem.indexOfScalar(u8, endpoint, '?') == null) '?' else '&');
    var form: Form = .{};
    try form.append(&out.writer, "response_type", "code");
    try form.append(&out.writer, "client_id", client_id);
    try form.append(&out.writer, "redirect_uri", redirect_uri);
    try form.append(&out.writer, "resource", resource);
    try form.append(&out.writer, "state", state);
    try form.append(&out.writer, "code_challenge", code_challenge);
    try form.append(&out.writer, "code_challenge_method", "S256");
    if (scope) |value| try form.append(&out.writer, "scope", value);
    return out.toOwnedSlice();
}

const TokenGrant = struct {
    client_id: []u8,
    client_secret: ?[]u8,
    access_token: []u8,
    refresh_token: ?[]u8,
    scope: []u8,
    token_type: []u8,
    token_endpoint_auth_method: []u8,
    expires_at_ms: i64,
    fn deinit(self: *TokenGrant, alloc: Allocator) void {
        alloc.free(self.client_id);
        if (self.client_secret) |value| secret.zeroAndFree(alloc, value);
        secret.zeroAndFree(alloc, self.access_token);
        if (self.refresh_token) |value| secret.zeroAndFree(alloc, value);
        alloc.free(self.scope);
        alloc.free(self.token_type);
        alloc.free(self.token_endpoint_auth_method);
        self.* = undefined;
    }
};

const TokenEndpointAuthentication = struct {
    authorization: ?[]u8 = null,
    header: [1]std.http.Header = undefined,
    fn deinit(self: *TokenEndpointAuthentication, alloc: Allocator) void {
        if (self.authorization) |value| secret.zeroAndFree(alloc, value);
        self.* = .{};
    }
    fn headers(self: *TokenEndpointAuthentication) []const std.http.Header {
        if (self.authorization != null) return self.header[0..1];
        return &.{};
    }
};

fn tokenEndpointAuthentication(
    alloc: Allocator,
    form: *Form,
    writer: *std.Io.Writer,
    method: []const u8,
    client_id: []const u8,
    client_secret: ?[]const u8,
) !TokenEndpointAuthentication {
    if (std.mem.eql(u8, method, "none")) {
        try form.append(writer, "client_id", client_id);
        return .{};
    }
    if (std.mem.eql(u8, method, "client_secret_post")) {
        try form.append(writer, "client_id", client_id);
        try form.append(
            writer,
            "client_secret",
            client_secret orelse return error.ClientSecretMissing,
        );
        return .{};
    }
    if (!std.mem.eql(u8, method, "client_secret_basic")) {
        return error.UnsupportedTokenEndpointAuthenticationMethod;
    }
    const value = client_secret orelse return error.ClientSecretMissing;
    var pair: std.Io.Writer.Allocating = .init(alloc);
    defer {
        @memset(pair.written(), 0);
        pair.deinit();
    }
    try percentEncode(&pair.writer, client_id);
    try pair.writer.writeByte(':');
    try percentEncode(&pair.writer, value);
    const encoded = try alloc.alloc(
        u8,
        std.base64.standard.Encoder.calcSize(pair.written().len),
    );
    defer secret.zeroAndFree(alloc, encoded);
    _ = std.base64.standard.Encoder.encode(encoded, pair.written());
    const authorization = try std.fmt.allocPrint(alloc, "Basic {s}", .{encoded});
    return .{
        .authorization = authorization,
        .header = .{.{
            .name = "Authorization",
            .value = authorization,
        }},
    };
}

fn exchangeAuthorizationCode(
    alloc: Allocator,
    metadata: AuthorizationMetadata,
    registration: ClientRegistration,
    code: []const u8,
    verifier: []const u8,
    redirect_uri: []const u8,
    resource: []const u8,
    requested_scope: ?[]const u8,
) !TokenGrant {
    try validateOAuthUrlForResource(metadata.token_endpoint, resource);
    var form_writer: std.Io.Writer.Allocating = .init(alloc);
    defer {
        @memset(form_writer.written(), 0);
        form_writer.deinit();
    }
    var form: Form = .{};
    try form.append(&form_writer.writer, "grant_type", "authorization_code");
    try form.append(&form_writer.writer, "code", code);
    try form.append(&form_writer.writer, "redirect_uri", redirect_uri);
    try form.append(&form_writer.writer, "code_verifier", verifier);
    try form.append(&form_writer.writer, "resource", resource);
    var auth = try tokenEndpointAuthentication(
        alloc,
        &form,
        &form_writer.writer,
        registration.token_endpoint_auth_method,
        registration.client_id,
        registration.client_secret,
    );
    defer auth.deinit(alloc);
    var response = try request(
        alloc,
        .POST,
        metadata.token_endpoint,
        form_writer.written(),
        "application/x-www-form-urlencoded",
        auth.headers(),
    );
    defer response.deinit(alloc);
    if (response.status != .ok) return error.TokenExchangeFailed;
    try validateJsonContentType(response.content_type);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, response.body, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidTokenResponse;
    const object = parsed.value.object;
    const access_token = try dupeRequiredSecret(alloc, object, "access_token");
    errdefer secret.zeroAndFree(alloc, access_token);
    if (!validAccessToken(access_token)) return error.InvalidTokenResponse;
    const refresh_token = try dupeOptionalSecret(alloc, object, "refresh_token");
    errdefer if (refresh_token) |value| secret.zeroAndFree(alloc, value);
    const token_type = try dupeOptionalStringDefault(alloc, object, "token_type", "Bearer");
    errdefer mem_utils.free(alloc, token_type);
    if (!std.ascii.eqlIgnoreCase(token_type, "Bearer")) return error.InvalidTokenResponse;
    const scope = try dupeOptionalStringDefault(
        alloc,
        object,
        "scope",
        requested_scope orelse "",
    );
    errdefer mem_utils.free(alloc, scope);
    const expires_at_ms = try tokenExpiresAt(object, io_mod.milliTimestamp());
    const client_id = try alloc.dupe(u8, registration.client_id);
    errdefer mem_utils.free(alloc, client_id);
    const client_secret = if (registration.client_secret) |value|
        try alloc.dupe(u8, value)
    else
        null;
    errdefer if (client_secret) |value| secret.zeroAndFree(alloc, value);
    const auth_method = try alloc.dupe(
        u8,
        registration.token_endpoint_auth_method,
    );
    errdefer mem_utils.free(alloc, auth_method);
    return .{
        .client_id = client_id,
        .client_secret = client_secret,
        .access_token = access_token,
        .refresh_token = refresh_token,
        .scope = scope,
        .token_type = token_type,
        .token_endpoint_auth_method = auth_method,
        .expires_at_ms = expires_at_ms,
    };
}

fn revokeToken(
    alloc: Allocator,
    credentials: Credentials,
    endpoint: []const u8,
    token: []const u8,
    hint: []const u8,
) !void {
    var form_writer: std.Io.Writer.Allocating = .init(alloc);
    defer {
        @memset(form_writer.written(), 0);
        form_writer.deinit();
    }
    var form: Form = .{};
    try form.append(&form_writer.writer, "token", token);
    try form.append(&form_writer.writer, "token_type_hint", hint);
    var auth = try tokenEndpointAuthentication(
        alloc,
        &form,
        &form_writer.writer,
        credentials.token_endpoint_auth_method,
        credentials.client_id,
        credentials.client_secret,
    );
    defer auth.deinit(alloc);
    var response = try request(
        alloc,
        .POST,
        endpoint,
        form_writer.written(),
        "application/x-www-form-urlencoded",
        auth.headers(),
    );
    defer response.deinit(alloc);
    if (response.status != .ok) return error.TokenRevocationFailed;
}

fn request(
    alloc: Allocator,
    method: std.http.Method,
    url: []const u8,
    payload: ?[]const u8,
    content_type: ?[]const u8,
    extra_headers: []const std.http.Header,
) !HttpResponse {
    const uri = std.Uri.parse(url) catch return error.InvalidMcpAuthEndpoint;
    if (!isSecureOrLoopback(uri) or uri.user != null or
        uri.password != null or uri.fragment != null)
    {
        return error.InsecureMcpAuthEndpoint;
    }
    var client: std.http.Client = .{ .allocator = alloc, .io = io_mod.getIo() };
    defer client.deinit();
    var http_request = try client.request(method, uri, .{
        .redirect_behavior = .unhandled,
        .headers = .{
            .content_type = if (content_type) |value|
                .{ .override = value }
            else
                .default,
            .accept_encoding = .omit,
        },
        .extra_headers = extra_headers,
    });
    defer http_request.deinit();
    if (http_request.connection) |connection| {
        setSocketTimeouts(
            connection.stream_writer.stream.socket.handle,
            request_timeout_seconds,
        );
    }
    if (payload) |body| {
        try http_request.sendBodyComplete(@constCast(body));
    } else {
        try http_request.sendBodiless();
    }
    var response = try http_request.receiveHead(&.{});
    const location = if (response.head.location) |value|
        try alloc.dupe(u8, value)
    else
        null;
    errdefer if (location) |value| secret.zeroAndFree(alloc, value);
    const response_content_type = if (response.head.content_type) |value|
        try alloc.dupe(u8, value)
    else
        null;
    errdefer if (response_content_type) |value| mem_utils.free(alloc, value);
    var transfer_buffer: [16 * 1024]u8 = undefined;
    const reader = response.reader(&transfer_buffer);
    const body = reader.allocRemaining(
        alloc,
        .limited(max_document_bytes),
    ) catch |err| switch (err) {
        error.StreamTooLong => return error.McpAuthDocumentTooLarge,
        else => return err,
    };
    return .{
        .status = response.head.status,
        .body = body,
        .location = location,
        .content_type = response_content_type,
    };
}

fn validateJsonContentType(content_type: ?[]const u8) !void {
    const value = content_type orelse
        return error.InvalidOAuthResponseContentType;
    const separator = std.mem.findScalar(u8, value, ';') orelse value.len;
    const media_type = std.mem.trim(u8, value[0..separator], " \t");
    if (!std.ascii.eqlIgnoreCase(media_type, "application/json")) {
        return error.InvalidOAuthResponseContentType;
    }
}

fn setSocketTimeouts(socket: std.posix.socket_t, seconds: i64) void {
    if (comptime builtin.os.tag == .windows) {
        return;
    }
    const timeout = std.posix.timeval{ .sec = @intCast(seconds), .usec = 0 };
    const receive_rc = std.c.setsockopt(
        socket,
        std.c.SOL.SOCKET,
        std.c.SO.RCVTIMEO,
        &timeout,
        @sizeOf(std.posix.timeval),
    );
    if (receive_rc != 0) {
        const err = std.posix.errno(receive_rc);
        debug_trace.logf(
            "mcp",
            "OAuth receive timeout setup failed errno={s}",
            .{@tagName(err)},
        );
    }
    const send_rc = std.c.setsockopt(
        socket,
        std.c.SOL.SOCKET,
        std.c.SO.SNDTIMEO,
        &timeout,
        @sizeOf(std.posix.timeval),
    );
    if (send_rc != 0) {
        const err = std.posix.errno(send_rc);
        debug_trace.logf(
            "mcp",
            "OAuth send timeout setup failed errno={s}",
            .{@tagName(err)},
        );
    }
}

fn dupeRequiredSecret(
    alloc: Allocator,
    object: std.json.ObjectMap,
    key: []const u8,
) ![]u8 {
    const value = object.get(key) orelse return error.InvalidOAuthResponse;
    if (value != .string or value.string.len == 0) return error.InvalidOAuthResponse;
    return alloc.dupe(u8, value.string);
}

fn dupeOptionalSecret(
    alloc: Allocator,
    object: std.json.ObjectMap,
    key: []const u8,
) !?[]u8 {
    const value = object.get(key) orelse return null;
    if (value == .null) return null;
    if (value != .string or value.string.len == 0) return error.InvalidOAuthResponse;
    return try alloc.dupe(u8, value.string);
}

fn dupeOptionalString(
    alloc: Allocator,
    object: std.json.ObjectMap,
    key: []const u8,
) !?[]u8 {
    const value = object.get(key) orelse return null;
    if (value == .null) return null;
    if (value != .string) return error.InvalidOAuthResponse;
    return try alloc.dupe(u8, value.string);
}

fn dupeOptionalStringDefault(
    alloc: Allocator,
    object: std.json.ObjectMap,
    key: []const u8,
    default: []const u8,
) ![]u8 {
    const value = object.get(key) orelse return alloc.dupe(u8, default);
    if (value == .null) return alloc.dupe(u8, default);
    if (value != .string) return error.InvalidOAuthResponse;
    return alloc.dupe(u8, value.string);
}

fn tokenExpiresAt(object: std.json.ObjectMap, now_ms: i64) !i64 {
    const value = object.get("expires_in") orelse return std.math.maxInt(i64);
    if (value != .integer or value.integer < 0) return error.InvalidTokenResponse;
    return std.math.add(
        i64,
        now_ms,
        std.math.mul(i64, value.integer, 1000) catch std.math.maxInt(i64),
    ) catch std.math.maxInt(i64);
}

fn isSecureOrLoopback(uri: std.Uri) bool {
    return std.ascii.eqlIgnoreCase(uri.scheme, "https") or isLoopbackUri(uri);
}

fn validateAuthorizationMetadataUrls(
    metadata: AuthorizationMetadata,
    resource: []const u8,
) !void {
    try validateOAuthUrlForResource(metadata.authorization_endpoint, resource);
    try validateOAuthUrlForResource(metadata.token_endpoint, resource);
    if (metadata.registration_endpoint) |url| {
        try validateOAuthUrlForResource(url, resource);
    }
    if (metadata.revocation_endpoint) |url| {
        try validateOAuthUrlForResource(url, resource);
    }
}

fn validateOAuthUrlForResource(
    candidate: []const u8,
    resource: []const u8,
) !void {
    const candidate_uri = std.Uri.parse(candidate) catch
        return error.InvalidMcpAuthEndpoint;
    if (candidate_uri.user != null or candidate_uri.password != null or
        candidate_uri.fragment != null)
    {
        return error.InsecureMcpAuthEndpoint;
    }
    if (!isSecureOrLoopback(candidate_uri)) return error.InsecureMcpAuthEndpoint;
    switch (endpointRefusal(candidate, resource) orelse return) {
        .insecure => return error.InsecureMcpAuthEndpoint,
        .internal => return error.InternalMcpAuthEndpoint,
    }
}

fn originAlloc(alloc: Allocator, uri: std.Uri) ![]u8 {
    const host_component = uri.host orelse return error.InvalidMcpAuthEndpoint;
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const host = try host_component.toRaw(&host_buf);
    const scheme = try std.ascii.allocLowerString(alloc, uri.scheme);
    defer alloc.free(scheme);
    const canonical_host = try std.ascii.allocLowerString(alloc, host);
    defer alloc.free(canonical_host);
    const default_port = (std.ascii.eqlIgnoreCase(uri.scheme, "https") and uri.port == 443) or
        (std.ascii.eqlIgnoreCase(uri.scheme, "http") and uri.port == 80);
    if (uri.port) |port| {
        if (!default_port) return std.fmt.allocPrint(
            alloc,
            "{s}://{s}:{d}",
            .{ scheme, canonical_host, port },
        );
    }
    return std.fmt.allocPrint(alloc, "{s}://{s}", .{ scheme, canonical_host });
}

fn rawPathAlloc(alloc: Allocator, uri: std.Uri) ![]u8 {
    var buffer: [4096]u8 = undefined;
    const path = try uri.path.toRaw(&buffer);
    return alloc.dupe(u8, if (path.len == 0) "/" else path);
}

fn requiredString(object: std.json.ObjectMap, key: []const u8) ![]const u8 {
    const value = object.get(key) orelse return error.MissingMetadataField;
    if (value != .string or value.string.len == 0) return error.InvalidMetadataField;
    return value.string;
}

fn dupeRequiredUrl(alloc: Allocator, object: std.json.ObjectMap, key: []const u8) ![]u8 {
    const value = try requiredString(object, key);
    const uri = std.Uri.parse(value) catch return error.InvalidMetadataUrl;
    if (!isSecureOrLoopback(uri) or uri.fragment != null) return error.InvalidMetadataUrl;
    return alloc.dupe(u8, value);
}

fn dupeOptionalUrl(alloc: Allocator, object: std.json.ObjectMap, key: []const u8) !?[]u8 {
    const value = object.get(key) orelse return null;
    if (value == .null) return null;
    if (value != .string or value.string.len == 0) return error.InvalidMetadataUrl;
    const uri = std.Uri.parse(value.string) catch return error.InvalidMetadataUrl;
    if (!isSecureOrLoopback(uri) or uri.fragment != null) return error.InvalidMetadataUrl;
    return try alloc.dupe(u8, value.string);
}

fn optionalBool(object: std.json.ObjectMap, key: []const u8) ?bool {
    const value = object.get(key) orelse return null;
    return if (value == .bool) value.bool else null;
}

fn dupeRequiredStringArray(
    alloc: Allocator,
    object: std.json.ObjectMap,
    key: []const u8,
) ![][]u8 {
    const value = object.get(key) orelse return error.MissingMetadataField;
    return dupeStringArray(alloc, value);
}

fn dupeOptionalStringArray(
    alloc: Allocator,
    object: std.json.ObjectMap,
    key: []const u8,
) ![][]u8 {
    const value = object.get(key) orelse return &.{};
    return dupeStringArray(alloc, value);
}

fn dupeOptionalStringArrayDefault(
    alloc: Allocator,
    object: std.json.ObjectMap,
    key: []const u8,
    default_value: []const u8,
) ![][]u8 {
    const value = object.get(key) orelse {
        const result = try alloc.alloc([]u8, 1);
        errdefer mem_utils.free(alloc, result);
        result[0] = try alloc.dupe(u8, default_value);
        return result;
    };
    return dupeStringArray(alloc, value);
}

fn dupeStringArray(alloc: Allocator, value: std.json.Value) ![][]u8 {
    if (value != .array) return error.InvalidMetadataField;
    if (value.array.items.len == 0) return &.{};
    const result = try alloc.alloc([]u8, value.array.items.len);
    errdefer mem_utils.free(alloc, result);
    var initialized: usize = 0;
    errdefer for (result[0..initialized]) |item| mem_utils.free(alloc, item);
    for (value.array.items, 0..) |item, index| {
        if (item != .string or item.string.len == 0) return error.InvalidMetadataField;
        result[index] = try alloc.dupe(u8, item.string);
        initialized += 1;
    }
    return result;
}

fn contains(values: []const []const u8, needle: []const u8) bool {
    for (values) |value| if (std.mem.eql(u8, value, needle)) return true;
    return false;
}

fn resourceCoversEndpoint(resource: []const u8, endpoint: []const u8) bool {
    if (std.mem.eql(u8, resource, endpoint)) return true;
    if (!std.mem.startsWith(u8, endpoint, resource)) return false;
    if (resource.len == 0 or resource[resource.len - 1] == '/') return true;
    return endpoint.len > resource.len and endpoint[resource.len] == '/';
}

fn appendScopeTokens(
    alloc: Allocator,
    tokens: *std.ArrayList([]const u8),
    maybe_scope: ?[]const u8,
) !void {
    const scope = maybe_scope orelse return;
    var it = std.mem.tokenizeAny(u8, scope, " \t\r\n");
    while (it.next()) |token| try appendUnique(tokens, alloc, token);
}

fn appendUnique(
    tokens: *std.ArrayList([]const u8),
    alloc: Allocator,
    value: []const u8,
) !void {
    if (value.len == 0) return;
    if (value.len > max_scope_token_bytes) return error.InvalidOAuthScope;
    for (value) |byte| {
        if (byte == 0x21 or
            (byte >= 0x23 and byte <= 0x5b) or
            (byte >= 0x5d and byte <= 0x7e))
        {
            continue;
        }
        return error.InvalidOAuthScope;
    }
    for (tokens.items) |existing| if (std.mem.eql(u8, existing, value)) return;
    if (tokens.items.len >= max_scope_tokens) return error.TooManyOAuthScopes;
    try tokens.append(alloc, value);
}

fn freeStrings(alloc: Allocator, values: []const []u8) void {
    if (values.len == 0) return;
    for (values) |value| alloc.free(value);
    alloc.free(values);
}

fn freeStringList(alloc: Allocator, values: *std.ArrayList([]u8)) void {
    for (values.items) |value| alloc.free(value);
    values.deinit(alloc);
}

fn fuzzAuthorizationParsers(_: void, smith: *std.testing.Smith) !void {
    const alloc = std.testing.allocator;
    var input_buffer: [2048]u8 = undefined;
    const input_len: usize = @intCast(smith.slice(&input_buffer));
    const input = input_buffer[0..input_len];
    if (parseChallenge(alloc, input)) |challenge_value| {
        var challenge = challenge_value;
        challenge.deinit(alloc);
    } else |_| {}
    if (parseAuthorizationRedirect(alloc, input)) |response_value| {
        var response = response_value;
        response.deinit(alloc);
    } else |_| {}
    if (parseResourceMetadata(
        alloc,
        input,
        "https://api.example.com/mcp",
    )) |metadata_value| {
        var metadata = metadata_value;
        metadata.deinit(alloc);
    } else |_| {}
    if (parseAuthorizationMetadata(
        alloc,
        input,
        "https://login.example.com",
    )) |metadata_value| {
        var metadata = metadata_value;
        metadata.deinit(alloc);
    } else |_| {}
}

test "authorization metadata cannot point contacted requests at internal addresses" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const internal = [_][]const u8{
        "https://10.0.0.5/t",
        "https://127.0.0.1/t",
        "http://localhost:9/t",
        "https://localhost./t",
        "https://169.254.169.254/t",
        "https://metadata.google.internal/t",
        "https://[::1]/t",
        "https://[fd00::1]/t",
    };
    for (internal) |url| {
        const token_doc = try std.fmt.allocPrint(alloc, "{{\"issuer\":\"https://auth.example.com\",\"authorization_endpoint\":\"https://auth.example.com/a\",\"token_endpoint\":\"{s}\",\"code_challenge_methods_supported\":[\"S256\"]}}", .{url});
        if (parseAuthorizationMetadata(alloc, token_doc, "https://auth.example.com")) |value| {
            var metadata = value;
            defer metadata.deinit(alloc);
            try std.testing.expectError(error.InternalMcpAuthEndpoint, validateOAuthUrlForResource(metadata.token_endpoint, "https://mcp.example.com/mcp"));
        } else |err| try std.testing.expectEqual(error.InternalMcpAuthEndpoint, err);
        const registration_doc = try std.fmt.allocPrint(alloc, "{{\"issuer\":\"https://auth.example.com\",\"authorization_endpoint\":\"https://auth.example.com/a\",\"token_endpoint\":\"https://auth.example.com/t\",\"registration_endpoint\":\"{s}\",\"code_challenge_methods_supported\":[\"S256\"]}}", .{url});
        if (parseAuthorizationMetadata(alloc, registration_doc, "https://auth.example.com")) |value| {
            var metadata = value;
            defer metadata.deinit(alloc);
            try std.testing.expectError(error.InternalMcpAuthEndpoint, validateOAuthUrlForResource(metadata.registration_endpoint.?, "https://mcp.example.com/mcp"));
        } else |err| try std.testing.expectEqual(error.InternalMcpAuthEndpoint, err);
        const revocation_doc = try std.fmt.allocPrint(alloc, "{{\"issuer\":\"https://auth.example.com\",\"authorization_endpoint\":\"https://auth.example.com/a\",\"token_endpoint\":\"https://auth.example.com/t\",\"revocation_endpoint\":\"{s}\",\"code_challenge_methods_supported\":[\"S256\"]}}", .{url});
        if (parseAuthorizationMetadata(alloc, revocation_doc, "https://auth.example.com")) |value| {
            var metadata = value;
            defer metadata.deinit(alloc);
            try std.testing.expectError(error.InternalMcpAuthEndpoint, validateOAuthUrlForResource(metadata.revocation_endpoint.?, "https://mcp.example.com/mcp"));
        } else |err| try std.testing.expectEqual(error.InternalMcpAuthEndpoint, err);
    }
    const browser_doc = "{\"issuer\":\"https://auth.example.com\",\"authorization_endpoint\":\"https://10.0.0.5/a\",\"token_endpoint\":\"https://auth.example.com/t\",\"code_challenge_methods_supported\":[\"S256\"]}";
    var metadata = try parseAuthorizationMetadata(alloc, browser_doc, "https://auth.example.com");
    defer metadata.deinit(alloc);
    const loopback_doc = "{\"issuer\":\"https://auth.example.com\",\"authorization_endpoint\":\"https://auth.example.com/a\",\"token_endpoint\":\"http://127.0.0.1:9/t\",\"registration_endpoint\":\"http://localhost:9/r\",\"code_challenge_methods_supported\":[\"S256\"]}";
    var loopback_metadata = try parseAuthorizationMetadata(alloc, loopback_doc, "https://auth.example.com");
    defer loopback_metadata.deinit(alloc);
    try std.testing.expectError(error.InternalMcpAuthEndpoint, validateOAuthUrlForResource(loopback_metadata.token_endpoint, "https://mcp.example.com/mcp"));
    try validateOAuthUrlForResource(loopback_metadata.token_endpoint, "http://127.0.0.1:8000/mcp");
    try std.testing.expectError(error.InternalMcpAuthEndpoint, validateOAuthUrlForResource("https://10.0.0.5/t", "http://127.0.0.1:8000/mcp"));
    try validateOAuthUrlForResource("https://auth.example.com/t", "https://mcp.example.com/mcp");
    try std.testing.expectError(error.InsecureMcpAuthEndpoint, validateOAuthUrlForResource("http://auth.example.com/t", "https://mcp.example.com/mcp"));
}

test "loopback host names include non-canonical ipv6 forms" {
    const loopback = [_][]const u8{
        "localhost",
        "LOCALHOST.",
        "api.localhost",
        "api.LOCALHOST.",
        "127.0.0.1",
        "127.255.255.254",
        "[127.0.0.1]",
        "::1",
        "[::1]",
        "0:0:0:0:0:0:0:1",
        "[0:0:0:0:0:0:0:1]",
        "::ffff:127.0.0.1",
        "::FFFF:7F00:1",
        "[::ffff:7f00:1]",
        "0:0:0:0:0:ffff:7f00:1",
        "::7f00:1",
        "::127.0.0.1",
    };
    for (loopback) |host| try std.testing.expect(isLoopbackHostName(host));
    const not_loopback = [_][]const u8{
        "::",
        "0:0:0:0:0:0:0:0",
        "::ffff:0a00:1",
        "::ffff:10.0.0.1",
        "10.0.0.1",
        "8.8.8.8",
        "2606:4700:4700::1111",
        "metadata",
        "localhost.example.com",
    };
    for (not_loopback) |host| try std.testing.expect(!isLoopbackHostName(host));
}

test "internal host names include non-canonical ipv6 forms" {
    const internal = [_][]const u8{
        "metadata",
        "METADATA.",
        "metadata.google.internal",
        "metadata.azure.internal",
        "0.0.0.0",
        "0.1.2.3",
        "10.0.0.1",
        "10.255.255.255",
        "100.64.0.1",
        "100.127.255.254",
        "127.0.0.1",
        "169.254.169.254",
        "172.16.0.1",
        "172.31.255.255",
        "192.0.0.1",
        "192.0.2.1",
        "192.88.99.1",
        "192.168.1.1",
        "198.18.0.1",
        "198.19.255.255",
        "198.51.100.1",
        "203.0.113.1",
        "224.0.0.1",
        "239.255.255.255",
        "240.0.0.1",
        "255.255.255.255",
        "::",
        "[::]",
        "0:0:0:0:0:0:0:0",
        "::1",
        "[0:0:0:0:0:0:0:1]",
        "fd00::1",
        "[FD00::1]",
        "fd00:0:0:0:0:0:0:1",
        "fe80::1",
        "[FE80::1]",
        "fe80:0:0:0:0:0:0:1",
        "febf::1",
        "fec0::1",
        "ff02::1",
        "[FF02::1]",
        "::ffff:0a00:1",
        "::FFFF:0A00:1",
        "0:0:0:0:0:ffff:0a00:1",
        "::ffff:127.0.0.1",
        "::ffff:127.0.0.01",
        "::ffff:10.0.0.1",
        "::7f00:1",
        "::10.0.0.1",
        "::127.0.0.1",
        "2001:db8::1",
        "[2001:db8::1]",
        "2001::1",
        "2002::1",
        "3fff::1",
        "100::1",
        "64:ff9b::1",
        "127.0.0.01",
    };
    for (internal) |host| try std.testing.expect(isInternalHostName(host));
    const public = [_][]const u8{
        "8.8.8.8",
        "1.1.1.1",
        "93.184.216.34",
        "100.63.255.255",
        "100.128.0.1",
        "172.15.255.255",
        "172.32.0.1",
        "192.169.0.1",
        "198.17.0.1",
        "198.20.0.1",
        "203.0.114.1",
        "2606:4700:4700::1111",
        "[2606:4700:4700::1111]",
        "2001:4860:4860::8888",
        "2a00:1450:4001:81e::200e",
        "::ffff:8.8.8.8",
        "::ffff:808:808",
        "::808:808",
        "example.com",
    };
    for (public) |host| try std.testing.expect(!isInternalHostName(host));
}

test "endpoint refusal and metadata checks reject non-canonical internal ipv6 addresses" {
    try std.testing.expectEqual(null, endpointRefusal("https://8.8.8.8/t", "https://mcp.example.com/mcp"));
    try std.testing.expectEqual(null, endpointRefusal("https://[2606:4700:4700::1111]/t", "https://mcp.example.com/mcp"));
    try std.testing.expectEqual(.internal, endpointRefusal("https://[::ffff:0a00:1]/t", "https://mcp.example.com/mcp"));
    try std.testing.expectEqual(.internal, endpointRefusal("https://[0:0:0:0:0:0:0:1]/t", "https://mcp.example.com/mcp"));
    try std.testing.expectEqual(null, endpointRefusal("https://[::ffff:7f00:1]/t", "http://127.0.0.1:8000/mcp"));
    try std.testing.expectEqual(null, endpointRefusal("https://[0:0:0:0:0:0:0:1]/t", "http://localhost:8000/mcp"));
    try std.testing.expectEqual(.internal, endpointRefusal("https://[::ffff:0a00:1]/t", "http://127.0.0.1:8000/mcp"));
    try std.testing.expect(!isContactedMetadataEndpoint("https://[::ffff:0a00:1]/t"));
    try std.testing.expect(!isContactedMetadataEndpoint("https://[0:0:0:0:0:0:0:0]/t"));
    try std.testing.expect(!isContactedMetadataEndpoint("https://[fd00:0:0:0:0:0:0:1]/t"));
    try std.testing.expect(isContactedMetadataEndpoint("https://8.8.8.8/t"));
    try std.testing.expect(isContactedMetadataEndpoint("https://[2001:4860:4860::8888]/t"));
    try std.testing.expect(isContactedMetadataEndpoint("https://[::ffff:7f00:1]/t"));
}

test "access tokens must be printable ascii without control bytes" {
    for ([_][]const u8{ "", "at\r\n1", "at\n1", "at\x001", "at\x7f", "\xc3\xa9t" }) |bad| {
        try std.testing.expect(!validAccessToken(bad));
    }
    try std.testing.expect(validAccessToken("a b~"));
    try std.testing.expect(validAccessToken("token-123"));
}

test "refresh and revocation refuse internal endpoints for a remote server" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var credentials = Credentials{
        .endpoint = try alloc.dupe(u8, "https://mcp.example.com/mcp"),
        .resource = try alloc.dupe(u8, "https://mcp.example.com/mcp"),
        .issuer = try alloc.dupe(u8, "https://auth.example.com"),
        .client_id = try alloc.dupe(u8, "client"),
        .access_token = try alloc.dupe(u8, "access-token"),
        .refresh_token = try alloc.dupe(u8, "refresh-token"),
        .scope = try alloc.dupe(u8, ""),
        .token_type = try alloc.dupe(u8, "Bearer"),
        .token_endpoint_auth_method = try alloc.dupe(u8, "none"),
        .expires_at_ms = 456,
        .authorization_endpoint = try alloc.dupe(u8, "https://auth.example.com/authorize"),
        .token_endpoint = try alloc.dupe(u8, "https://10.0.0.5/token"),
    };
    defer credentials.deinit(alloc);
    try std.testing.expectError(error.InternalMcpAuthEndpoint, refreshCredentialsCore(alloc, credentials));
    credentials.revocation_endpoint = try alloc.dupe(u8, "https://169.254.169.254/revoke");
    try std.testing.expectError(error.InternalMcpAuthEndpoint, revokeCredentials(alloc, credentials));
}
