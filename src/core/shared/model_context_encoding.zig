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

pub const context_update_tag = "fx-context-update";

pub fn writeScalar(writer: *std.Io.Writer, value: []const u8) std.Io.Writer.Error!void {
    var index: usize = 0;
    while (index < value.len) {
        if (std.mem.startsWith(u8, value[index..], "\xc2\x85")) {
            try writer.writeAll("&#x85;");
            index += 2;
            continue;
        }
        if (std.mem.startsWith(u8, value[index..], "\xe2\x80\xa8")) {
            try writer.writeAll("&#x2028;");
            index += 3;
            continue;
        }
        if (std.mem.startsWith(u8, value[index..], "\xe2\x80\xa9")) {
            try writer.writeAll("&#x2029;");
            index += 3;
            continue;
        }
        const byte = value[index];
        switch (byte) {
            '&' => try writer.writeAll("&amp;"),
            '<' => try writer.writeAll("&lt;"),
            '>' => try writer.writeAll("&gt;"),
            '"' => try writer.writeAll("&quot;"),
            0x00...0x1f, 0x7f => try writer.print("&#x{x:0>2};", .{byte}),
            else => try writer.writeByte(byte),
        }
        index += 1;
    }
}

pub fn scalarAlloc(alloc: std.mem.Allocator, value: []const u8) ![]u8 {
    var encoded: std.Io.Writer.Allocating = .init(alloc);
    defer encoded.deinit();
    try writeScalar(&encoded.writer, value);
    return try encoded.toOwnedSlice();
}

pub fn writeJsonScalar(alloc: std.mem.Allocator, writer: *std.Io.Writer, value: []const u8) !void {
    const encoded = try scalarAlloc(alloc, value);
    defer alloc.free(encoded);
    try std.json.Stringify.value(encoded, .{}, writer);
}
