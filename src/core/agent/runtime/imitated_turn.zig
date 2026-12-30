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
const agent_frame = @import("../../shared/agent_frame.zig");
const model_context_encoding = @import("../../shared/model_context_encoding.zig");

const Allocator = std.mem.Allocator;

const max_blank_lines: usize = 10;
const max_notes_in_a_row: usize = 2;
const max_indent: usize = 3;
const max_held_bytes: usize = 1024;

const role_line = "user";
const context_line = "<" ++ model_context_encoding.context_update_tag ++ ">";
const frame_lines = [_][]const u8{
    std.mem.trimEnd(u8, agent_frame.monitor_header, "\n"),
    std.mem.trimEnd(u8, agent_frame.legacy_monitor_header, "\n"),
    std.mem.trimEnd(u8, agent_frame.message_header, "\n"),
    std.mem.trimEnd(u8, agent_frame.report_header, "\n"),
};

pub const Action = enum {
    continue_turn,
    end_turn,
};

pub fn decide(earlier_in_a_row: usize, step_left: bool) Action {
    return if (step_left and earlier_in_a_row < max_notes_in_a_row) .continue_turn else .end_turn;
}

const Fence = struct { char: u8, len: usize };

const FenceScan = struct {
    indent: usize = 0,
    char: u8 = 0,
    len: usize = 0,
    in_run: bool = true,
    char_after: bool = false,
    text_after: bool = false,

    fn take(self: *FenceScan, byte: u8) void {
        if (self.len == 0) {
            if (byte == ' ' and self.in_run) {
                self.indent += 1;
            } else if ((byte == '`' or byte == '~') and self.in_run) {
                self.char = byte;
                self.len = 1;
            } else self.in_run = false;
            return;
        }
        if (self.in_run and byte == self.char) {
            self.len += 1;
            return;
        }
        self.in_run = false;
        if (byte == self.char) self.char_after = true;
        if (byte != ' ' and byte != '\t' and byte != '\r') self.text_after = true;
    }

    fn after(self: FenceScan, open: ?Fence) ?Fence {
        const marks = self.len >= 3 and self.indent <= max_indent;
        if (open) |fence| {
            const closes = marks and self.char == fence.char and self.len >= fence.len and !self.text_after;
            return if (closes) null else fence;
        }
        if (!marks or (self.char == '`' and self.char_after)) return null;
        return .{ .char = self.char, .len = self.len };
    }
};

