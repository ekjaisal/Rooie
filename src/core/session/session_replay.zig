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
const io_mod = @import("../shared/io.zig");
const session_event = @import("session_event.zig");

const Allocator = std.mem.Allocator;
const Identifier = session_event.Identifier;

pub const CommitPosition = struct {
    log_generation: Identifier,
    through_seq: u64,
    through_event_id: Identifier,
    through_event_log_bytes: u64,
};

pub const LineRead = struct {
    bytes: []u8,
    next_offset: u64,
};

pub fn readBufferedLine(
    alloc: Allocator,
    reader: *std.Io.File.Reader,
    max_end: u64,
    cancelled: ?*const std.atomic.Value(bool),
) !?LineRead {
    if (cancelled) |stop| if (stop.load(.acquire)) return error.Cancelled;
    if (reader.logicalPos() >= max_end) return null;
    std.debug.assert(reader.interface.buffer.len > 0);
    var line: std.ArrayList(u8) = .empty;
    errdefer line.deinit(alloc);
    while (reader.logicalPos() < max_end) {
        if (cancelled) |stop| if (stop.load(.acquire)) return error.Cancelled;
        if (reader.interface.bufferedLen() == 0) {
            const buffer = reader.interface.buffer;
            reader.interface = std.Io.File.Reader.initInterface(buffer[0..@intCast(@min(
                buffer.len,
                max_end - reader.logicalPos(),
            ))]);
            defer reader.interface.buffer = buffer;
            reader.interface.fill(1) catch |err| switch (err) {
                error.EndOfStream => {
                    if (line.items.len == 0) return null;
                    return error.TruncatedEventFrame;
                },
                error.ReadFailed => return reader.err orelse error.ReadFailed,
            };
        }
        const buffered = reader.interface.buffered();
        const bytes = buffered[0..@intCast(@min(buffered.len, max_end - reader.logicalPos()))];
        const newline = std.mem.findScalar(u8, bytes, '\n');
        const count = if (newline) |end| end + 1 else bytes.len;
        try line.appendSlice(alloc, bytes[0..count]);
        reader.interface.toss(count);
        if (line.items.len > session_event.event_frame_max_bytes) return error.EventFrameTooLarge;
        if (newline != null) return .{
            .bytes = try line.toOwnedSlice(alloc),
            .next_offset = reader.logicalPos(),
        };
    }
    return error.TruncatedEventFrame;
}

pub fn readLineAt(
    alloc: Allocator,
    file: std.Io.File,
    offset: u64,
    max_end: u64,
) !?LineRead {
    return readLineAtWithCancellation(alloc, file, offset, max_end, null);
}

pub fn readLineAtCancellable(
    alloc: Allocator,
    file: std.Io.File,
    offset: u64,
    max_end: u64,
    cancelled: *const std.atomic.Value(bool),
) !?LineRead {
    return readLineAtWithCancellation(alloc, file, offset, max_end, cancelled);
}

fn readLineAtWithCancellation(
    alloc: Allocator,
    file: std.Io.File,
    offset: u64,
    max_end: u64,
    cancelled: ?*const std.atomic.Value(bool),
) !?LineRead {
    if (cancelled) |stop| {
        if (stop.load(.acquire)) return error.Cancelled;
    }
    if (offset >= max_end) return null;
    var line: std.ArrayList(u8) = .empty;
    errdefer line.deinit(alloc);
    var cursor = offset;
    var chunk: [8192]u8 = undefined;
    while (cursor < max_end) {
        if (cancelled) |stop| {
            if (stop.load(.acquire)) return error.Cancelled;
        }
        const limit = @min(@as(u64, chunk.len), max_end - cursor);
        const count = try file.readPositionalAll(
            io_mod.getIo(),
            chunk[0..@intCast(limit)],
            cursor,
        );
        if (count == 0) {
            if (line.items.len == 0) return null;
            return error.TruncatedEventFrame;
        }
        if (std.mem.findScalar(u8, chunk[0..count], '\n')) |newline| {
            try line.appendSlice(alloc, chunk[0 .. newline + 1]);
            cursor += newline + 1;
            if (line.items.len > session_event.event_frame_max_bytes) {
                return error.EventFrameTooLarge;
            }
            return .{
                .bytes = try line.toOwnedSlice(alloc),
                .next_offset = cursor,
            };
        }
        try line.appendSlice(alloc, chunk[0..count]);
        if (line.items.len > session_event.event_frame_max_bytes) {
            return error.EventFrameTooLarge;
        }
        cursor += count;
    }
    return error.TruncatedEventFrame;
}
