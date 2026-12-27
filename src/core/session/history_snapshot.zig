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
const debug_trace = @import("../shared/debug_trace.zig");
const platform = @import("../shared/platform.zig");

const Allocator = std.mem.Allocator;

const private_file_permissions = platform.permissionsFromMode(0o600);

pub const file_name = "history-cache.bin";

const magic = "rooie-history-cache\x1a\n";

const format_version: u16 = 3;

const max_frame_bytes: u32 = 1024 * 1024 * 1024;

const max_frames: usize = 4 * 1024 * 1024;

const EncodeError = error{ OutOfMemory, PayloadTooLarge };
const DecodeError = error{ InvalidCache, OutOfMemory };

fn encodeAny(out: *std.ArrayList(u8), alloc: Allocator, value: anytype) EncodeError!void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .bool => try out.append(alloc, @intFromBool(value)),
        .int => |info| {
            if (info.bits > 64) @compileError("snapshot codec: integer too wide: " ++ @typeName(T));
            const wide: u64 = if (info.signedness == .signed)
                @bitCast(@as(i64, value))
            else
                std.math.cast(u64, value) orelse return error.PayloadTooLarge;
            var buf: [8]u8 = undefined;
            std.mem.writeInt(u64, &buf, wide, .little);
            try out.appendSlice(alloc, &buf);
        },
        .@"enum" => |info| {
            if (@bitSizeOf(info.tag_type) > 8) @compileError("snapshot codec: enum tag too wide: " ++ @typeName(T));
            try out.append(alloc, std.math.cast(u8, @intFromEnum(value)) orelse return error.PayloadTooLarge);
        },
        .optional => {
            if (value) |inner| {
                try out.append(alloc, 1);
                try encodeAny(out, alloc, inner);
            } else {
                try out.append(alloc, 0);
            }
        },
        .pointer => |info| switch (info.size) {
            .slice => {
                const len: u32 = std.math.cast(u32, value.len) orelse return error.PayloadTooLarge;
                try encodeAny(out, alloc, len);
                if (info.child == u8) {
                    try out.appendSlice(alloc, value);
                } else {
                    for (value) |item| try encodeAny(out, alloc, item);
                }
            },
            else => @compileError("snapshot codec: unsupported pointer: " ++ @typeName(T)),
        },
        .array => |info| {
            if (info.child == u8) {
                try out.appendSlice(alloc, &value);
            } else {
                for (value) |item| try encodeAny(out, alloc, item);
            }
        },
        .@"struct" => |info| {
            inline for (info.fields) |field| {
                try encodeAny(out, alloc, @field(value, field.name));
            }
        },
        .@"union" => |info| {
            const tag_info = @typeInfo(info.tag_type orelse
                @compileError("snapshot codec: untagged union: " ++ @typeName(T))).@"enum";
            if (@bitSizeOf(tag_info.tag_type) > 8) @compileError("snapshot codec: union tag too wide: " ++ @typeName(T));
            const active = std.meta.activeTag(value);
            try out.append(alloc, std.math.cast(u8, @intFromEnum(active)) orelse return error.PayloadTooLarge);
            switch (value) {
                inline else => |payload| try encodeAny(out, alloc, payload),
            }
        },
        .void => {},
        else => @compileError("snapshot codec: unsupported type: " ++ @typeName(T)),
    }
}

const ByteCursor = struct {
    bytes: []const u8,
    pos: usize = 0,
    fn take(self: *ByteCursor, count: usize) DecodeError![]const u8 {
        if (count > self.bytes.len - self.pos) return error.InvalidCache;
        const slice = self.bytes[self.pos..][0..count];
        self.pos += count;
        return slice;
    }
    fn takeInt(self: *ByteCursor) DecodeError!u64 {
        const raw = try self.take(8);
        return std.mem.readInt(u64, raw[0..8], .little);
    }
};

