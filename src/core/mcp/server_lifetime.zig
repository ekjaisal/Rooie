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
const atomic_value = @import("atomic_value.zig");

var next_identity: atomic_value.Value(u64) = .init(1);

pub fn allocateIdentity() u64 {
    const identity = next_identity.fetchAdd(1, .monotonic);
    std.debug.assert(identity != 0);
    return identity;
}

pub const Lifetime = struct {
    mutex: std.Io.Mutex = .init,
    settled: std.Io.Condition = .init,
    users: usize = 0,
    retiring: std.atomic.Value(bool) = .init(false),
    pub fn acquire(self: *Lifetime, io: std.Io) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.retiring.load(.acquire)) return false;
        self.users += 1;
        return true;
    }
    pub fn release(self: *Lifetime, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        std.debug.assert(self.users > 0);
        self.users -= 1;
        if (self.users == 0) self.settled.broadcast(io);
    }
    pub fn retire(self: *Lifetime) void {
        self.retiring.store(true, .release);
    }
    pub fn reactivate(self: *Lifetime, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        std.debug.assert(self.users == 0);
        self.retiring.store(false, .release);
    }
    pub fn wait(self: *Lifetime, io: std.Io) void {
        std.debug.assert(self.retiring.load(.acquire));
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        while (self.users > 0) self.settled.waitUncancelable(io, &self.mutex);
    }
};
