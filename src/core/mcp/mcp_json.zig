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

pub fn write_compact(writer: *std.Io.Writer, json: []const u8) !void {
    var in_string = false;
    var escape_pending = false;
    for (json) |byte| {
        if (!in_string) {
            switch (byte) {
                ' ', '\t', '\n', '\r' => {},
                else => {
                    if (byte == '"') in_string = true;
                    try writer.writeByte(byte);
                },
            }
            continue;
        }
        if (byte < 0x20) {
            try writer.print("\\u{x:0>4}", .{byte});
            escape_pending = false;
            continue;
        }
        try writer.writeByte(byte);
        if (escape_pending) {
            escape_pending = false;
        } else switch (byte) {
            '\\' => escape_pending = true,
            '"' => in_string = false,
            else => {},
        }
    }
}