fn decodeAny(comptime T: type, alloc: Allocator, cur: *ByteCursor) DecodeError!T {
    switch (@typeInfo(T)) {
        .bool => return switch ((try cur.take(1))[0]) {
            0 => false,
            1 => true,
            else => error.InvalidCache,
        },
        .int => |info| {
            if (info.bits > 64) @compileError("snapshot codec: integer too wide: " ++ @typeName(T));
            const wide = try cur.takeInt();
            if (info.signedness == .signed) {
                const signed: i64 = @bitCast(wide);
                return std.math.cast(T, signed) orelse error.InvalidCache;
            }
            return std.math.cast(T, wide) orelse error.InvalidCache;
        },
        .@"enum" => |info| {
            const tag = (try cur.take(1))[0];
            const raw = std.math.cast(info.tag_type, tag) orelse return error.InvalidCache;
            inline for (@typeInfo(T).@"enum".fields) |field| {
                if (field.value == raw) return @enumFromInt(raw);
            }
            return error.InvalidCache;
        },
        .optional => {
            return switch ((try cur.take(1))[0]) {
                0 => null,
                1 => try decodeAny(std.meta.Child(T), alloc, cur),
                else => error.InvalidCache,
            };
        },
        .pointer => |info| switch (info.size) {
            .slice => {
                const len = try decodeAny(u32, alloc, cur);
                if (info.child == u8) {
                    const bytes = try alloc.alloc(u8, len);
                    errdefer alloc.free(bytes);
                    @memcpy(bytes, try cur.take(len));
                    return bytes;
                }
                const items = try alloc.alloc(info.child, len);
                var initialized: usize = 0;
                errdefer {
                    for (items[0..initialized]) |item| freeAny(alloc, info.child, item);
                    alloc.free(items);
                }
                for (items) |*item| {
                    item.* = try decodeAny(info.child, alloc, cur);
                    initialized += 1;
                }
                return items;
            },
            else => @compileError("snapshot codec: unsupported pointer: " ++ @typeName(T)),
        },
        .array => |info| {
            var value: T = undefined;
            if (info.child == u8) {
                @memcpy(&value, try cur.take(info.len));
            } else {
                for (&value) |*item| item.* = try decodeAny(info.child, alloc, cur);
            }
            return value;
        },
        .@"struct" => |info| {
            var value: T = undefined;
            inline for (info.fields) |field| {
                @field(value, field.name) = try decodeAny(field.type, alloc, cur);
            }
            return value;
        },
        .@"union" => |info| {
            const tag_type = info.tag_type orelse
                @compileError("snapshot codec: untagged union: " ++ @typeName(T));
            const raw = (try cur.take(1))[0];
            _ = tag_type;
            const tag: std.meta.Tag(T) = tagblk: {
                const fields = @typeInfo(T).@"union".fields;
                inline for (fields) |field| {
                    const candidate = @field(std.meta.Tag(T), field.name);
                    if (@as(u64, @intFromEnum(candidate)) == raw) break :tagblk candidate;
                }
                return error.InvalidCache;
            };
            switch (tag) {
                inline else => |field_tag| {
                    const Payload = @TypeOf(@field(@as(T, undefined), @tagName(field_tag)));
                    const payload = try decodeAny(Payload, alloc, cur);
                    return @unionInit(T, @tagName(field_tag), payload);
                },
            }
        },
        .void => return {},
        else => @compileError("snapshot codec: unsupported type: " ++ @typeName(T)),
    }
}

fn freeAny(alloc: Allocator, comptime T: type, value: T) void {
    switch (@typeInfo(T)) {
        .optional => if (value) |inner| freeAny(alloc, std.meta.Child(T), inner),
        .pointer => |info| switch (info.size) {
            .slice => {
                if (info.child != u8) {
                    for (value) |item| freeAny(alloc, info.child, item);
                }
                alloc.free(value);
            },
            else => unreachable,
        },
        .@"struct" => |info| inline for (info.fields) |field| {
            freeAny(alloc, field.type, @field(value, field.name));
        },
        .@"union" => switch (value) {
            inline else => |payload| freeAny(alloc, @TypeOf(payload), payload),
        },
        else => {},
    }
}

pub const FrameMeta = struct {
    file_offset: u64,
    log_offset: u64,
    log_bytes: u32,
    line_crc: u32,
};

fn encodeFramePayload(
    out: *std.ArrayList(u8),
    alloc: Allocator,
    envelope: session_event.ConversationEnvelope,
    log_offset: u64,
    log_bytes: u32,
    line_crc: u32,
) EncodeError!void {
    try encodeAny(out, alloc, log_offset);
    try encodeAny(out, alloc, log_bytes);
    try encodeAny(out, alloc, line_crc);
    try encodeAny(out, alloc, envelope);
}

fn headerBytes(out: *std.ArrayList(u8), alloc: Allocator, session_id: []const u8) EncodeError!void {
    try out.appendSlice(alloc, magic);
    try encodeAny(out, alloc, format_version);
    try encodeAny(out, alloc, session_event.conversation_schema_version);
    const id_len: u32 = std.math.cast(u32, session_id.len) orelse return error.PayloadTooLarge;
    try encodeAny(out, alloc, id_len);
    try out.appendSlice(alloc, session_id);
}

