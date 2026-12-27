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
const workspace_access = @import("workspace_access.zig");

pub const Action = union(enum) {
    add,
    remove: usize,
    clear,
};

pub const State = struct {
    active: bool = false,
    selected_index: usize = 0,
    pub fn open(self: *State) void {
        self.* = .{ .active = true };
    }
    pub fn close(self: *State) void {
        self.* = .{};
    }
    pub fn actionCount(entries: []const workspace_access.Entry) usize {
        const saved_count = savedEntryCount(entries);
        return 1 + saved_count + @intFromBool(saved_count > 0);
    }
    pub fn rowCount(entries: []const workspace_access.Entry) usize {
        return 1 + entries.len + @intFromBool(savedEntryCount(entries) > 0);
    }
    pub fn move(self: *State, delta: i32, entries: []const workspace_access.Entry) bool {
        const count = actionCount(entries);
        if (!self.active or delta == 0 or count == 0) return false;
        const count_signed: i32 = @intCast(count);
        var next: i32 = @intCast(self.selected_index % count);
        next += delta;
        while (next < 0) next += count_signed;
        while (next >= count_signed) next -= count_signed;
        self.selected_index = @intCast(next);
        return true;
    }
    pub fn selectedAction(self: *const State, entries: []const workspace_access.Entry) ?Action {
        if (!self.active) return null;
        const count = actionCount(entries);
        if (count == 0) return null;
        const selected = self.selected_index % count;
        if (selected == 0) return .add;
        var saved_index: usize = 1;
        for (entries, 0..) |entry, entry_index| {
            if (!entry.saved) continue;
            if (selected == saved_index) return .{ .remove = entry_index };
            saved_index += 1;
        }
        return .clear;
    }
    pub fn selectedRow(self: *const State, entries: []const workspace_access.Entry) ?usize {
        if (!self.active) return null;
        const selected = self.selected_index % actionCount(entries);
        if (selected == 0) return 0;
        var saved_index: usize = 1;
        for (entries, 0..) |entry, entry_index| {
            if (!entry.saved) continue;
            if (selected == saved_index) return entry_index + 1;
            saved_index += 1;
        }
        return entries.len + 1;
    }
};

fn savedEntryCount(entries: []const workspace_access.Entry) usize {
    var count: usize = 0;
    for (entries) |entry| count += @intFromBool(entry.saved);
    return count;
}
