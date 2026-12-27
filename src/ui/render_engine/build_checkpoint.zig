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

const work_quota: usize = 4096;

pub const BuildCheckpoint = struct {
    context: *anyopaque,
    input_pending: *const fn (context: *anyopaque) bool,
    remaining: usize = work_quota,
    pub fn init(
        context: *anyopaque,
        input_pending: *const fn (context: *anyopaque) bool,
    ) BuildCheckpoint {
        return .{ .context = context, .input_pending = input_pending };
    }
    fn tick(self: *BuildCheckpoint) error{InputPending}!void {
        try self.consume(1);
    }
    fn consume(self: *BuildCheckpoint, units: usize) error{InputPending}!void {
        if (units < self.remaining) {
            self.remaining -= units;
            return;
        }
        const overflow = units - self.remaining;
        const used_in_next_quota = overflow % work_quota;
        self.remaining = if (used_in_next_quota == 0)
            work_quota
        else
            work_quota - used_in_next_quota;
        try self.poll();
    }
    fn poll(self: *BuildCheckpoint) error{InputPending}!void {
        if (self.input_pending(self.context)) return error.InputPending;
    }
};

pub fn tick(checkpoint: ?*BuildCheckpoint) !void {
    if (checkpoint) |active| try active.tick();
}

pub fn consume(checkpoint: ?*BuildCheckpoint, units: usize) !void {
    if (checkpoint) |active| try active.consume(units);
}

pub fn poll(checkpoint: ?*BuildCheckpoint) !void {
    if (checkpoint) |active| try active.poll();
}
