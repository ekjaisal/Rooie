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
const mcp_contract = @import("mcp_contract.zig");
const streamable_http = @import("streamable_http.zig");

const Allocator = std.mem.Allocator;

pub const Request = struct {
    server_id: []const u8,
    frame: []const u8,
    control: streamable_http.Control,
    precommit: ?*mcp_contract.TransportPrecommit = null,
    max_response_bytes: usize,
};

pub const Carrier = struct {
    context: *anyopaque,
    exchange_fn: *const fn (context: *anyopaque, alloc: Allocator, request: Request) anyerror![]u8,
    pub fn exchange(self: Carrier, alloc: Allocator, request: Request) ![]u8 {
        return self.exchange_fn(self.context, alloc, request);
    }
};

pub fn placeholderUrl(alloc: Allocator, server_id: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc, "acp:{s}", .{server_id});
}