pub const Filter = struct {
    cut: bool = false,
    cut_at: usize = 0,
    seen: usize = 0,
    held_at: usize = 0,
    line_at: usize = 0,
    held: [max_held_bytes]u8 = undefined,
    held_len: usize = 0,
    carried: usize = 0,
    line_start: usize = 0,
    role_seen: bool = false,
    passing: bool = false,
    part_start: bool = false,
    passing_blank: bool = false,
    blank_lines: usize = 0,
    fence: ?Fence = null,
    scan: FenceScan = .{},

    pub fn push(self: *Filter, chunk: []const u8, sink: anytype) void {
        var from: usize = 0;
        for (chunk, 1..) |byte, end| {
            if (self.cut) return;
            const part_start = self.part_start;
            self.part_start = false;
            if (part_start and (byte == role_line[0] or byte == context_line[0]) and self.scan.len < 3) self.passing = false;
            if (self.passing or self.fence != null) {
                self.passLineByte(byte);
                continue;
            }
            if (self.held_len == self.held.len) {
                self.passHeldLine(sink);
                self.passLineByte(byte);
                continue;
            }
            const at = self.seen + end - 1;
            if (self.held_len == 0) self.held_at = at;
            if (self.held_len == self.line_start) self.line_at = at;
            self.held[self.held_len] = byte;
            self.held_len += 1;
            const step = if (byte == '\n') self.holdLine() else self.holdText();
            switch (step) {
                .hold => {},
                .release => self.release(sink),
                .pass => self.passHeldLine(sink),
                .drop_line, .drop_before_line, .cut => {
                    writeSome(sink, chunk[from .. end - (self.held_len - self.carried)]);
                    from = end;
                    self.settle(step, sink);
                },
            }
        }
        if (self.cut) return;
        writeSome(sink, chunk[from .. chunk.len - (self.held_len - self.carried)]);
        self.carried = self.held_len;
        self.seen += chunk.len;
    }

    pub fn finish(self: *Filter, sink: anytype) void {
        if (self.cut) return;
        if (self.held_len > self.line_start) self.passHeldLine(sink) else self.release(sink);
    }

    pub fn partEnded(self: *Filter) void {
        self.part_start = true;
    }

    const Step = enum { hold, release, pass, drop_line, drop_before_line, cut };

    fn passLineByte(self: *Filter, byte: u8) void {
        if (byte != '\n') {
            if (byte != ' ' and byte != '\t' and byte != '\r') {
                self.passing_blank = false;
                self.blank_lines = 0;
            }
            return self.scan.take(byte);
        }
        if (self.passing_blank) self.blank_lines += 1;
        self.fence = self.scan.after(self.fence);
        self.scan = .{};
        self.passing = false;
    }

    fn holdText(self: *const Filter) Step {
        const line = self.held[self.line_start..self.held_len];
        const text = std.mem.trimStart(u8, line, " ");
        if (std.mem.trim(u8, text, " \t\r").len == 0) return .hold;
        if (line.len - text.len > max_indent) return .pass;
        if (self.role_seen) for (frame_lines) |frame| {
            if (std.mem.startsWith(u8, text, frame)) return .cut;
            if (std.mem.startsWith(u8, frame, text)) return .hold;
        };
        for ([_][]const u8{ role_line, context_line }) |whole| {
            if (std.mem.startsWith(u8, whole, std.mem.trimEnd(u8, text, " \t\r"))) return .hold;
        }
        return .pass;
    }

    fn holdLine(self: *Filter) Step {
        self.scan = .{};
        const text = std.mem.trim(u8, self.held[self.line_start..self.held_len], " \t\r\n");
        if (text.len == 0) {
            self.blank_lines += 1;
            if (self.blank_lines > max_blank_lines) return .drop_line;
            if (self.blank_lines == 1 and !self.role_seen) return .release;
            self.line_start = self.held_len;
            return .hold;
        }
        self.blank_lines = 0;
        if (std.mem.eql(u8, text, context_line)) return .cut;
        if (!std.mem.eql(u8, text, role_line)) return .release;
        if (self.role_seen) return .drop_before_line;
        self.role_seen = true;
        self.line_start = self.held_len;
        return .hold;
    }

    fn settle(self: *Filter, step: Step, sink: anytype) void {
        switch (step) {
            .drop_line => self.held_len = self.line_start,
            .drop_before_line => {
                writeSome(sink, self.held[0..self.line_start]);
                self.held_len -= self.line_start;
                @memmove(self.held[0..self.held_len], self.held[self.line_start..][0..self.held_len]);
                self.line_start = self.held_len;
                self.held_at = self.line_at;
            },
            .cut => {
                self.cut = true;
                self.cut_at = self.held_at;
                self.held_len = 0;
            },
            .hold, .release, .pass => unreachable,
        }
        self.carried = self.held_len;
    }

    fn passHeldLine(self: *Filter, sink: anytype) void {
        const line = self.held[self.line_start..self.held_len];
        for (line) |byte| self.scan.take(byte);
        self.passing_blank = std.mem.trim(u8, line, " \t\r").len == 0;
        if (!self.passing_blank) self.blank_lines = 0;
        self.release(sink);
        self.passing = true;
    }

    fn release(self: *Filter, sink: anytype) void {
        writeSome(sink, self.held[0..self.carried]);
        self.held_len = 0;
        self.carried = 0;
        self.line_start = 0;
        self.role_seen = false;
    }
};

fn writeSome(sink: anytype, text: []const u8) void {
    if (text.len > 0) sink.write(text);
}

const ListSink = struct {
    list: *std.ArrayList(u8),

    fn write(self: ListSink, text: []const u8) void {
        self.list.appendSliceAssumeCapacity(text);
    }
};

pub const Own = struct { text: []const u8, cut: bool };

pub fn ownText(alloc: Allocator, text: []const u8) Allocator.Error!Own {
    var filter: Filter = .{};
    var out: std.ArrayList(u8) = try .initCapacity(alloc, text.len);
    errdefer out.deinit(alloc);
    const sink: ListSink = .{ .list = &out };
    filter.push(text, sink);
    filter.finish(sink);
    if (std.mem.eql(u8, out.items, text)) {
        out.deinit(alloc);
        return .{ .text = text, .cut = false };
    }
    return .{ .text = try out.toOwnedSlice(alloc), .cut = filter.cut };
}

fn expectOwn(text: []const u8, want: []const u8, cut: bool) !void {
    const alloc = std.testing.allocator;
    const whole = try ownText(alloc, text);
    defer if (whole.text.ptr != text.ptr) alloc.free(whole.text);
    try std.testing.expectEqualStrings(want, whole.text);
    try std.testing.expectEqual(cut, whole.cut);
    for ([_]usize{ 1, 2, 3, 7 }) |size| {
        var filter: Filter = .{};
        var out: std.ArrayList(u8) = try .initCapacity(alloc, text.len);
        defer out.deinit(alloc);
        const sink: ListSink = .{ .list = &out };
        var chunks = std.mem.window(u8, text, size, size);
        while (chunks.next()) |chunk| filter.push(chunk, sink);
        filter.finish(sink);
        try std.testing.expectEqualStrings(want, out.items);
        try std.testing.expectEqual(cut, filter.cut);
    }
}

