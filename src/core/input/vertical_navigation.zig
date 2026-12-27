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
const editor_state = @import("editor_state.zig");
const registered_entities = @import("registered_entities.zig");

const Decision = union(enum) {
    reset,
    move: struct {
        raw_offset: usize,
        preferred_column: usize,
    },
};

fn decideTarget(
    input: []const u8,
    entities: *const registered_entities.State,
    target_raw_offset: ?usize,
    preferred_column: usize,
) Decision {
    const raw_offset = target_raw_offset orelse return .reset;
    if (entities.entityContaining(input, raw_offset) != null) return .reset;
    return .{ .move = .{
        .raw_offset = raw_offset,
        .preferred_column = preferred_column,
    } };
}

pub const State = struct {
    preferred_column: ?usize = null,
    pub fn reset(self: *State) void {
        self.* = .{};
    }
    pub fn preferredColumn(self: State) ?usize {
        return self.preferred_column;
    }
    pub fn applyTarget(
        self: *State,
        edit: *editor_state.State,
        entities: *const registered_entities.State,
        target_raw_offset: ?usize,
        preferred_column: usize,
    ) bool {
        return self.applyTargetWithSelection(
            edit,
            entities,
            target_raw_offset,
            preferred_column,
            false,
        );
    }
    pub fn applyTargetWithSelection(
        self: *State,
        edit: *editor_state.State,
        entities: *const registered_entities.State,
        target_raw_offset: ?usize,
        preferred_column: usize,
        extend_selection: bool,
    ) bool {
        switch (decideTarget(
            edit.input.items,
            entities,
            target_raw_offset,
            preferred_column,
        )) {
            .reset => {
                self.reset();
                return false;
            },
            .move => |target| {
                _ = edit.moveCursorTo(target.raw_offset, extend_selection);
                self.preferred_column = target.preferred_column;
                return true;
            },
        }
    }
};
