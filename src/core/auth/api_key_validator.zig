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

pub const Result = enum {
    accepted,
    refused,
    unavailable,
};

pub const ValidateFn = *const fn (?*anyopaque, Allocator, []const u8) Result;

pub const Provider = struct {
    context: ?*anyopaque = null,
    validate_fn: ValidateFn,
    pub fn validate(self: Provider, alloc: Allocator, api_key: []const u8) Result {
        return self.validate_fn(self.context, alloc, api_key);
    }
};

fn validateUnavailable(_: ?*anyopaque, _: Allocator, _: []const u8) Result {
    return .unavailable;
}

pub const unavailable_provider = Provider{
    .validate_fn = validateUnavailable,
};
