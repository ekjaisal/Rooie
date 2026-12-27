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
const profile_usage_runtime = @import("../session/profile_usage_runtime.zig");
const usage_recovery = @import("../session/usage_recovery.zig");
const usage_report = @import("../session/usage_report.zig");

const Allocator = std.mem.Allocator;

pub fn collect(
    alloc: Allocator,
    home_path: []const u8,
    scope: usage_report.Scope,
    snapshot_time_ms: i64,
) !usage_report.Snapshot {
    var runtime: profile_usage_runtime.Runtime = .{};
    defer runtime.deinit(alloc);
    const outcome = try runtime.initialize(alloc, home_path);
    if (outcome != .available) {
        return runtime.lastError() orelse error.ProfileUsageUnavailable;
    }
    var recovery = try usage_recovery.collectFromHomeConservative(
        alloc,
        home_path,
    );
    defer recovery.deinit(alloc);
    return runtime.snapshot(alloc, scope, snapshot_time_ms, .{
        .facts = recovery.facts,
        .incidents = recovery.incidents,
        .pending = recovery.pending,
        .unknown_pending = recovery.unknown_pending,
    });
}
