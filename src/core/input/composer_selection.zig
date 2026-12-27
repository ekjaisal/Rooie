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
const composer_insertion = @import("composer_insertion.zig");
const composer_replacement = @import("composer_replacement.zig");
const edit_history = @import("edit_history.zig");
const editor_state = @import("editor_state.zig");
const input_limit_rejection = @import("input_limit_rejection.zig");
const picker_state = @import("picker_state.zig");
const registered_entities = @import("registered_entities.zig");
const vertical_navigation = @import("vertical_navigation.zig");

const Allocator = std.mem.Allocator;

pub const State = struct {
    insertion: composer_insertion.State,
    pub fn begin(self: State, raw_offset: usize) bool {
        const changed = self.insertion.edit.beginSelection(raw_offset);
        self.insertion.vertical_navigation.reset();
        return changed;
    }
    pub fn extend(self: State, raw_offset: usize) bool {
        const changed = self.insertion.edit.extendSelection(raw_offset);
        if (!changed) return false;
        self.insertion.vertical_navigation.reset();
        return true;
    }
    pub fn finish(self: State) void {
        self.insertion.edit.finishSelection();
    }
    pub fn selectedText(self: State) ?[]const u8 {
        return self.insertion.edit.selectedText();
    }
    pub fn selectAll(self: State) bool {
        self.insertion.vertical_navigation.reset();
        return self.insertion.edit.selectAll();
    }
    pub fn delete(
        self: State,
        alloc: Allocator,
        images: ?*composer_replacement.ImageBlocks,
    ) bool {
        return (composer_replacement.State{
            .insertion = self.insertion,
            .images = images,
        }).deleteSelection(alloc);
    }
};

const Fixture = struct {
    edit: editor_state.State = .{},
    history: edit_history.State = .{},
    picker: picker_state.State = .{},
    entities: registered_entities.State = .{},
    vertical_navigation: vertical_navigation.State = .{},
    input_limit_rejection: input_limit_rejection.State = .{},
    fn deinit(self: *Fixture, alloc: Allocator) void {
        self.edit.deinit(alloc);
        self.history.deinit(alloc);
        self.picker.deinit(alloc);
        self.entities.deinit(alloc);
    }
    fn state(self: *Fixture) State {
        return .{ .insertion = .{
            .edit = &self.edit,
            .history = &self.history,
            .picker = &self.picker,
            .entities = &self.entities,
            .vertical_navigation = &self.vertical_navigation,
            .input_limit_rejection = &self.input_limit_rejection,
        } };
    }
};
