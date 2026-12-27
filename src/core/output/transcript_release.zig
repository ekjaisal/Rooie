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

pub const Policy = enum {
    finality_gated,
    append_only,
};

pub const ToolTurnFloor = struct {
    turn_id: u64,
    start_byte: usize,
};

pub const Candidates = struct {
    mutation_pin_start: ?usize = null,
    assistant_tail_start: ?usize = null,
    tool_turn_floors: []const ToolTurnFloor = &.{},
    pub fn deinit(self: *Candidates, alloc: std.mem.Allocator) void {
        if (self.tool_turn_floors.len > 0) alloc.free(self.tool_turn_floors);
        self.* = .{};
    }
    pub fn clone(self: *const Candidates, alloc: std.mem.Allocator) !Candidates {
        return .{
            .mutation_pin_start = self.mutation_pin_start,
            .assistant_tail_start = self.assistant_tail_start,
            .tool_turn_floors = if (self.tool_turn_floors.len == 0)
                &.{}
            else
                try alloc.dupe(ToolTurnFloor, self.tool_turn_floors),
        };
    }
};

pub const State = struct {
    policy: Policy = .finality_gated,
    assistant_tail_writable: bool = true,
    pub fn with_assistant_tail_writable(self: State, writable: bool) State {
        var next = self;
        next.assistant_tail_writable = writable;
        return next;
    }
    pub fn finality_floor(
        self: State,
        candidates: Candidates,
        finalized_tool_turn_watermark: u64,
        replaceable_start: ?usize,
    ) ?usize {
        if (self.policy == .append_only) return null;
        var floor = candidates.mutation_pin_start;
        for (candidates.tool_turn_floors) |turn_floor| {
            if (turn_floor.turn_id <= finalized_tool_turn_watermark) continue;
            floor = earlier(floor, turn_floor.start_byte);
        }
        if (replaceable_start) |start| floor = earlier(floor, start);
        if (self.assistant_tail_writable) {
            if (candidates.assistant_tail_start) |start| {
                floor = earlier(floor, start);
            }
        }
        return floor;
    }
};

fn earlier(current: ?usize, candidate: usize) usize {
    return if (current) |value| @min(value, candidate) else candidate;
}