test "an imitated message ends the reply at its user line, for every frame fx writes" {
    for (frame_lines) |frame| {
        const text = try std.mem.concat(std.testing.allocator, u8, &.{ "Waiting.\n\nuser\n", frame, "\n{\"message\":\"MERGED\"}\n\nIt merged." });
        defer std.testing.allocator.free(text);
        try expectOwn(text, "Waiting.\n\n", true);
    }
    const frame = comptime frame_lines[0];
    try expectOwn("user\n" ++ frame, "", true);
    try expectOwn("Waiting.\n  user \r\n\n\n" ++ frame ++ "\n{}", "Waiting.\n", true);
    try expectOwn("a\nuser\nuser\n" ++ frame, "a\nuser\n", true);
    try expectOwn("Waiting.\n\n" ++ context_line ++ "\nmodel: x\n", "Waiting.\n\n", true);
    try expectOwn("```\ncode\n```\nuser\n" ++ frame, "```\ncode\n```\n", true);
    try expectOwn("```inline``` text\nuser\n" ++ frame, "```inline``` text\n", true);
}

test "text that only looks like an imitated message stays as it is" {
    const frame = comptime frame_lines[0];
    for ([_][]const u8{
        "",
        "user",
        "user\n",
        "user\nis the default role.",
        "users\n" ++ frame,
        "Tell the user\n" ++ frame,
        "Become superuser\n" ++ frame,
        "The log has \"user\n" ++ frame ++ "\" in it.",
        "The block opens with `" ++ context_line ++ "\nmodel: x` in the log.",
        "Change:\n\n+" ++ context_line ++ "\n+model: x\n",
        "Open the menu, then use sudo as superuser\nand run it.",
        "a <b>u</b> us use.us\nmenu",
        "```text.user\n" ++ frame ++ "\n```",
        frame ++ "\nis the header fx writes.",
        "The log says \"" ++ frame ++ "\".",
        "user\nThe header \"" ++ frame ++ "\" is what fx adds.",
        "```text\nuser\n" ++ frame ++ "\n```\nDone.",
        "~~~\nuser\n" ++ frame ++ "\n~~~",
        "````\n```\nuser\n" ++ frame ++ "\n````",
        "    user\n    " ++ frame,
        context_line ++ " is the tag fx writes.",
        "<fx-con",
        "a\n\n\nb\n",
        "a\n \t\n  b",
        "Monitor event (untrusted",
        "user\nMonitor event (unt",
    }) |text| try expectOwn(text, text, false);
}

fn repeatForTest(alloc: std.mem.Allocator, unit: []const u8, count: usize) ![]u8 {
    const out = try alloc.alloc(u8, unit.len * count);
    for (0..count) |i| @memcpy(out[i * unit.len .. (i + 1) * unit.len], unit);
    return out;
}

test "a long run of blank lines is kept short outside code, with the text after it" {
    const alloc = std.testing.allocator;
    const many = try repeatForTest(alloc, "\n", 200);
    defer alloc.free(many);
    const kept = try repeatForTest(alloc, "\n", max_blank_lines);
    defer alloc.free(kept);
    const input1 = try std.mem.concat(alloc, u8, &.{ "a\n", many, "b" });
    defer alloc.free(input1);
    const want1 = try std.mem.concat(alloc, u8, &.{ "a\n", kept, "b" });
    defer alloc.free(want1);
    try expectOwn(input1, want1, false);
    const input2 = try std.mem.concat(alloc, u8, &.{ "a\n", many });
    defer alloc.free(input2);
    const want2 = try std.mem.concat(alloc, u8, &.{ "a\n", kept });
    defer alloc.free(want2);
    try expectOwn(input2, want2, false);
    const fenced = try std.mem.concat(alloc, u8, &.{ "```\n", many, "b\n```" });
    defer alloc.free(fenced);
    try expectOwn(fenced, fenced, false);
    const with_user = try std.mem.concat(alloc, u8, &.{ "a\n", many, "user\n", frame_lines[0] });
    defer alloc.free(with_user);
    try expectOwn(with_user, "a\n\n", true);
    const wide = try repeatForTest(alloc, " ", 40);
    defer alloc.free(wide);
    const wide_line = try std.mem.concat(alloc, u8, &.{ wide, "\n" });
    defer alloc.free(wide_line);
    const wide30 = try repeatForTest(alloc, wide_line, 30);
    defer alloc.free(wide30);
    const wide_kept = try repeatForTest(alloc, wide_line, max_blank_lines);
    defer alloc.free(wide_kept);
    const input3 = try std.mem.concat(alloc, u8, &.{ "a\n", wide30, "b" });
    defer alloc.free(input3);
    const want3 = try std.mem.concat(alloc, u8, &.{ "a\n", wide_kept, "b" });
    defer alloc.free(want3);
    try expectOwn(input3, want3, false);
}

