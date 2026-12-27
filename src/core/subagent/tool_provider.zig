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
const model_contract = @import("model_contract.zig");

const Allocator = std.mem.Allocator;

pub const Status = enum {
    success,
    failure,
};

pub const Result = struct {
    status: Status,
    body: []u8,
};

pub const ExecuteError = Allocator.Error || error{Cancelled};

pub const ExecuteFn = *const fn (
    ?*anyopaque,
    Allocator,
    *model_contract.Request,
    []const u8,
) ExecuteError!Result;

pub const Provider = struct {
    context: ?*anyopaque = null,
    execute_fn: ExecuteFn,
    pub fn execute(
        self: Provider,
        alloc: Allocator,
        request: *model_contract.Request,
        invocation_id: []const u8,
    ) ExecuteError!Result {
        return self.execute_fn(
            self.context,
            alloc,
            request,
            invocation_id,
        );
    }
};
