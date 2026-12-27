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

const Allocator = std.mem.Allocator;

pub const Id = u32;

pub const TakeError = Allocator.Error || error{ AttachmentUnavailable, AttachmentTooLarge };
pub const PutError = Allocator.Error || error{AttachmentStoreFull};

pub const Store = struct {
    context: ?*anyopaque = null,
    take_fn: *const fn (?*anyopaque, Allocator, Id, usize) TakeError![]u8,
    put_fn: *const fn (?*anyopaque, []const u8) PutError!Id,
    pub fn take(self: Store, alloc: Allocator, id: Id, max_bytes: usize) TakeError![]u8 {
        return self.take_fn(self.context, alloc, id, max_bytes);
    }
    pub fn put(self: Store, bytes: []const u8) PutError!Id {
        return self.put_fn(self.context, bytes);
    }
};

pub fn idFromJson(value: std.json.Value) ?Id {
    if (value != .integer) return null;
    const id = std.math.cast(Id, value.integer) orelse return null;
    return if (id == 0) null else id;
}