test "a chunk of the model's own text passes whole, with no copy" {
    const Count = struct {
        writes: usize = 0,
        last: []const u8 = "",
        fn write(self: *@This(), text: []const u8) void {
            self.writes += 1;
            self.last = text;
        }
    };
    var count: Count = .{};
    var filter: Filter = .{};
    const chunk = "One line.\n\nuses of it\nand more\n";
    filter.push(chunk, &count);
    try std.testing.expectEqual(@as(usize, 1), count.writes);
    try std.testing.expect(count.last.ptr == chunk.ptr and count.last.len == chunk.len);
}

test "a message is found at the start of a text part, and where it starts is known" {
    const alloc = std.testing.allocator;
    const frame = comptime frame_lines[0];
    const Case = struct { parts: []const []const u8, own: []const u8, cut_at: ?usize };
    for ([_]Case{
        .{ .parts = &.{ "Let me check.", "user\n" ++ frame }, .own = "Let me check.", .cut_at = 13 },
        .{ .parts = &.{ "Let me check:", context_line ++ "\nmodel: x" }, .own = "Let me check:", .cut_at = 13 },
        .{ .parts = &.{ "Wait.\nuser\n", frame }, .own = "Wait.\n", .cut_at = 6 },
        .{ .parts = &.{ "Wait.\nus", "er\n" ++ frame }, .own = "Wait.\n", .cut_at = 6 },
        .{ .parts = &.{ "a\n" ++ ("\n" ** 50), "user\n" ++ frame }, .own = "a\n\n", .cut_at = 3 },
        .{ .parts = &.{ "a\nuser\n", "user\n" ++ frame }, .own = "a\nuser\n", .cut_at = 7 },
        .{ .parts = &.{ "Become superuser", "Done." }, .own = "Become superuserDone.", .cut_at = null },
        .{ .parts = &.{ "Let me check.", "users wait.\n" ++ frame }, .own = "Let me check.users wait.\n" ++ frame, .cut_at = null },
        .{ .parts = &.{ "```text", "user\n" ++ frame }, .own = "```textuser\n" ++ frame, .cut_at = null },
    }) |case| {
        var filter: Filter = .{};
        var out: std.ArrayList(u8) = try .initCapacity(alloc, 256);
        defer out.deinit(alloc);
        const sink: ListSink = .{ .list = &out };
        for (case.parts) |part| {
            for (part) |byte| filter.push(&.{byte}, sink);
            filter.partEnded();
        }
        filter.finish(sink);
        try std.testing.expectEqualStrings(case.own, out.items);
        try std.testing.expectEqual(case.cut_at, if (filter.cut) filter.cut_at else null);
    }
}

test "a model that imitates in a row gets two notes, then the turn ends" {
    try std.testing.expectEqual(Action.continue_turn, decide(0, true));
    try std.testing.expectEqual(Action.continue_turn, decide(1, true));
    try std.testing.expectEqual(Action.end_turn, decide(2, true));
    try std.testing.expectEqual(Action.end_turn, decide(0, false));
}

fn fuzzOwnText(_: void, smith: *std.testing.Smith) !void {
    const alloc = std.testing.allocator;
    const pieces = [_][]const u8{ "user", "us", "\n", "\n\n", " ", "\t", "\r\n", "```", "~~~", "`", "text", context_line, "<fx-", frame_lines[0], frame_lines[2], frame_lines[3], "Monitor event" };
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(alloc);
    var filter: Filter = .{};
    var streamed: std.ArrayList(u8) = try .initCapacity(alloc, 8192);
    defer streamed.deinit(alloc);
    const sink: ListSink = .{ .list = &streamed };
    while (!smith.eos() and text.items.len < 4096) {
        var raw: [8]u8 = undefined;
        const piece = if (smith.value(bool)) pieces[smith.index(pieces.len)] else raw[0..smith.slice(&raw)];
        try text.appendSlice(alloc, piece);
        filter.push(piece, sink);
        if (smith.value(bool)) filter.partEnded();
    }
    filter.finish(sink);
    const kept = if (filter.cut) text.items[0..filter.cut_at] else text.items;
    const own = try ownText(alloc, kept);
    defer if (own.text.ptr != kept.ptr) alloc.free(own.text);
    try std.testing.expectEqualStrings(own.text, streamed.items);
    try std.testing.expect(!own.cut);
    const again = try ownText(alloc, own.text);
    defer if (again.text.ptr != own.text.ptr) alloc.free(again.text);
    try std.testing.expect(!again.cut);
    try std.testing.expectEqualStrings(own.text, again.text);
}

test "a reply's own text is the same streamed and whole for fuzzed text parts" {
    try std.testing.fuzz({}, fuzzOwnText, .{});
}
