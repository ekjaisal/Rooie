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
const io_mod = @import("../shared/io.zig");

const Allocator = std.mem.Allocator;

const session_id_random_bytes: usize = 16;
const session_id_encoded_bytes: usize = 26;

const session_id_alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

pub fn sessionDirPath(alloc: Allocator, sessions_dir: []const u8, session_id: []const u8) ![]u8 {
    try validateSessionId(session_id);
    return std.fs.path.join(alloc, &.{ sessions_dir, session_id });
}

pub fn validateSessionId(session_id: []const u8) !void {
    if (session_id.len != session_id_encoded_bytes) return error.InvalidSessionId;
    for (session_id) |byte| {
        if (std.mem.indexOfScalar(u8, session_id_alphabet, byte) == null) {
            return error.InvalidSessionId;
        }
    }
}

pub fn generateSessionId(alloc: Allocator) ![]u8 {
    var random_bytes: [session_id_random_bytes]u8 = undefined;
    io_mod.getIo().random(&random_bytes);
    const id = try alloc.alloc(u8, session_id_encoded_bytes);
    encodeCrockfordBase32(id, &random_bytes);
    return id;
}

pub fn sessionIdFromFolder(
    alloc: Allocator,
    sessions_dir: []const u8,
    folder: []const u8,
) error{ NotSessionFolder, OutOfMemory }![]u8 {
    const root = io_mod.realpathAlloc(alloc, sessions_dir) catch |err| return mapSessionFolderError(err);
    defer alloc.free(root);
    const named = std.fs.path.resolve(alloc, &.{folder}) catch |err| return mapSessionFolderError(err);
    defer alloc.free(named);
    const above = std.fs.path.dirname(named) orelse return error.NotSessionFolder;
    const parent = io_mod.realpathAlloc(alloc, above) catch |err| return mapSessionFolderError(err);
    defer alloc.free(parent);
    if (!std.mem.eql(u8, parent, root)) return error.NotSessionFolder;
    const id = std.fs.path.basename(named);
    validateSessionId(id) catch return error.NotSessionFolder;
    const stat = std.Io.Dir.cwd().statFile(io_mod.getIo(), named, .{ .follow_symlinks = false }) catch return error.NotSessionFolder;
    if (stat.kind != .directory) return error.NotSessionFolder;
    return alloc.dupe(u8, id);
}

fn mapSessionFolderError(err: anyerror) error{ NotSessionFolder, OutOfMemory } {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.NotSessionFolder;
}

fn encodeCrockfordBase32(out: []u8, bytes: *const [session_id_random_bytes]u8) void {
    std.debug.assert(out.len == session_id_encoded_bytes);
    for (0..session_id_encoded_bytes) |index| {
        var value: u8 = 0;
        for (0..5) |offset| {
            const bit_index = index * 5 + offset;
            value <<= 1;
            if (bit_index < session_id_random_bytes * 8) {
                const byte = bytes[bit_index / 8];
                const shift: u3 = @intCast(7 - (bit_index % 8));
                value |= (byte >> shift) & 1;
            }
        }
        out[index] = session_id_alphabet[value];
    }
}

pub fn generateTerminalSessionId(alloc: Allocator) ![]u8 {
    return generateSessionId(alloc);
}

test "session ids are 128-bit uppercase crockford base32" {
    const testing = std.testing;
    var previous: [session_id_encoded_bytes]u8 = undefined;
    var has_previous = false;
    for (0..32) |_| {
        const id = try generateSessionId(testing.allocator);
        defer testing.allocator.free(id);
        try testing.expectEqual(session_id_encoded_bytes, id.len);
        try validateSessionId(id);
        for (id) |byte| {
            try testing.expect(std.mem.indexOfScalar(u8, session_id_alphabet, byte) != null);
        }
        if (has_previous) {
            try testing.expect(!std.mem.eql(u8, &previous, id));
        }
        @memcpy(&previous, id);
        has_previous = true;
    }
    try testing.expectError(error.InvalidSessionId, validateSessionId("2XIE9tMLD1dx"));
    try testing.expectError(error.InvalidSessionId, validateSessionId("0000000000000000000000000I"));
}

test "crockford encoding preserves bits and pads the final character" {
    const testing = std.testing;
    var zeroes: [session_id_random_bytes]u8 = @splat(0);
    var out: [session_id_encoded_bytes]u8 = undefined;
    encodeCrockfordBase32(&out, &zeroes);
    try testing.expectEqualStrings("00000000000000000000000000", &out);
    var ones: [session_id_random_bytes]u8 = @splat(0xff);
    encodeCrockfordBase32(&out, &ones);
    var expected: [session_id_encoded_bytes]u8 = @splat('Z');
    expected[session_id_encoded_bytes - 1] = 'W';
    try testing.expectEqualStrings(&expected, &out);
    var bytes: [session_id_random_bytes]u8 = @splat(0);
    bytes[0] = 0x80;
    encodeCrockfordBase32(&out, &bytes);
    try testing.expectEqual(@as(u8, 'G'), out[0]);
}

test "a linked session folder is refused instead of naming another session" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const good_id = "00000000000000000000000001";
    const alias_id = "00000000000000000000000002";
    try tmp.dir.createDirPath(io_mod.getIo(), "sessions/" ++ good_id);
    try tmp.dir.createDirPath(io_mod.getIo(), "sessions/" ++ alias_id);
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "sessions");
    defer alloc.free(root);
    const good = try std.fs.path.join(alloc, &.{ root, good_id });
    defer alloc.free(good);
    const alias = try std.fs.path.join(alloc, &.{ root, alias_id });
    defer alloc.free(alias);
    const parsed = try sessionIdFromFolder(alloc, root, good);
    defer alloc.free(parsed);
    try std.testing.expectEqualStrings(good_id, parsed);
    tmp.dir.deleteDir(io_mod.getIo(), "sessions/" ++ alias_id) catch {};
    tmp.dir.symLink(io_mod.getIo(), good_id, "sessions/" ++ alias_id, .{ .is_directory = true }) catch |err| switch (err) {
        error.AccessDenied => return error.SkipZigTest,
        else => return err,
    };
    try std.testing.expectError(error.NotSessionFolder, sessionIdFromFolder(alloc, root, alias));
    const sibling = try std.fs.path.join(alloc, &.{ root, "..", good_id });
    defer alloc.free(sibling);
    try std.testing.expectError(error.NotSessionFolder, sessionIdFromFolder(alloc, root, sibling));
}
