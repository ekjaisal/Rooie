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
const definitions = @import("definitions.zig");

const continuation_prefix = "Continue the turn. rooie hook context:\n";

pub const StopInput = definitions.StopInput;
pub const StopAction = definitions.StopAction;
pub const StopOutcome = definitions.StopOutcome;
pub const StopHandler = definitions.StopHandler;

pub fn buildContinuationMessage(
    alloc: std.mem.Allocator,
    context: []const u8,
) std.mem.Allocator.Error![]u8 {
    return std.fmt.allocPrint(
        alloc,
        "{s}{s}",
        .{ continuation_prefix, context },
    );
}

pub fn joinVisibleSegments(
    alloc: std.mem.Allocator,
    first: ?[]const u8,
    second: ?[]const u8,
) std.mem.Allocator.Error![]u8 {
    const earlier = first orelse "";
    const later = second orelse "";
    if (earlier.len == 0) return alloc.dupe(u8, later);
    if (later.len == 0) return alloc.dupe(u8, earlier);
    return std.fmt.allocPrint(alloc, "{s}\n{s}", .{ earlier, later });
}
