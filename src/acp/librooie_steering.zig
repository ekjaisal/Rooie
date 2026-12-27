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
const debug_trace = @import("../core/shared/debug_trace.zig");
const io_mod = @import("../core/shared/io.zig");
const jsonrpc = @import("jsonrpc.zig");

const Allocator = std.mem.Allocator;
const RequestId = jsonrpc.RequestId;

pub const max_message_bytes: usize = 64 * 1024;
pub const max_messages: usize = 64;
pub const max_queued_bytes: usize = 1024 * 1024;

pub const EnqueueError = Allocator.Error || error{
    EmptySteeringMessage,
    SteeringMessageTooLarge,
    SteeringQueueFull,
    SteeringNotActive,
};

const Entry = struct {
    text: []u8,
    request_id: ?RequestId = null,
};

pub const Drained = struct {
    texts: [][]u8,
    request_ids: []?RequestId,
};

pub const Finished = struct {
    absorbed: []RequestId,
    dropped: []RequestId,
    pub fn deinit(self: Finished, alloc: Allocator) void {
        freeRequestIds(alloc, self.absorbed);
        freeRequestIds(alloc, self.dropped);
    }
};

pub const Runtime = struct {
    mutex: std.Io.Mutex = .init,
    messages: std.ArrayListUnmanaged(Entry) = .empty,
    absorbed: std.ArrayListUnmanaged(RequestId) = .empty,
    queued_bytes: usize = 0,
    accepting: bool = false,
    pub fn open(self: *Runtime, alloc: Allocator) void {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        self.clearLocked(alloc, "new_turn");
        self.accepting = true;
    }
    pub fn enqueue(self: *Runtime, alloc: Allocator, text: []const u8) EnqueueError!void {
        return self.enqueueRequest(alloc, text, null);
    }
    pub fn enqueueRequest(
        self: *Runtime,
        alloc: Allocator,
        text: []const u8,
        request_id: ?RequestId,
    ) EnqueueError!void {
        if (text.len == 0) return error.EmptySteeringMessage;
        if (text.len > max_message_bytes) return error.SteeringMessageTooLarge;
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (!self.accepting) return error.SteeringNotActive;
        if (self.messages.items.len >= max_messages or
            self.queued_bytes > max_queued_bytes - text.len)
        {
            return error.SteeringQueueFull;
        }
        try self.messages.ensureUnusedCapacity(alloc, 1);
        try self.absorbed.ensureTotalCapacity(alloc, self.absorbed.items.len + self.messages.items.len + 1);
        const owned = try alloc.dupe(u8, text);
        errdefer alloc.free(owned);
        const owned_id = if (request_id) |id| try dupeRequestId(alloc, id) else null;
        self.messages.appendAssumeCapacity(.{ .text = owned, .request_id = owned_id });
        self.queued_bytes += owned.len;
    }
    pub fn takeAll(
        self: *Runtime,
        backing: Allocator,
        result_alloc: Allocator,
        close_if_empty: bool,
    ) Allocator.Error!Drained {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (self.messages.items.len == 0) {
            if (close_if_empty) self.accepting = false;
            return .{ .texts = &.{}, .request_ids = &.{} };
        }
        const count = self.messages.items.len;
        const texts = try result_alloc.alloc([]u8, count);
        errdefer result_alloc.free(texts);
        const request_ids = try result_alloc.alloc(?RequestId, count);
        errdefer result_alloc.free(request_ids);
        var copied: usize = 0;
        errdefer for (0..copied) |index| {
            result_alloc.free(texts[index]);
            if (request_ids[index]) |id| freeRequestId(result_alloc, id);
        };
        for (self.messages.items, 0..) |entry, index| {
            texts[index] = try result_alloc.dupe(u8, entry.text);
            request_ids[index] = null;
            if (entry.request_id) |id| {
                request_ids[index] = dupeRequestId(result_alloc, id) catch |err| {
                    result_alloc.free(texts[index]);
                    return err;
                };
            }
            copied += 1;
        }
        for (self.messages.items) |entry| {
            backing.free(entry.text);
            if (entry.request_id) |id| self.absorbed.appendAssumeCapacity(id);
        }
        self.messages.clearRetainingCapacity();
        self.queued_bytes = 0;
        return .{ .texts = texts, .request_ids = request_ids };
    }
    pub fn finishTurn(
        self: *Runtime,
        backing: Allocator,
        result_alloc: Allocator,
        reason: []const u8,
    ) Allocator.Error!Finished {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        self.accepting = false;
        var dropped_count: usize = 0;
        for (self.messages.items) |entry| {
            if (entry.request_id != null) dropped_count += 1;
        }
        const absorbed = try result_alloc.alloc(RequestId, self.absorbed.items.len);
        errdefer result_alloc.free(absorbed);
        const dropped = try result_alloc.alloc(RequestId, dropped_count);
        errdefer result_alloc.free(dropped);
        var copied_absorbed: usize = 0;
        errdefer freeRequestIdItems(result_alloc, absorbed[0..copied_absorbed]);
        for (self.absorbed.items, 0..) |id, index| {
            absorbed[index] = try dupeRequestId(result_alloc, id);
            copied_absorbed += 1;
        }
        var copied_dropped: usize = 0;
        errdefer freeRequestIdItems(result_alloc, dropped[0..copied_dropped]);
        for (self.messages.items) |entry| {
            const id = entry.request_id orelse continue;
            dropped[copied_dropped] = try dupeRequestId(result_alloc, id);
            copied_dropped += 1;
        }
        self.clearLocked(backing, reason);
        return .{ .absorbed = absorbed, .dropped = dropped };
    }
    pub fn close(self: *Runtime, alloc: Allocator, reason: []const u8) void {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        self.accepting = false;
        self.clearLocked(alloc, reason);
    }
    pub fn clear(self: *Runtime, alloc: Allocator, reason: []const u8) void {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        self.clearLocked(alloc, reason);
    }
    fn clearLocked(self: *Runtime, alloc: Allocator, reason: []const u8) void {
        if (self.messages.items.len > 0) {
            debug_trace.logf(
                "acp",
                "dropped steering messages={d} bytes={d} reason={s}",
                .{ self.messages.items.len, self.queued_bytes, reason },
            );
        }
        for (self.messages.items) |entry| {
            alloc.free(entry.text);
            if (entry.request_id) |id| freeRequestId(alloc, id);
        }
        self.messages.clearRetainingCapacity();
        freeRequestIdItems(alloc, self.absorbed.items);
        self.absorbed.clearRetainingCapacity();
        self.queued_bytes = 0;
    }
    pub fn deinit(self: *Runtime, alloc: Allocator) void {
        self.close(alloc, "runtime_deinit");
        self.messages.deinit(alloc);
        self.absorbed.deinit(alloc);
        self.* = .{};
    }
};

pub fn freeDrained(alloc: Allocator, drained: Drained) void {
    for (drained.texts) |text| alloc.free(text);
    if (drained.texts.len > 0) alloc.free(drained.texts);
    for (drained.request_ids) |maybe_id| if (maybe_id) |id| freeRequestId(alloc, id);
    if (drained.request_ids.len > 0) alloc.free(drained.request_ids);
}

fn dupeRequestId(alloc: Allocator, id: RequestId) Allocator.Error!RequestId {
    return switch (id) {
        .integer => |value| .{ .integer = value },
        .string => |value| .{ .string = try alloc.dupe(u8, value) },
        .null => .null,
    };
}

fn freeRequestId(alloc: Allocator, id: RequestId) void {
    switch (id) {
        .string => |value| alloc.free(value),
        .integer, .null => {},
    }
}

fn freeRequestIdItems(alloc: Allocator, ids: []const RequestId) void {
    for (ids) |id| freeRequestId(alloc, id);
}

fn freeRequestIds(alloc: Allocator, ids: []RequestId) void {
    freeRequestIdItems(alloc, ids);
    alloc.free(ids);
}
