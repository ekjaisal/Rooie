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

comptime {
    if (builtin.output_mode == .Exe and builtin.os.tag == .linux) {
        @export(&memset, .{ .name = "memset", .linkage = .strong });
    }
}

fn memset(dest: ?[*]u8, c: c_int, len: usize) callconv(.c) ?[*]u8 {
    @setRuntimeSafety(false);
    if (len != 0) fill(dest.?, @truncate(@as(c_uint, @bitCast(c))), len);
    return dest;
}

const Chunk = @Vector(32, u8);

fn fill(dest: [*]u8, byte: u8, len: usize) void {
    @setRuntimeSafety(false);
    if (len < @sizeOf(Chunk)) {
        for (0..len) |i| {
            const slot: *volatile u8 = &dest[i];
            slot.* = byte;
        }
        return;
    }
    const chunk: Chunk = @splat(byte);
    var offset: usize = 0;
    while (len - offset > @sizeOf(Chunk)) : (offset += @sizeOf(Chunk)) {
        const slot: *align(1) volatile Chunk = @ptrCast(dest + offset);
        slot.* = chunk;
    }
    const last: *align(1) volatile Chunk = @ptrCast(dest + (len - @sizeOf(Chunk)));
    last.* = chunk;
}
