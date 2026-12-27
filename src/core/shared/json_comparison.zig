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

pub fn serializedEqual(alloc: std.mem.Allocator, lhs: []const u8, rhs: []const u8) std.mem.Allocator.Error!bool {
    if (std.mem.eql(u8, lhs, rhs)) return true;
    var left = std.json.parseFromSlice(std.json.Value, alloc, lhs, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer left.deinit();
    var right = std.json.parseFromSlice(std.json.Value, alloc, rhs, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer right.deinit();
    const Frame = struct { left: std.json.Value, right: std.json.Value, index: usize = 0 };
    var pending: std.ArrayList(Frame) = .empty;
    defer pending.deinit(alloc);
    try pending.append(alloc, .{ .left = left.value, .right = right.value });
    while (pending.items.len > 0) {
        const frame = &pending.items[pending.items.len - 1];
        if (std.meta.activeTag(frame.left) != std.meta.activeTag(frame.right)) return false;
        switch (frame.left) {
            .null => {},
            .bool => |value| if (value != frame.right.bool) return false,
            .integer => |value| if (value != frame.right.integer) return false,
            .float => |value| if (value != frame.right.float) return false,
            .number_string => |value| if (!std.mem.eql(u8, value, frame.right.number_string)) return false,
            .string => |value| if (!std.mem.eql(u8, value, frame.right.string)) return false,
            .array => |values| {
                if (values.items.len != frame.right.array.items.len) return false;
                if (frame.index < values.items.len) {
                    const next = Frame{ .left = values.items[frame.index], .right = frame.right.array.items[frame.index] };
                    frame.index += 1;
                    try pending.append(alloc, next);
                    continue;
                }
            },
            .object => |fields| {
                if (fields.count() != frame.right.object.count()) return false;
                if (frame.index < fields.count()) {
                    const value = frame.right.object.get(fields.keys()[frame.index]) orelse return false;
                    const next = Frame{ .left = fields.values()[frame.index], .right = value };
                    frame.index += 1;
                    try pending.append(alloc, next);
                    continue;
                }
            },
        }
        _ = pending.pop();
    }
    return true;
}

fn expectComparisonAllocations(alloc: std.mem.Allocator) !void {
    try std.testing.expect(try serializedEqual(alloc, "{\"a\":[1,{\"b\":true}]}", " { \"a\" : [1, {\"b\":true}] } "));
    try std.testing.expect(!try serializedEqual(alloc, "{\"a\":[1,{\"b\":true}]}", "{\"a\":[1,{\"b\":false}]}"));
}
