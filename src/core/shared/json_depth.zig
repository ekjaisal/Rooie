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
const text_utils = @import("text_utils.zig");

pub const max_depth = 64;

pub const stringify_max_depth = 256;

pub fn exceeds(text: []const u8) bool {
    return exceedsDepth(text, max_depth);
}

pub fn exceedsDepth(text: []const u8, max: usize) bool {
    var depth: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        switch (text[i]) {
            '"' => i = stringEnd(text, i + 1),
            '{', '[' => {
                if (depth == max) return true;
                depth += 1;
            },
            '}', ']' => if (depth > 0) {
                depth -= 1;
            },
            else => {},
        }
    }
    return false;
}

fn stringEnd(text: []const u8, start: usize) usize {
    var from = start;
    while (std.mem.findScalarPos(u8, text, from, '"')) |quote| {
        var backslashes: usize = 0;
        while (quote - backslashes > start and text[quote - backslashes - 1] == '\\') backslashes += 1;
        if (backslashes % 2 == 0) return quote;
        from = quote + 1;
    }
    return text.len;
}

test "json depth allows the limit and rejects one level past it" {
    const at_limit = text_utils.repeat("[", max_depth) ++ text_utils.repeat("]", max_depth);
    const past_limit = text_utils.repeat("[", max_depth + 1) ++ text_utils.repeat("]", max_depth + 1);
    try std.testing.expect(!exceeds(at_limit));
    try std.testing.expect(exceeds(past_limit));
    try std.testing.expect(exceeds("{\"a\":" ++ text_utils.repeat("{\"a\":", max_depth) ++ "0" ++ text_utils.repeat("}", max_depth + 1)));
}
