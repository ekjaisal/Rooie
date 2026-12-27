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

pub const ContentHash = types.ContentHash;

pub const Record = struct {
    mtime_ns: i128,
    content_hash: ContentHash,
    model_view_covers_full_file: bool,
    snapshot_covers_full_file: bool,
};

pub const ReadTracker = struct {
    alloc: Allocator,
    entries: std.StringHashMap(Record),
    pub fn init(alloc: Allocator) ReadTracker {
        return .{
            .alloc = alloc,
            .entries = std.StringHashMap(Record).init(alloc),
        };
    }
    pub fn record(self: *ReadTracker, path: []const u8, value: Record) Allocator.Error!void {
        const owned_path = try self.alloc.dupe(u8, path);
        errdefer self.alloc.free(owned_path);
        const entry = try self.entries.getOrPut(owned_path);
        if (entry.found_existing) {
            self.alloc.free(owned_path);
        }
        entry.value_ptr.* = value;
    }
    pub fn lookup(self: *const ReadTracker, path: []const u8) ?Record {
        return self.entries.get(path);
    }
    pub fn deinit(self: *ReadTracker) void {
        var keys = self.entries.keyIterator();
        while (keys.next()) |key| self.alloc.free(key.*);
        self.entries.deinit();
        self.* = undefined;
    }
};

pub fn contentHash(bytes: []const u8) ContentHash {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(bytes);
    return hasher.finalResult();
}
