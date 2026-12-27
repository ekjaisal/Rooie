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
const display_width = @import("../../core/shared/display_width.zig");
const assistant_wrap = @import("assistant_wrap.zig");

pub const WalkResult = struct {
    end_row: u32,
    end_col: u16,
};

pub fn walkText(start_row: u32, start_col: u16, bytes: []const u8, cols: u16) WalkResult {
    if (bytes.len == 0 or cols == 0) return .{ .end_row = start_row, .end_col = start_col };
    var row: u32 = start_row;
    var col: u16 = start_col;
    var i: usize = 0;
    while (i < bytes.len) {
        const ch = bytes[i];
        if (ch == 0x1b) {
            i = display_width.ansiSequenceEnd(bytes, i);
            continue;
        }
        switch (ch) {
            '\r' => {
                col = 1;
                i += 1;
                continue;
            },
            '\n' => {
                col = 1;
                row += 1;
                i += 1;
                continue;
            },
            else => {},
        }
        if (ch == '\t') {
            col = display_width.nextTabStopColumn(col, cols);
            i += 1;
            continue;
        }
        if (ch < 32) {
            i += 1;
            continue;
        }
        const unit = display_width.displayUnitAt(bytes, i);
        const w_usize = unit.cell_width;
        if (w_usize == 0) {
            i += unit.byte_len;
            continue;
        }
        const w: u16 = @intCast(w_usize);
        if (display_width.shouldWrapAt(col, w, cols)) {
            col = 1;
            row += 1;
        }
        col += w;
        i += unit.byte_len;
    }
    return .{ .end_row = row, .end_col = col };
}

pub fn nextCursorColForLine(line: []const u8, cols: u16) u16 {
    if (cols == 0) return 1;
    return @min(cols, walkText(1, 1, line, cols).end_col);
}

pub fn skipVisualRowsInLine(text: []const u8, cols: u16, skip_rows: u16) usize {
    if (skip_rows == 0 or cols == 0 or text.len == 0) return 0;
    var col: u16 = 1;
    var rows_skipped: u16 = 0;
    var i: usize = 0;
    while (i < text.len) {
        const ch = text[i];
        if (ch == 0x1b) {
            i = display_width.ansiSequenceEnd(text, i);
            continue;
        }
        if (ch == '\r') {
            col = 1;
            i += 1;
            continue;
        }
        if (ch == '\n') {
            col = 1;
            rows_skipped += 1;
            i += 1;
            if (rows_skipped >= skip_rows) return i;
            continue;
        }
        if (ch == '\t') {
            col = display_width.nextTabStopColumn(col, cols);
            i += 1;
            continue;
        }
        if (ch < 32) {
            i += 1;
            continue;
        }
        const unit = display_width.displayUnitAt(text, i);
        const w_usize = unit.cell_width;
        if (w_usize == 0) {
            i += unit.byte_len;
            continue;
        }
        const w: u16 = @intCast(w_usize);
        if (display_width.shouldWrapAt(col, w, cols)) {
            col = 1;
            rows_skipped += 1;
            if (rows_skipped >= skip_rows) return i;
        }
        col += w;
        i += unit.byte_len;
    }
    return text.len;
}

pub fn visualRowsForLine(text: []const u8, cols: u16) u16 {
    if (cols == 0) return 1;
    if (text.len == 0) return 1;
    var col: u16 = 1;
    var rows: u16 = 1;
    var rows_with_content: u16 = 0;
    var wrote_on_current_row = false;
    var i: usize = 0;
    while (i < text.len) {
        const ch = text[i];
        if (ch == 0x1b) {
            i = display_width.ansiSequenceEnd(text, i);
            continue;
        }
        switch (ch) {
            '\r' => {
                col = 1;
                i += 1;
                continue;
            },
            '\n' => {
                if (wrote_on_current_row) rows_with_content = rows;
                col = 1;
                rows += 1;
                wrote_on_current_row = false;
                i += 1;
                continue;
            },
            else => {},
        }
        if (ch == '\t') {
            col = display_width.nextTabStopColumn(col, cols);
            i += 1;
            continue;
        }
        if (ch < 32) {
            i += 1;
            continue;
        }
        const unit = display_width.displayUnitAt(text, i);
        i += unit.byte_len;
        const w_usize = unit.cell_width;
        if (w_usize == 0) continue;
        const w: u16 = @intCast(w_usize);
        if (display_width.shouldWrapAt(col, w, cols)) {
            col = 1;
            rows += 1;
            wrote_on_current_row = false;
        }
        col += w;
        wrote_on_current_row = true;
    }
    if (wrote_on_current_row) rows_with_content = rows;
    return if (rows_with_content == 0) 1 else rows_with_content;
}
