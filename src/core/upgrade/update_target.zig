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

pub const max_version_bytes: usize = 32;

pub const CurrentBuild = struct {
    version: []const u8,
};

pub const Target = struct {
    version: []u8,
    asset_name: []u8,
    asset_url: []u8,
    checksum_url: []u8,
    pub fn init(
        alloc: Allocator,
        raw_version: []const u8,
        asset_name: []const u8,
        asset_url: []const u8,
        checksum_url: []const u8,
    ) !Target {
        const trimmed = std.mem.trim(u8, raw_version, " \t\r\n");
        const normalized = normalizeVersion(trimmed);
        if (!isValidVersion(normalized)) return error.InvalidVersion;
        const owned_version = try alloc.dupe(u8, normalized);
        errdefer alloc.free(owned_version);
        const owned_asset_name = try alloc.dupe(u8, asset_name);
        errdefer alloc.free(owned_asset_name);
        const owned_asset_url = try alloc.dupe(u8, asset_url);
        errdefer alloc.free(owned_asset_url);
        const owned_checksum_url = try alloc.dupe(u8, checksum_url);
        return .{
            .version = owned_version,
            .asset_name = owned_asset_name,
            .asset_url = owned_asset_url,
            .checksum_url = owned_checksum_url,
        };
    }
    pub fn deinit(self: *Target, alloc: Allocator) void {
        alloc.free(self.version);
        alloc.free(self.asset_name);
        alloc.free(self.asset_url);
        alloc.free(self.checksum_url);
        self.* = undefined;
    }
    pub fn shouldInstall(self: Target, current: CurrentBuild) bool {
        return compareVersions(self.version, current.version) == .gt;
    }
    pub fn writeDisplayLabel(self: Target, out: []u8) ![]const u8 {
        return std.fmt.bufPrint(out, "{s}", .{self.version});
    }
};

pub fn normalizeVersion(raw: []const u8) []const u8 {
    if (raw.len > 0 and raw[0] == 'v') return raw[1..];
    return raw;
}

pub fn compareVersions(a: []const u8, b: []const u8) std.math.Order {
    const av = parseVersionParts(a);
    const bv = parseVersionParts(b);
    if (av[0] != bv[0]) return std.math.order(av[0], bv[0]);
    if (av[1] != bv[1]) return std.math.order(av[1], bv[1]);
    return std.math.order(av[2], bv[2]);
}

pub fn isValidVersion(raw: []const u8) bool {
    if (raw.len == 0 or raw.len > max_version_bytes) return false;
    var count: usize = 0;
    var parts = std.mem.splitScalar(u8, raw, '.');
    while (parts.next()) |part| {
        if (count == 3 or part.len == 0) return false;
        for (part) |byte| if (!std.ascii.isDigit(byte)) return false;
        _ = std.fmt.parseUnsigned(u32, part, 10) catch return false;
        count += 1;
    }
    return count == 3;
}

fn parseVersionParts(raw: []const u8) [3]u32 {
    var values = [_]u32{ 0, 0, 0 };
    var parts = std.mem.splitScalar(u8, normalizeVersion(raw), '.');
    for (&values) |*value| {
        const part = parts.next() orelse break;
        value.* = std.fmt.parseUnsigned(u32, part, 10) catch 0;
    }
    return values;
}
