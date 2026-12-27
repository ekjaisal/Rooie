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

pub fn free(alloc: std.mem.Allocator, memory: anytype) void {
    const info = @typeInfo(@TypeOf(memory)).pointer;
    comptime std.debug.assert(info.size == .slice);
    const bytes: []u8 = @ptrCast(@constCast(std.mem.absorbSentinel(memory)));
    freeErased(
        alloc,
        bytes.ptr,
        bytes.len,
        .fromByteUnits(info.alignment orelse @alignOf(info.child)),
        @returnAddress(),
    );
}

pub fn deinitList(alloc: std.mem.Allocator, list: anytype) void {
    free(alloc, list.allocatedSlice());
    list.* = undefined;
}

pub noinline fn deinit_arena(arena: std.heap.ArenaAllocator) void {
    arena.deinit();
}

noinline fn freeErased(
    alloc: std.mem.Allocator,
    ptr: [*]u8,
    len: usize,
    alignment: std.mem.Alignment,
    ret_addr: usize,
) void {
    if (len == 0) return;
    const bytes = ptr[0..len];
    @memset(bytes, undefined);
    alloc.rawFree(bytes, alignment, ret_addr);
}