const header_len_min = magic.len + 8 + 8 + 8;

const envelope_seq_offset = 24 + 8;

pub const Writer = struct {
    alloc: Allocator,
    dir: *io_mod.VerifiedDir,
    file: ?std.Io.File,
    len: u64 = 0,
    broken: bool = false,
    pub fn beginReplace(alloc: Allocator, dir: *io_mod.VerifiedDir, session_id: []const u8) !Writer {
        deleteCacheFile(dir);
        var header: std.ArrayList(u8) = .empty;
        defer header.deinit(alloc);
        try headerBytes(&header, alloc, session_id);
        const file = createCacheFile(dir) catch |err| {
            debug_trace.logf("session", "history cache create failed err={s}", .{@errorName(err)});
            return err;
        };
        errdefer file.close(io_mod.getIo());
        try file.writePositionalAll(io_mod.getIo(), header.items, 0);
        return .{ .alloc = alloc, .dir = dir, .file = file, .len = header.items.len };
    }
    pub fn beginAppend(alloc: Allocator, dir: *io_mod.VerifiedDir, prefix_file_bytes: u64) !Writer {
        var file = try openCacheFile(dir, .read_write);
        errdefer file.close(io_mod.getIo());
        try file.setLength(io_mod.getIo(), prefix_file_bytes);
        return .{ .alloc = alloc, .dir = dir, .file = file, .len = prefix_file_bytes };
    }
    pub fn append(
        self: *Writer,
        envelope: session_event.ConversationEnvelope,
        log_offset: u64,
        log_bytes: u32,
        line_crc: u32,
    ) void {
        self.appendFailing(envelope, log_offset, log_bytes, line_crc) catch |err| {
            self.broken = true;
            debug_trace.logf("session", "history cache append failed offset={d} err={s}", .{ log_offset, @errorName(err) });
        };
    }
    fn appendFailing(
        self: *Writer,
        envelope: session_event.ConversationEnvelope,
        log_offset: u64,
        log_bytes: u32,
        line_crc: u32,
    ) !void {
        if (self.broken) return;
        const file = self.file orelse return;
        var payload: std.ArrayList(u8) = .empty;
        defer payload.deinit(self.alloc);
        try encodeFramePayload(&payload, self.alloc, envelope, log_offset, log_bytes, line_crc);
        const payload_len: u32 = std.math.cast(u32, payload.items.len) orelse return error.PayloadTooLarge;
        var head: [8]u8 = undefined;
        std.mem.writeInt(u32, head[0..4], payload_len + 4, .little);
        std.mem.writeInt(u32, head[4..8], std.hash.Crc32.hash(payload.items), .little);
        try file.writePositionalAll(io_mod.getIo(), &head, self.len);
        try file.writePositionalAll(io_mod.getIo(), payload.items, self.len + 8);
        self.len += 8 + payload.items.len;
    }
    pub fn truncateTo(self: *Writer, file_offset: u64) void {
        const file = self.file orelse return;
        if (self.broken) return;
        file.setLength(io_mod.getIo(), file_offset) catch |err| {
            self.broken = true;
            debug_trace.logf("session", "history cache truncate failed err={s}", .{@errorName(err)});
            return;
        };
        self.len = file_offset;
    }
    pub fn finalize(self: *Writer) void {
        const alloc = self.alloc;
        const dir = self.dir;
        const file = self.file orelse {
            self.* = .{ .alloc = alloc, .dir = dir, .file = null };
            return;
        };
        if (self.broken) {
            file.close(io_mod.getIo());
            deleteCacheFile(dir);
        } else {
            file.sync(io_mod.getIo()) catch |err| {
                debug_trace.logf("session", "history cache sync failed err={s}", .{@errorName(err)});
            };
            file.close(io_mod.getIo());
        }
        self.* = .{ .alloc = alloc, .dir = dir, .file = null };
    }
};

pub const Verified = struct {
    file: std.Io.File,
    frames: []FrameMeta,
    covered_log_bytes: u64,
    prefix_file_bytes: u64,
    last_seq: u64,
    pub fn deinit(self: *Verified, alloc: Allocator) void {
        alloc.free(self.frames);
        self.file.close(io_mod.getIo());
        self.* = undefined;
    }
};

