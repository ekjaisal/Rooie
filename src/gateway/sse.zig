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
const builtin = @import("builtin");

const Error = error{ OutOfMemory, ReadFailed, Cancelled, EventTooLarge, StreamTooLarge };

const Line = union(enum) { boundary, data: []const u8, ignored };

fn classify(line: []const u8) Line {
    if (line.len == 0) return .boundary;
    const colon = std.mem.findScalar(u8, line, ':') orelse line.len;
    if (!std.mem.eql(u8, line[0..colon], "data")) return .ignored;
    var value = if (colon < line.len) line[colon + 1 ..] else "";
    if (value.len > 0 and value[0] == ' ') value = value[1..];
    return .{ .data = value };
}

fn line_end(bytes: []const u8) usize {
    var offset: usize = 0;
    if (std.simd.suggestVectorLength(u8)) |width| {
        const Vector = @Vector(width, u8);
        while (bytes.len - offset >= width) : (offset += width) {
            const chunk: Vector = bytes[offset..][0..width].*;
            const matches = @select(bool, chunk == @as(Vector, @splat('\r')), @as(@Vector(width, bool), @splat(true)), chunk == @as(Vector, @splat('\n')));
            if (std.simd.firstTrue(matches)) |index| return offset + index;
        }
    }
    for (bytes[offset..], offset..) |byte, index| {
        if (byte == '\r' or byte == '\n') return index;
    }
    return bytes.len;
}

