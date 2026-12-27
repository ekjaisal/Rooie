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

pub const Kind = enum {
    notes,
    changes,
};

pub const Destination = struct {
    kind: Kind,
    channel: update_target.Channel,
    version: []const u8,
    previous_revision: ?[]const u8 = null,
    revision: ?[]const u8 = null,
    pub fn writeUrl(self: Destination, writer: *std.Io.Writer) !void {
        switch (self.channel) {
            .stable => try writer.print(
                "https://github.com/ekjaisal/Rooie/releases/tag/v{s}",
                .{update_target.normalizeVersion(self.version)},
            ),
            .dev => {
                const revision = self.revision orelse return error.InvalidRevision;
                if (!update_target.isValidRevision(revision)) return error.InvalidRevision;
                if (self.previous_revision) |previous| {
                    if (!update_target.isValidRevision(previous)) return error.InvalidRevision;
                    if (!update_target.revisionsEqual(previous, revision)) {
                        try writer.print(
                            "https://github.com/ekjaisal/Rooie/compare/{s}...{s}",
                            .{ previous, revision },
                        );
                        return;
                    }
                }
                try writer.print(
                    "https://github.com/ekjaisal/Rooie/commit/{s}",
                    .{revision},
                );
            },
        }
    }
    pub fn writeHyperlinkLabel(self: Destination, writer: *std.Io.Writer) !void {
        try writer.writeByte('(');
        try writer.writeAll("\x1b]8;;");
        try self.writeUrl(writer);
        try writer.writeAll("\x1b\\\x1b[4m");
        try writeLabel(self.kind, writer);
        try writer.writeAll("\x1b[24m\x1b]8;;\x1b\\)");
    }
};

pub fn destination(
    channel: update_target.Channel,
    version: []const u8,
    previous_revision: []const u8,
    revision: []const u8,
) ?Destination {
    return switch (channel) {
        .stable => if (update_target.isValidVersion(update_target.normalizeVersion(version))) .{
            .kind = .notes,
            .channel = .stable,
            .version = version,
        } else null,
        .dev => if (update_target.isValidRevision(revision)) .{
            .kind = .changes,
            .channel = .dev,
            .version = version,
            .previous_revision = if (update_target.isValidRevision(previous_revision)) previous_revision else null,
            .revision = revision,
        } else null,
    };
}

pub fn writeLabel(kind: Kind, writer: *std.Io.Writer) !void {
    try writer.writeAll(switch (kind) {
        .notes => "notes",
        .changes => "changes",
    });
}