pub fn openAndVerify(
    alloc: Allocator,
    dir: *io_mod.VerifiedDir,
    session_id: []const u8,
    log_file: std.Io.File,
    log_len: u64,
) !?Verified {
    var file = openCacheFile(dir, .read_only) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    var keep_file = false;
    defer if (!keep_file) file.close(io_mod.getIo());
    var frames: std.ArrayList(FrameMeta) = .empty;
    defer frames.deinit(alloc);
    var header: [header_len_min]u8 = undefined;
    const header_read = file.readPositionalAll(io_mod.getIo(), &header, 0) catch return null;
    if (header_read != header.len) return null;
    if (!std.mem.eql(u8, header[0..magic.len], magic)) return null;
    if (std.mem.readInt(u64, header[magic.len..][0..8], .little) != format_version) return null;
    if (std.mem.readInt(u64, header[magic.len + 8 ..][0..8], .little) != session_event.conversation_schema_version) return null;
    const id_len_wide = std.mem.readInt(u64, header[magic.len + 16 ..][0..8], .little);
    const id_len = std.math.cast(u32, id_len_wide) orelse return null;
    if (id_len != session_id.len) return null;
    const id_buf = alloc.alloc(u8, id_len) catch return error.OutOfMemory;
    defer alloc.free(id_buf);
    const id_read = file.readPositionalAll(io_mod.getIo(), id_buf, header_len_min) catch return null;
    if (id_read != id_len) return null;
    if (!std.mem.eql(u8, id_buf, session_id)) return null;
    var file_offset: u64 = header_len_min + @as(u64, id_len);
    var expected_seq: u64 = 1;
    var covered_log_bytes: u64 = 0;
    var tail_crc: u32 = 0;
    while (frames.items.len < max_frames) {
        var head: [8]u8 = undefined;
        const head_read = file.readPositionalAll(io_mod.getIo(), &head, file_offset) catch |err| return err;
        if (head_read != head.len) break;
        const frame_len = std.mem.readInt(u32, head[0..4], .little);
        if (frame_len < 4 or frame_len > max_frame_bytes) break;
        const want_crc = std.mem.readInt(u32, head[4..8], .little);
        const payload = alloc.alloc(u8, frame_len - 4) catch return error.OutOfMemory;
        defer alloc.free(payload);
        const read = file.readPositionalAll(io_mod.getIo(), payload, file_offset + 8) catch |err| return err;
        if (read != payload.len) break;
        if (std.hash.Crc32.hash(payload) != want_crc) break;
        if (payload.len < envelope_seq_offset + 8) break;
        const log_offset = std.mem.readInt(u64, payload[0..8], .little);
        const log_bytes_wide = std.mem.readInt(u64, payload[8..16], .little);
        const line_crc_wide = std.mem.readInt(u64, payload[16..24], .little);
        const log_bytes = std.math.cast(u32, log_bytes_wide) orelse break;
        const line_crc = std.math.cast(u32, line_crc_wide) orelse break;
        const seq = std.mem.readInt(u64, payload[envelope_seq_offset..][0..8], .little);
        if (seq != expected_seq) break;
        if (log_offset != covered_log_bytes) break;
        try frames.append(alloc, .{
            .file_offset = file_offset,
            .log_offset = log_offset,
            .log_bytes = log_bytes,
            .line_crc = line_crc,
        });
        covered_log_bytes += log_bytes;
        tail_crc = line_crc;
        expected_seq += 1;
        file_offset += 8 + payload.len;
    }
    if (frames.items.len == 0) return null;
    if (covered_log_bytes > log_len) return null;
    const tail = frames.items[frames.items.len - 1];
    const tail_bytes = alloc.alloc(u8, tail.log_bytes) catch return error.OutOfMemory;
    defer alloc.free(tail_bytes);
    const tail_read = log_file.readPositionalAll(io_mod.getIo(), tail_bytes, tail.log_offset) catch return null;
    if (tail_read != tail_bytes.len) return null;
    if (std.hash.Crc32.hash(tail_bytes) != tail_crc) return null;
    const owned = try frames.toOwnedSlice(alloc);
    keep_file = true;
    return .{
        .file = file,
        .frames = owned,
        .covered_log_bytes = covered_log_bytes,
        .prefix_file_bytes = file_offset,
        .last_seq = expected_seq - 1,
    };
}

