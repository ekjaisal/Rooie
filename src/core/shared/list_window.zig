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

pub const default_max_picker_rows: u16 = 6;

pub const Window = struct {
    start: usize,
    end: usize,
};

pub fn centered(count: usize, selected: usize, max_rows: u16) Window {
    if (count == 0 or max_rows == 0) return .{ .start = 0, .end = 0 };
    const rows: usize = max_rows;
    if (count <= rows) return .{ .start = 0, .end = count };
    var start = if (selected >= rows / 2) selected - rows / 2 else 0;
    if (start + rows > count) start = count - rows;
    return .{ .start = start, .end = start + rows };
}

pub fn edgeFromSelection(count: usize, selected: usize, max_rows: u16) Window {
    if (count == 0 or max_rows == 0) return .{ .start = 0, .end = 0 };
    const rows: usize = max_rows;
    if (count <= rows) return .{ .start = 0, .end = count };
    const start = if (selected >= rows) selected - rows + 1 else 0;
    return .{ .start = start, .end = @min(start + rows, count) };
}

pub fn edgeFromStart(count: usize, start: usize, max_rows: u16) Window {
    if (count == 0 or max_rows == 0) return .{ .start = 0, .end = 0 };
    const rows: usize = max_rows;
    if (count <= rows) return .{ .start = 0, .end = count };
    const clamped_start = @min(start, count - rows);
    return .{ .start = clamped_start, .end = clamped_start + rows };
}

pub fn advanceSelection(index: *usize, window_start: *usize, count: usize, delta: i32) void {
    if (count == 0) return;
    const current: i32 = @intCast(index.* % count);
    var next = current + delta;
    if (next < 0) next = @as(i32, @intCast(count)) - 1;
    if (next >= @as(i32, @intCast(count))) next = 0;
    index.* = @intCast(next);
    window_start.* = updateEdgeStart(window_start.*, count, index.*, default_max_picker_rows);
}

pub fn updateEdgeStart(current_start: usize, count: usize, selected: usize, max_rows: u16) usize {
    if (count == 0 or max_rows == 0) return 0;
    const rows: usize = max_rows;
    if (count <= rows) return 0;
    const clamped_selected = @min(selected, count - 1);
    var start = @min(current_start, count - rows);
    if (clamped_selected < start) {
        start = clamped_selected;
    } else if (clamped_selected >= start + rows) {
        start = clamped_selected - rows + 1;
    }
    return start;
}
