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

pub fn contentForDisplay(body: []const u8) []const u8 {
    var rest = body;
    if (std.mem.startsWith(u8, rest, "<path>")) {
        const path_close = std.mem.find(u8, rest, "</path>") orelse return body;
        rest = std.mem.trimStart(u8, rest[path_close + "</path>".len ..], "\r\n");
    }
    if (!std.mem.startsWith(u8, rest, "<content>")) return body;
    rest = std.mem.trimStart(u8, rest["<content>".len..], "\r\n");
    if (!std.mem.endsWith(u8, rest, "</content>")) return body;
    return std.mem.trimEnd(u8, rest[0 .. rest.len - "</content>".len], "\r\n");
}