pub const Cursor = struct {
    file: std.Io.File,
    frames: []const FrameMeta,
    index: usize = 0,
    pub fn reset(self: *Cursor) void {
        self.index = 0;
    }
    pub fn seekLogOffset(self: *Cursor, log_offset: u64) DecodeError!void {
        var lo: usize = 0;
        var hi: usize = self.frames.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.frames[mid].log_offset < log_offset) lo = mid + 1 else hi = mid;
        }
        if (lo >= self.frames.len or self.frames[lo].log_offset != log_offset) return error.InvalidCache;
        self.index = lo;
    }
    pub fn next(self: *Cursor, arena: Allocator) DecodeError!?session_event.ConversationEnvelope {
        if (self.index >= self.frames.len) return null;
        const meta = self.frames[self.index];
        var head: [8]u8 = undefined;
        _ = self.file.readPositionalAll(io_mod.getIo(), &head, meta.file_offset) catch return error.InvalidCache;
        const frame_len = std.mem.readInt(u32, head[0..4], .little);
        if (frame_len < 4 or frame_len > max_frame_bytes) return error.InvalidCache;
        const payload = arena.alloc(u8, frame_len - 4) catch return error.OutOfMemory;
        const read = self.file.readPositionalAll(io_mod.getIo(), payload, meta.file_offset + 8) catch return error.InvalidCache;
        if (read != payload.len) return error.InvalidCache;
        var cursor = ByteCursor{ .bytes = payload };
        _ = cursor.takeInt() catch return error.InvalidCache;
        _ = cursor.takeInt() catch return error.InvalidCache;
        _ = cursor.takeInt() catch return error.InvalidCache;
        const envelope = try decodeAny(session_event.ConversationEnvelope, arena, &cursor);
        if (cursor.pos != cursor.bytes.len) return error.InvalidCache;
        self.index += 1;
        return envelope;
    }
};

fn openCacheFile(dir: *io_mod.VerifiedDir, mode: std.Io.Dir.OpenFileOptions.Mode) !std.Io.File {
    var file = try dir.dir.openFile(io_mod.getIo(), file_name, .{
        .mode = mode,
        .allow_directory = false,
        .follow_symlinks = false,
        .resolve_beneath = true,
    });
    errdefer file.close(io_mod.getIo());
    io_mod.adoptNoFollowOpen(&file);
    const stat = try file.stat(io_mod.getIo());
    if (stat.kind != .file or stat.nlink != 1) return error.HistoryCacheUnsafe;
    if (mode == .read_write and platform.modeFromStat(stat) & 0o777 != 0o600)
        return error.HistoryCachePermissionsUnsupported;
    return file;
}

fn createCacheFile(dir: *io_mod.VerifiedDir) !std.Io.File {
    var file = try dir.dir.createFile(io_mod.getIo(), file_name, .{
        .read = true,
        .truncate = true,
        .exclusive = false,
        .permissions = private_file_permissions,
        .resolve_beneath = true,
    });
    errdefer file.close(io_mod.getIo());
    file.setPermissions(io_mod.getIo(), private_file_permissions) catch return error.HistoryCachePermissionsUnsupported;
    const stat = try file.stat(io_mod.getIo());
    if (stat.kind != .file or stat.nlink != 1) return error.HistoryCacheUnsafe;
    if (platform.modeFromStat(stat) & 0o777 != 0o600) return error.HistoryCachePermissionsUnsupported;
    return file;
}

fn deleteCacheFile(dir: *io_mod.VerifiedDir) void {
    dir.dir.deleteFile(io_mod.getIo(), file_name) catch |err| switch (err) {
        error.FileNotFound => {},
        else => debug_trace.logf("session", "history cache delete failed err={s}", .{@errorName(err)}),
    };
}

pub fn deleteForRebuild(dir: *io_mod.VerifiedDir) void {
    deleteCacheFile(dir);
}

fn sampleEnvelope(seq: u64) session_event.ConversationEnvelope {
    return .{
        .seq = seq,
        .timestamp_ms = 1726000000000,
        .event = .{ .steering = .{ .text = "keep going" } },
    };
}

fn encodeDecodeRoundtrip(alloc: Allocator, envelope: session_event.ConversationEnvelope) !void {
    var payload: std.ArrayList(u8) = .empty;
    defer payload.deinit(alloc);
    try encodeFramePayload(&payload, alloc, envelope, 42, 128, 0xdeadbeef);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    var cursor = ByteCursor{ .bytes = payload.items };
    try std.testing.expectEqual(@as(u64, 42), try cursor.takeInt());
    try std.testing.expectEqual(@as(u64, 128), try cursor.takeInt());
    try std.testing.expectEqual(@as(u64, 0xdeadbeef), try cursor.takeInt());
    const decoded = try decodeAny(session_event.ConversationEnvelope, arena.allocator(), &cursor);
    try std.testing.expectEqual(payload.items.len, cursor.pos);
    var again: std.ArrayList(u8) = .empty;
    defer again.deinit(alloc);
    try encodeFramePayload(&again, alloc, decoded, 42, 128, 0xdeadbeef);
    try std.testing.expectEqualSlices(u8, payload.items, again.items);
}
