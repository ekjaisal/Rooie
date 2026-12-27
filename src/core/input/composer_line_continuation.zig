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
const debug_trace = @import("../shared/debug_trace.zig");
const edit_history = @import("edit_history.zig");
const editor_state = @import("editor_state.zig");
const picker_state = @import("picker_state.zig");
const registered_entities = @import("registered_entities.zig");
const vertical_navigation = @import("vertical_navigation.zig");

const Allocator = std.mem.Allocator;

fn backslashIndexBeforeCursor(input: []const u8, cursor: usize) ?usize {
    if (cursor == 0 or cursor > input.len) return null;
    const index = cursor - 1;
    if (input[index] != '\\') return null;
    return index;
}

pub const State = struct {
    edit: *editor_state.State,
    history: *edit_history.State,
    picker: *picker_state.State,
    entities: *registered_entities.State,
    vertical_navigation: *vertical_navigation.State,
    pub fn replaceBackslashBeforeCursorWithNewline(
        self: State,
        alloc: Allocator,
    ) bool {
        self.vertical_navigation.reset();
        const index = backslashIndexBeforeCursor(
            self.edit.input.items,
            self.edit.cursor,
        ) orelse return false;
        var prepared = self.prepareHistory(alloc, index);
        defer prepared.deinit(alloc);
        const replaced = self.edit.replaceByteBeforeCursor('\\', '\n');
        std.debug.assert(replaced);
        if (!replaced) return false;
        self.picker.clearModelPickerFlow();
        self.entities.discardPendingAutoSeparator();
        self.picker.reconcileInlinePickerAfterEdit(self.edit);
        self.picker.resetActiveCompletionIndex();
        self.picker.resetFilePickerIndex();
        self.history.commit(alloc, &prepared);
        return true;
    }
    fn prepareHistory(
        self: State,
        alloc: Allocator,
        index: usize,
    ) edit_history.Prepared {
        return self.history.prepare(
            alloc,
            index,
            "\\",
            "\n",
            self.edit.cursor,
            self.edit.cursor,
        ) catch |err| {
            debug_trace.logf(
                "input",
                "text edit history dropped reason=allocation_failure operation=backslash_newline error={s}",
                .{@errorName(err)},
            );
            self.history.reset(alloc);
            return .boundary;
        };
    }
};

const Fixture = struct {
    edit: editor_state.State = .{},
    history: edit_history.State = .{},
    picker: picker_state.State = .{},
    entities: registered_entities.State = .{},
    vertical_navigation: vertical_navigation.State = .{},
    fn deinit(self: *Fixture, alloc: Allocator) void {
        self.edit.deinit(alloc);
        self.history.deinit(alloc);
        self.picker.deinit(alloc);
        self.entities.deinit(alloc);
    }
    fn state(self: *Fixture) State {
        return .{
            .edit = &self.edit,
            .history = &self.history,
            .picker = &self.picker,
            .entities = &self.entities,
            .vertical_navigation = &self.vertical_navigation,
        };
    }
};
