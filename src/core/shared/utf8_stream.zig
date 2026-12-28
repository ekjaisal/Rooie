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

const utf8_replacement = "\xEF\xBF\xBD";

fn validUtf8Sequence(sequence: []const u8) bool {
    _ = std.unicode.utf8Decode(sequence) catch return false;
    return true;
}

pub const Utf8StreamBuffer = struct {
    bytes: [4]u8 = undefined,
    len: u8 = 0,
    pub fn reset(self: *@This()) void {
        self.len = 0;
    }
    pub fn feed(
        self: *@This(),
        alloc: Allocator,
        chunk: []const u8,
        out: *std.ArrayList(u8),
    ) Allocator.Error!void {
        var rest = chunk;
        if (self.len > 0) {
            const needed = std.unicode.utf8ByteSequenceLength(self.bytes[0]) catch unreachable;
            while (self.len < needed and rest.len > 0) {
                if (self.len > 0 and rest[0] & 0xC0 != 0x80) {
                    try out.appendSlice(alloc, utf8_replacement);
                    self.len = 0;
                    break;
                }
                self.bytes[self.len] = rest[0];
                self.len += 1;
                rest = rest[1..];
            }
            if (self.len == 0) {
                if (rest.len == 0) return;
            } else if (self.len < needed) {
                return;
            } else {
                if (validUtf8Sequence(self.bytes[0..needed])) {
                    try out.appendSlice(alloc, self.bytes[0..needed]);
                } else {
                    try out.appendSlice(alloc, utf8_replacement);
                }
                self.len = 0;
            }
        }
        var index: usize = 0;
        while (index < rest.len) {
            const byte = rest[index];
            if (byte < 0x80) {
                try out.append(alloc, byte);
                index += 1;
                continue;
            }
            const needed = std.unicode.utf8ByteSequenceLength(byte) catch {
                try out.appendSlice(alloc, utf8_replacement);
                index += 1;
                continue;
            };
            if (index + needed > rest.len) {
                var valid_prefix = true;
                for (rest[index + 1 ..]) |continuation| {
                    if (continuation & 0xC0 != 0x80) {
                        valid_prefix = false;
                        break;
                    }
                }
                if (!valid_prefix) {
                    try out.appendSlice(alloc, utf8_replacement);
                    index += 1;
                    continue;
                }
                const available = rest.len - index;
                @memcpy(self.bytes[0..available], rest[index..]);
                self.len = @intCast(available);
                return;
            }
            const sequence = rest[index .. index + needed];
            if (validUtf8Sequence(sequence)) {
                try out.appendSlice(alloc, sequence);
            } else {
                try out.appendSlice(alloc, utf8_replacement);
            }
            index += needed;
        }
    }
    pub fn finish(
        self: *@This(),
        alloc: Allocator,
        out: *std.ArrayList(u8),
    ) Allocator.Error!void {
        if (self.len == 0) return;
        try out.appendSlice(alloc, utf8_replacement);
        self.len = 0;
    }
};

test "UTF-8 stream buffer handles split and invalid sequences" {
    const alloc = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    var buffer: Utf8StreamBuffer = .{};
    const encoded = "a\xC3\xA9\xE2\x82\xAC\xF0\x9F\x98\x80z";
    var index: usize = 0;
    while (index < encoded.len) : (index += 1) {
        try buffer.feed(alloc, encoded[index .. index + 1], &out);
    }
    try buffer.finish(alloc, &out);
    try std.testing.expectEqualStrings(encoded, out.items);
    try std.testing.expectEqual(@as(u8, 0), buffer.len);
    out.clearRetainingCapacity();
    try buffer.feed(alloc, "x\xFF\xC3", &out);
    try buffer.finish(alloc, &out);
    try std.testing.expectEqualStrings("x\xEF\xBF\xBD\xEF\xBF\xBD", out.items);
}
