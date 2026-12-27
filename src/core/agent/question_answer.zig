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
const types = @import("../shared/types.zig");

const Allocator = std.mem.Allocator;

const EncodeError = Allocator.Error || std.Io.Writer.Error || error{
    AnswerCountMismatch,
};

pub fn encodeJson(
    alloc: Allocator,
    entries: []const types.QuestionBatchEntry,
    answers: []const []const u8,
) EncodeError![]u8 {
    if (entries.len != answers.len) return error.AnswerCountMismatch;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("[");
    for (entries, 0..) |entry, index| {
        if (index > 0) try out.writer.writeAll(",");
        try out.writer.writeAll("{\"question\":");
        try std.json.Stringify.value(entry.question, .{}, &out.writer);
        try out.writer.writeAll(",\"answer\":");
        try std.json.Stringify.value(answers[index], .{}, &out.writer);
        try out.writer.writeAll("}");
    }
    try out.writer.writeAll("]");
    return out.toOwnedSlice();
}

pub fn decodeJson(
    arena: Allocator,
    output: []const u8,
) Allocator.Error!?[]const types.QuestionAnswer {
    const root = std.json.parseFromSliceLeaky(
        std.json.Value,
        arena,
        output,
        .{},
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    if (root != .array) return null;
    const items = root.array.items;
    if (items.len < 1 or items.len > 4) return null;
    const answers = try arena.alloc(types.QuestionAnswer, items.len);
    for (items, 0..) |item, index| {
        if (item != .object) return null;
        const question = item.object.get("question") orelse return null;
        const answer = item.object.get("answer") orelse return null;
        if (question != .string or answer != .string) return null;
        answers[index] = .{
            .question = question.string,
            .answer = answer.string,
        };
    }
    return answers;
}
