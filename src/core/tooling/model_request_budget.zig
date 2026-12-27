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

pub fn searchWorkerInputFitsLimit(
    input_overhead_bytes: usize,
    query: []const u8,
    allowed_domains: ?[]const []const u8,
    blocked_domains: ?[]const []const u8,
    max_input_bytes: usize,
) bool {
    var input_bytes: usize = 0;
    addBytes(&input_bytes, input_overhead_bytes) catch return false;
    addBytes(&input_bytes, query.len) catch return false;
    addOptionalStrings(&input_bytes, allowed_domains) catch return false;
    addOptionalStrings(&input_bytes, blocked_domains) catch return false;
    return input_bytes <= max_input_bytes;
}

fn addOptionalStrings(total: *usize, maybe_strings: ?[]const []const u8) !void {
    const strings = maybe_strings orelse return;
    for (strings) |value| try addBytes(total, value.len);
}

fn addBytes(total: *usize, count: usize) !void {
    total.* = try std.math.add(usize, total.*, count);
}
