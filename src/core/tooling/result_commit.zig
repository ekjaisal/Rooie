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

pub const Token = struct {
    context: *anyopaque,
    identity: u64,
    commit_fn: *const fn (*anyopaque, u64) anyerror!void,
    cancel_fn: *const fn (*anyopaque, u64) void,
    pub fn commit(self: Token) !void {
        return self.commit_fn(self.context, self.identity);
    }
    pub fn cancel(self: Token) void {
        self.cancel_fn(self.context, self.identity);
    }
};
