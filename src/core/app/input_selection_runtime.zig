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
const host = @import("../hosts/host.zig");
const composer_selection = @import("../input/composer_selection.zig");
const composer_replacement = @import("../input/composer_replacement.zig");
const composer_undo = @import("../input/composer_undo.zig");
const edit_history = @import("../input/edit_history.zig");
const editor_state = @import("../input/editor_state.zig");
const input_limit_rejection = @import("../input/input_limit_rejection.zig");
const picker_state = @import("../input/picker_state.zig");
const registered_entities = @import("../input/registered_entities.zig");
const vertical_navigation = @import("../input/vertical_navigation.zig");

pub const ClipboardResult = enum {
    inactive,
    copied,
    cut,
    copy_failed,
    delete_failed,
};

pub fn copySelection(
    edit: *const editor_state.State,
    clipboard: host.Clipboard,
) ClipboardResult {
    const selected = edit.selectedText() orelse return .inactive;
    if (!(clipboard.copy(selected) catch false)) return .copy_failed;
    return .copied;
}

pub fn cutSelection(
    alloc: std.mem.Allocator,
    selection: composer_selection.State,
    pending_images: ?*composer_replacement.ImageBlocks,
    clipboard: host.Clipboard,
) ClipboardResult {
    const selected = selection.selectedText() orelse return .inactive;
    if (!(clipboard.copy(selected) catch false)) return .copy_failed;
    if (!selection.delete(alloc, pending_images)) return .delete_failed;
    return .cut;
}

const TestInput = struct {
    edit: editor_state.State = .{},
    history: edit_history.State = .{},
    picker: picker_state.State = .{},
    entities: registered_entities.State = .{},
    vertical_navigation: vertical_navigation.State = .{},
    input_limit_rejection: input_limit_rejection.State = .{},
    fn deinit(self: *TestInput, alloc: std.mem.Allocator) void {
        self.edit.deinit(alloc);
        self.history.deinit(alloc);
        self.picker.deinit(alloc);
        self.entities.deinit(alloc);
    }
    fn selection(self: *TestInput) composer_selection.State {
        return .{ .insertion = .{
            .edit = &self.edit,
            .history = &self.history,
            .picker = &self.picker,
            .entities = &self.entities,
            .vertical_navigation = &self.vertical_navigation,
            .input_limit_rejection = &self.input_limit_rejection,
        } };
    }
    fn undo(self: *TestInput) composer_undo.State {
        return .{
            .edit = &self.edit,
            .history = &self.history,
            .picker = &self.picker,
            .entities = &self.entities,
            .vertical_navigation = &self.vertical_navigation,
            .input_limit_rejection = &self.input_limit_rejection,
        };
    }
};

const TestClipboard = struct {
    copied: std.ArrayList(u8) = .empty,
    succeed: bool = true,
    fn deinit(self: *TestClipboard, alloc: std.mem.Allocator) void {
        self.copied.deinit(alloc);
    }
    fn clipboard(self: *TestClipboard) host.Clipboard {
        return .{ .context = self, .copy_fn = copy };
    }
    fn copy(raw_context: ?*anyopaque, bytes: []const u8) host.ClipboardError!bool {
        const self: *TestClipboard = @ptrCast(@alignCast(raw_context.?));
        if (!self.succeed) return false;
        self.copied.appendSlice(std.testing.allocator, bytes) catch return error.CopyFailed;
        return true;
    }
};
