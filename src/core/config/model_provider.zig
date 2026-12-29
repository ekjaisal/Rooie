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
const configured_provider = @import("configured_provider.zig");

pub const ProviderId = struct {
    bytes: [configured_provider.max_id_bytes]u8 = @splat(0),
    len: u8 = 0,
    binding: ?[32]u8 = null,
    pub fn label(self: *const ProviderId) []const u8 {
        return self.bytes[0..self.len];
    }
    pub fn isSet(self: ProviderId) bool {
        return self.len != 0;
    }
    pub fn isUnset(self: ProviderId) bool {
        return self.len == 0;
    }
    pub fn jsonParse(alloc: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !ProviderId {
        const value = try std.json.innerParse(std.json.Value, alloc, source, options);
        return parse_saved(value) catch return error.UnexpectedToken;
    }
    pub fn jsonParseFromValue(_: std.mem.Allocator, value: std.json.Value, _: std.json.ParseOptions) !ProviderId {
        return parse_saved(value) catch return error.UnexpectedToken;
    }
    pub fn jsonStringify(self: ProviderId, writer: anytype) !void {
        if (!self.isSet()) {
            try writer.write("unset");
            return;
        }
        if (self.binding) |binding| {
            const encoded = std.fmt.bytesToHex(binding, .lower);
            try writer.write(.{ .name = self.label(), .binding = encoded[0..] });
        } else {
            try writer.write(self.label());
        }
    }
    pub fn eql(self: ProviderId, other: ProviderId) bool {
        return self.len == other.len and std.mem.eql(u8, self.label(), other.label());
    }
    pub fn bind(self: ProviderId, registry: configured_provider.Registry) error{ UnknownConfiguredProvider, ConfiguredProviderChanged }!ProviderId {
        if (!self.isSet()) return self;
        const definition = registry.get(self.label()) orelse return error.UnknownConfiguredProvider;
        const binding = definition.binding_identity();
        if (self.binding) |expected| {
            if (!std.mem.eql(u8, &binding, &expected)) return error.ConfiguredProviderChanged;
        }
        var bound = self;
        bound.binding = binding;
        return bound;
    }
    pub fn same_authority(self: ProviderId, other: ProviderId) bool {
        if (!self.eql(other)) return false;
        if (!self.isSet()) return true;
        const first = self.binding orelse return false;
        const second = other.binding orelse return false;
        return std.mem.eql(u8, &first, &second);
    }
};

pub const NameKey = struct {
    bytes: [configured_provider.max_id_bytes]u8 = @splat(0),
    len: u8 = 0,
    pub fn fromProvider(provider: ProviderId) NameKey {
        var key: NameKey = .{};
        const name = provider.label();
        key.len = @intCast(name.len);
        @memcpy(key.bytes[0..name.len], name);
        return key;
    }
    pub fn label(self: *const NameKey) []const u8 {
        return self.bytes[0..self.len];
    }
    pub fn eqlName(self: *const NameKey, name: []const u8) bool {
        return self.len == name.len and std.mem.eql(u8, self.bytes[0..self.len], name);
    }
    pub fn eqlProvider(self: *const NameKey, provider: ProviderId) bool {
        return self.eqlName(provider.label());
    }
};

pub const max_route_key_bytes = configured_provider.max_id_bytes + 1 + configured_provider.max_model_bytes;

pub fn routeKey(alloc: std.mem.Allocator, provider: ProviderId, model: []const u8) std.mem.Allocator.Error![]const u8 {
    return std.mem.concat(alloc, u8, &.{ provider.label(), "\x00", model });
}

pub fn routeKeyMatches(route: []const u8, provider_label: []const u8, model: []const u8) bool {
    return route.len == provider_label.len + 1 + model.len and
        std.mem.startsWith(u8, route, provider_label) and
        route[provider_label.len] == 0 and
        std.mem.endsWith(u8, route, model);
}

pub const ProviderSelection = struct {
    provider: ProviderId,
    model: []const u8,
};

pub fn parse(value: []const u8) ?ProviderId {
    configured_provider.validate_id(value) catch return null;
    var result: ProviderId = .{ .len = @intCast(value.len) };
    @memcpy(result.bytes[0..value.len], value);
    return result;
}

pub fn parse_saved(value: std.json.Value) error{InvalidProviderBinding}!ProviderId {
    if (value == .string) {
        if (std.mem.eql(u8, value.string, "unset")) return .{};
        return error.InvalidProviderBinding;
    }
    if (value != .object or value.object.count() != 2) return error.InvalidProviderBinding;
    const name = value.object.get("name") orelse return error.InvalidProviderBinding;
    const encoded = value.object.get("binding") orelse return error.InvalidProviderBinding;
    if (name != .string or encoded != .string or encoded.string.len != 64) return error.InvalidProviderBinding;
    var provider = parse(name.string) orelse return error.InvalidProviderBinding;
    var binding: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&binding, encoded.string) catch return error.InvalidProviderBinding;
    provider.binding = binding;
    return provider;
}

pub fn authorizesCredential(provider: ProviderId, source: ?types.CredentialSource) bool {
    _ = provider;
    const selected = source orelse return false;
    return switch (selected) {
        .host_managed, .configured => true,
    };
}