pub const Reader = struct {
    max_event_bytes: usize,
    max_total_bytes: ?usize = null,
    line: std.ArrayList(u8) = .empty,
    data: std.ArrayList(u8) = .empty,
    total_bytes: usize = 0,
    first_line: bool = true,
    skip_lf: bool = false,
    pub fn deinit(self: *Reader, alloc: std.mem.Allocator) void {
        self.line.deinit(alloc);
        self.data.deinit(alloc);
        self.* = undefined;
    }
    pub fn next(self: *Reader, alloc: std.mem.Allocator, source: *std.Io.Reader, cancelled: *const std.atomic.Value(bool)) Error!?[]const u8 {
        self.data.clearRetainingCapacity();
        var saw_data = false;
        while (try self.read_line(alloc, source, cancelled)) |raw| {
            const line = if (self.first_line and std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;
            self.first_line = false;
            switch (classify(line)) {
                .ignored => {},
                .boundary => if (saw_data) return self.data.items,
                .data => |value| {
                    if (saw_data) {
                        if (self.data.items.len == self.max_event_bytes) return error.EventTooLarge;
                        try self.data.append(alloc, '\n');
                    }
                    if (value.len > self.max_event_bytes - self.data.items.len) return error.EventTooLarge;
                    if (!saw_data and self.line.items.len > 0) {
                        std.mem.copyForwards(u8, self.line.items[0..value.len], value);
                        self.line.items.len = value.len;
                        std.mem.swap(std.ArrayList(u8), &self.line, &self.data);
                    } else try self.data.appendSlice(alloc, value);
                    saw_data = true;
                },
            }
        }
        return null;
    }
    fn consume(self: *Reader, source: *std.Io.Reader, count: usize) Error!void {
        if (self.max_total_bytes) |limit| {
            if (count > limit - self.total_bytes) return error.StreamTooLarge;
            self.total_bytes += count;
        }
        source.toss(count);
    }
    fn read_line(self: *Reader, alloc: std.mem.Allocator, source: *std.Io.Reader, cancelled: *const std.atomic.Value(bool)) Error!?[]const u8 {
        self.line.clearRetainingCapacity();
        while (true) {
            if (cancelled.load(.seq_cst)) return error.Cancelled;
            var bytes = source.peekGreedy(1) catch |err| switch (err) {
                error.EndOfStream => return null,
                error.ReadFailed => return error.ReadFailed,
            };
            if (cancelled.load(.seq_cst)) return error.Cancelled;
            if (self.skip_lf) {
                self.skip_lf = false;
                if (bytes[0] == '\n') {
                    try self.consume(source, 1);
                    bytes = bytes[1..];
                    if (bytes.len == 0) continue;
                }
            }
            const end = line_end(bytes);
            if (end > self.max_event_bytes - self.line.items.len) return error.EventTooLarge;
            if (end < bytes.len) {
                self.skip_lf = bytes[end] == '\r';
                try self.consume(source, end + 1);
                if (self.line.items.len == 0) return bytes[0..end];
                try self.line.appendSlice(alloc, bytes[0..end]);
                return self.line.items;
            }
            try self.consume(source, end);
            try self.line.appendSlice(alloc, bytes);
        }
    }
};

pub const RepetitionDetector = struct {
    pub const min_channel_bytes: usize = 16 * 1024;
    pub const min_repeat_bytes: usize = 8 * 1024;
    pub const window_bytes: usize = 16 * 1024;
    pub const max_period_bytes: usize = 8 * 1024;
    const hash_window_bytes: usize = 32;
    const table_len: usize = 4096;
    const table_mask: usize = table_len - 1;
    const hash_base: u64 = 1315423911;
    const hash_base_pow: u64 = powU64(hash_base, hash_window_bytes - 1);
    const scan_budget_per_byte: u32 = 8;
    const max_scan_budget: u32 = 32 * 1024;
    const CompareCount = if (builtin.is_test) u64 else u0;

    last_pos: ?*[table_len]u32 = null,
    total_bytes: u64 = 0,
    hash: u64 = 0,
    active_run: u32 = 0,
    scan_budget: u32 = 0,
    active_period: u16 = 0,
    comparisons: CompareCount = 0,

    fn powU64(base: u64, exp: usize) u64 {
        var result: u64 = 1;
        for (0..exp) |_| result *%= base;
        return result;
    }

    fn allocTable(self: *RepetitionDetector, alloc: std.mem.Allocator) std.mem.Allocator.Error!void {
        const table = try alloc.create([table_len]u32);
        table.* = @splat(0);
        self.last_pos = table;
    }

    pub fn deinit(self: *RepetitionDetector, alloc: std.mem.Allocator) void {
        if (self.last_pos) |table| {
            alloc.destroy(table);
            self.last_pos = null;
        }
    }

    pub fn feedSlice(self: *RepetitionDetector, alloc: std.mem.Allocator, full: []const u8, prev_len: usize) std.mem.Allocator.Error!bool {
        std.debug.assert(prev_len <= full.len);
        if (full.len < min_channel_bytes) return false;
        const start = if (self.last_pos == null) blk: {
            try self.allocTable(alloc);
            self.total_bytes = 0;
            self.hash = 0;
            self.active_period = 0;
            self.active_run = 0;
            self.scan_budget = 0;
            break :blk 0;
        } else prev_len;
        for (start..full.len) |idx| {
            if (self.step(full[idx], full, false)) return true;
        }
        return false;
    }

    inline fn byteAt(buf: []const u8, comptime is_ring: bool, pos: u64) u8 {
        const index: usize = if (is_ring) @intCast(pos & (window_bytes - 1)) else @intCast(pos);
        return buf[index];
    }

    inline fn step(self: *RepetitionDetector, byte: u8, buf: []const u8, comptime is_ring: bool) bool {
        const pos = self.total_bytes;
        const end_pos = pos + 1;
        self.total_bytes = end_pos;
        if (pos >= hash_window_bytes) {
            self.hash -%= @as(u64, byteAt(buf, is_ring, pos - hash_window_bytes)) *% hash_base_pow;
        }
        self.hash = self.hash *% hash_base +% byte;
        self.scan_budget = @min(max_scan_budget, self.scan_budget + scan_budget_per_byte);
        if (end_pos < hash_window_bytes) return false;

        const table = self.last_pos.?;
        const bucket: usize = @intCast((self.hash ^ (self.hash >> 24) ^ (self.hash >> 48)) & table_mask);
        const prev = table[bucket];
        const tag: u32 = @truncate(end_pos);
        table[bucket] = tag;

        if (self.active_period != 0) {
            if (comptime builtin.is_test) self.comparisons += 1;
            if (byte == byteAt(buf, is_ring, pos - self.active_period)) {
                self.active_run +|= 1;
            } else {
                self.active_period = 0;
                self.active_run = 0;
            }
        }
        if (self.active_period == 0 and prev != 0 and tag != 0 and self.scan_budget >= hash_window_bytes) {
            const dist: usize = tag -% prev;
            const avail: usize = @intCast(@min(end_pos, window_bytes));
            if (dist >= 1 and dist <= max_period_bytes and dist + hash_window_bytes <= avail) {
                var matched: usize = 0;
                while (matched < hash_window_bytes) : (matched += 1) {
                    if (comptime builtin.is_test) self.comparisons += 1;
                    if (byteAt(buf, is_ring, pos - matched) != byteAt(buf, is_ring, pos - matched - dist)) break;
                }
                self.scan_budget -|= @intCast(matched + @intFromBool(matched < hash_window_bytes));
                if (matched == hash_window_bytes) {
                    const max_back = avail - dist;
                    while (matched < max_back and self.scan_budget > 0) {
                        self.scan_budget -= 1;
                        if (comptime builtin.is_test) self.comparisons += 1;
                        if (byteAt(buf, is_ring, pos - matched) != byteAt(buf, is_ring, pos - matched - dist)) break;
                        matched += 1;
                    }
                    self.active_period = @intCast(dist);
                    self.active_run = @intCast(dist + matched);
                }
            }
        }
        return end_pos >= min_channel_bytes and
            self.active_period != 0 and
            self.active_run >= min_repeat_bytes and
            self.active_run >= @as(u32, self.active_period) * 2;
    }
};

pub const RepetitionChannel = struct {
    ring: ?*[RepetitionDetector.window_bytes]u8 = null,
    buffered: u16 = 0,
    detector: RepetitionDetector = .{},

    pub fn deinit(self: *RepetitionChannel, alloc: std.mem.Allocator) void {
        self.detector.deinit(alloc);
        if (self.ring) |ring| {
            alloc.destroy(ring);
            self.ring = null;
        }
    }

    pub fn feed(self: *RepetitionChannel, alloc: std.mem.Allocator, delta: []const u8) std.mem.Allocator.Error!bool {
        if (delta.len == 0) return false;
        const ring = self.ring orelse blk: {
            const allocated = try alloc.create([RepetitionDetector.window_bytes]u8);
            allocated.* = undefined;
            self.ring = allocated;
            break :blk allocated;
        };
        if (self.detector.last_pos == null) {
            const buffered: usize = self.buffered;
            if (delta.len < RepetitionDetector.min_channel_bytes - buffered) {
                @memcpy(ring[buffered .. buffered + delta.len], delta);
                self.buffered = @intCast(buffered + delta.len);
                return false;
            }
            try self.detector.allocTable(alloc);
            self.buffered = 0;
            for (0..buffered) |idx| {
                _ = self.detector.step(ring[idx], ring, true);
            }
        }
        for (delta) |byte| {
            const pos: usize = @intCast(self.detector.total_bytes & (RepetitionDetector.window_bytes - 1));
            ring[pos] = byte;
            if (self.detector.step(byte, ring, true)) return true;
        }
        return false;
    }
};

fn fillUniqueAscii(buf: []u8, seed: usize) void {
    for (buf, 0..) |*b, i| {
        const x = (i +% seed) *% 2654435761;
        b.* = @intCast('a' + ((x ^ (x >> 7) ^ (x >> 15)) % 26));
    }
}

fn check_allocations(alloc: std.mem.Allocator) !void {
    var fixed = std.Io.Reader.fixed("data: first\ndata: second\n\n");
    var buffer: [3]u8 = undefined;
    var source = fixed.limited(.unlimited, &buffer);
    var reader = Reader{ .max_event_bytes = 128 };
    defer reader.deinit(alloc);
    const cancelled = std.atomic.Value(bool).init(false);
    try std.testing.expectEqualStrings("first\nsecond", (try reader.next(alloc, &source.interface, &cancelled)).?);
}

fn repeatForTest(alloc: std.mem.Allocator, unit: []const u8, count: usize) ![]u8 {
    const out = try alloc.alloc(u8, unit.len * count);
    for (0..count) |i| @memcpy(out[i * unit.len .. (i + 1) * unit.len], unit);
    return out;
}

test "streaming repetition breaker: triggers at 8 KiB for pattern sizes 1..8192 past 16 KiB" {
    const alloc = std.testing.allocator;
    var below = RepetitionChannel{};
    defer below.deinit(alloc);
    const short_rep = try repeatForTest(alloc, "a", RepetitionDetector.min_channel_bytes - 1);
    defer alloc.free(short_rep);
    try std.testing.expect(!(try below.feed(alloc, short_rep)));

    var preamble: [RepetitionDetector.min_channel_bytes + 64]u8 = undefined;
    fillUniqueAscii(&preamble, 11);
    preamble[preamble.len - 1] = 0xff;

    for ([_]usize{ 1, 2, 7, 32, 64, 1_024, 4_096, 8_192 }) |period| {
        const unit = try alloc.alloc(u8, period);
        defer alloc.free(unit);
        fillUniqueAscii(unit, 10_000 + period * 13);
        const trigger_len = @max(RepetitionDetector.min_repeat_bytes, period * 2);

        var ch = RepetitionChannel{};
        defer ch.deinit(alloc);
        try std.testing.expect(!(try ch.feed(alloc, &preamble)));

        var fed: usize = 0;
        while (fed + 1 < trigger_len) {
            const want = @min(period, trigger_len - 1 - fed);
            const start = fed % period;
            const take = @min(want, period - start);
            try std.testing.expect(!(try ch.feed(alloc, unit[start .. start + take])));
            fed += take;
        }
        const final_byte = [_]u8{unit[(trigger_len - 1) % period]};
        try std.testing.expect(try ch.feed(alloc, &final_byte));
    }
}

test "streaming repetition breaker: allows boilerplate, normal line starts, and good repeating files" {
    const alloc = std.testing.allocator;
    var preamble: [18 * 1024]u8 = undefined;
    fillUniqueAscii(&preamble, 3);
    const unit32 = "BOILERPLATE_32_BYTE_UNIT_0123456";
    var unit512: [512]u8 = undefined;
    fillUniqueAscii(&unit512, 77);
    const zeros_row = "  [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],\n";
    const fixture_row = "  {\"role\": \"member\", \"active\": true, \"tier\": 1},\n";

    var ch = RepetitionChannel{};
    defer ch.deinit(alloc);
    try std.testing.expect(!(try ch.feed(alloc, &preamble)));
    for (0..20) |_| try std.testing.expect(!(try ch.feed(alloc, unit32)));
    try std.testing.expect(!(try ch.feed(alloc, "|SEP1|")));
    for (0..8) |_| try std.testing.expect(!(try ch.feed(alloc, &unit512)));
    try std.testing.expect(!(try ch.feed(alloc, "|SEP2|")));
    const zs = try repeatForTest(alloc, "z", 8_000);
    defer alloc.free(zs);
    try std.testing.expect(!(try ch.feed(alloc, zs)));
    try std.testing.expect(!(try ch.feed(alloc, "|SEP3|")));
    for (0..80) |_| try std.testing.expect(!(try ch.feed(alloc, zeros_row)));
    try std.testing.expect(!(try ch.feed(alloc, "|SEP4|")));
    for (0..75) |_| try std.testing.expect(!(try ch.feed(alloc, fixture_row)));
    try std.testing.expect(!(try ch.feed(alloc, "|SEP5|")));
    const dashes = try repeatForTest(alloc, "|---", 300);
    defer alloc.free(dashes);
    try std.testing.expect(!(try ch.feed(alloc, dashes)));
    const spaces = try repeatForTest(alloc, " \t\r\n", 400);
    defer alloc.free(spaces);
    try std.testing.expect(!(try ch.feed(alloc, spaces)));

    const lines = try alloc.alloc(u8, 40_000);
    defer alloc.free(lines);
    var filled: usize = 0;
    var line_index: usize = 0;
    while (filled + 64 < lines.len) : (line_index += 1) {
        const line = try std.fmt.bufPrint(lines[filled..], "path/to/file_{d}.txt: content line {d}\n", .{ line_index, line_index });
        filled += line.len;
    }
    try std.testing.expect(!(try ch.feed(alloc, lines[0..filled])));

    const unique = try alloc.alloc(u8, 120 * 1024);
    defer alloc.free(unique);
    fillUniqueAscii(unique, 999);
    try std.testing.expect(!(try ch.feed(alloc, unique)));
}

test "streaming repetition breaker: stays linear on pathological input and allocates last_pos lazily" {
    const alloc = std.testing.allocator;
    var path_ch = RepetitionChannel{};
    defer path_ch.deinit(alloc);
    var total_fed: usize = 0;
    for (0..100) |i| {
        const ab = try repeatForTest(alloc, "ab", 512);
        defer alloc.free(ab);
        var sep: [16]u8 = undefined;
        fillUniqueAscii(&sep, 50_000 + i * 29);
        try std.testing.expect(!(try path_ch.feed(alloc, ab)));
        try std.testing.expect(!(try path_ch.feed(alloc, &sep)));
        total_fed += ab.len + sep.len;
    }
    try std.testing.expect(path_ch.detector.comparisons <= total_fed * 10);

    var ab_ch = RepetitionChannel{};
    defer ab_ch.deinit(alloc);
    const ab_many = try repeatForTest(alloc, "ab", 64 * 1024);
    defer alloc.free(ab_many);
    try std.testing.expect(try ab_ch.feed(alloc, ab_many));
    try std.testing.expect(ab_ch.detector.comparisons <= RepetitionDetector.min_channel_bytes * 2);

    var pad_ch = RepetitionChannel{};
    defer pad_ch.deinit(alloc);
    var pad_total: usize = 0;
    for (0..64) |i| {
        const spaces = try repeatForTest(alloc, " ", 2_000);
        defer alloc.free(spaces);
        var sep: [16]u8 = undefined;
        fillUniqueAscii(&sep, 90_000 + i * 37);
        try std.testing.expect(!(try pad_ch.feed(alloc, spaces)));
        try std.testing.expect(!(try pad_ch.feed(alloc, &sep)));
        pad_total += spaces.len + sep.len;
    }
    try std.testing.expect(pad_ch.detector.comparisons <= pad_total * 10);

    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    var slice_det = RepetitionDetector{};
    defer slice_det.deinit(alloc);
    const small = try repeatForTest(alloc, "a", RepetitionDetector.min_channel_bytes - 1);
    defer alloc.free(small);
    try std.testing.expect(!(try slice_det.feedSlice(failing.allocator(), small, 0)));
    try std.testing.expect(slice_det.last_pos == null);
    try std.testing.expectEqual(@as(usize, 0), failing.alloc_index);

    const exact = try repeatForTest(alloc, "a", RepetitionDetector.min_channel_bytes);
    defer alloc.free(exact);
    try std.testing.expect(try slice_det.feedSlice(alloc, exact, small.len));
    try std.testing.expect(slice_det.last_pos != null);
    slice_det.deinit(alloc);
    try std.testing.expect(slice_det.last_pos == null);

    var lazy_ch = RepetitionChannel{};
    defer lazy_ch.deinit(alloc);
    try std.testing.expect(!(try lazy_ch.feed(alloc, small)));
    try std.testing.expect(lazy_ch.detector.last_pos == null);
}

test "streaming repetition breaker: same detection for whole and chunked feeds" {
    const alloc = std.testing.allocator;
    const total = RepetitionDetector.min_channel_bytes + RepetitionDetector.min_repeat_bytes + 64;
    const data = try alloc.alloc(u8, total);
    defer alloc.free(data);
    const pattern = "0123456789abcdef";
    for (data, 0..) |*b, i| b.* = pattern[i % pattern.len];
    var whole = RepetitionChannel{};
    defer whole.deinit(alloc);
    const expected = try whole.feed(alloc, data);
    try std.testing.expect(expected);
    var chunked = RepetitionChannel{};
    defer chunked.deinit(alloc);
    var got = false;
    var off: usize = 0;
    while (off < data.len) : (off += 37) {
        const end = @min(off + 37, data.len);
        if (!got and try chunked.feed(alloc, data[off..end])) got = true;
    }
    try std.testing.expectEqual(expected, got);
    var sliced = RepetitionDetector{};
    defer sliced.deinit(alloc);
    var got_slice = false;
    off = 0;
    while (off < data.len) : (off += 37) {
        const end = @min(off + 37, data.len);
        if (!got_slice and try sliced.feedSlice(alloc, data[0..end], off)) got_slice = true;
    }
    try std.testing.expectEqual(expected, got_slice);
}
