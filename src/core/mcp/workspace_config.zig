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
const io_mod = @import("../shared/io.zig");
const mcp_contract = @import("mcp_contract.zig");
const project_config = @import("project_config.zig");

const max_config_bytes: usize = 1024 * 1024;

pub fn load(
    alloc: std.mem.Allocator,
    workspace_root: []const u8,
    scope: mcp_contract.ConfigScope,
    choices: project_config.ProjectMcpChoices,
) !project_config.WorkspaceParseResult {
    var dir = std.Io.Dir.openDirAbsolute(io_mod.getIo(), workspace_root, .{}) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return .{},
        else => return err,
    };
    defer dir.close(io_mod.getIo());
    var file = io_mod.openExistingRegularFile(dir, ".mcp.json", .read_only) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return invalidResult(alloc),
    };
    defer file.close(io_mod.getIo());
    const stat = try file.stat(io_mod.getIo());
    if (stat.size > max_config_bytes) return invalidResult(alloc);
    const bytes = io_mod.readFileToEnd(alloc, &file, max_config_bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return invalidResult(alloc),
    };
    defer alloc.free(bytes);
    var result = try project_config.parseWorkspaceJson(
        alloc,
        bytes,
        scope,
        choices,
    );
    errdefer result.deinit(alloc);
    const has_approved = for (result.configs.items) |config| {
        if (config.workspace_admission == .approved) break true;
    } else false;
    if (!has_approved) return result;
    var environment = io_mod.cloneEnvironMap(alloc) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => std.process.Environ.Map.init(alloc),
    };
    defer environment.deinit();
    try project_config.expandApprovedWorkspaceConfigs(
        alloc,
        &result,
        &environment,
    );
    return result;
}

fn invalidResult(alloc: std.mem.Allocator) !project_config.WorkspaceParseResult {
    var result: project_config.WorkspaceParseResult = .{};
    errdefer result.deinit(alloc);
    try result.diagnostics.append(alloc, .{ .cause = .invalid_entry });
    return result;
}
