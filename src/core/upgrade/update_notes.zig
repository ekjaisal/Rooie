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
const update_target = @import("update_target.zig");

pub const Destination = struct {
    version: []const u8,
    pub fn writeUrl(self: Destination, writer: *std.Io.Writer) !void {
        try writer.print(
            "https://github.com/ekjaisal/Rooie/releases/tag/v{s}",
            .{update_target.normalizeVersion(self.version)},
        );
    }
    pub fn writeHyperlinkLabel(self: Destination, writer: *std.Io.Writer) !void {
        try writer.writeByte('(');
        try writer.writeAll("\x1b]8;;");
        try self.writeUrl(writer);
        try writer.writeAll("\x1b\\\x1b[4m");
        try writeLabel(writer);
        try writer.writeAll("\x1b[24m\x1b]8;;\x1b\\)");
    }
};

pub fn destination(version: []const u8) ?Destination {
    if (!update_target.isValidVersion(update_target.normalizeVersion(version))) return null;
    return .{ .version = version };
}

pub fn writeLabel(writer: *std.Io.Writer) !void {
    try writer.writeAll("notes");
}
