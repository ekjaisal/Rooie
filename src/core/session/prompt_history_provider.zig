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
const prompt_history_store = @import("prompt_history_store.zig");

const Allocator = std.mem.Allocator;

pub const AppendOutcome = prompt_history_store.AppendOutcome;
pub const LoadedEntry = prompt_history_store.LoadedPromptHistoryEntry;

pub const Provider = struct {
    ctx: ?*anyopaque = null,
    load_recent_fn: *const fn (
        ctx: ?*anyopaque,
        alloc: Allocator,
        workspace_root: []const u8,
        limit: usize,
    ) anyerror![]LoadedEntry,
    append_fn: *const fn (
        ctx: ?*anyopaque,
        alloc: Allocator,
        timestamp_ms: i64,
        workspace_root: []const u8,
        text: []const u8,
    ) anyerror!AppendOutcome,
    clear_workspace_fn: *const fn (
        ctx: ?*anyopaque,
        alloc: Allocator,
        workspace_root: []const u8,
    ) anyerror!void,
    display_name: ?[]const u8 = null,
    pub fn loadRecent(
        self: Provider,
        alloc: Allocator,
        workspace_root: []const u8,
        limit: usize,
    ) ![]LoadedEntry {
        return self.load_recent_fn(self.ctx, alloc, workspace_root, limit);
    }
    pub fn append(
        self: Provider,
        alloc: Allocator,
        timestamp_ms: i64,
        workspace_root: []const u8,
        text: []const u8,
    ) !AppendOutcome {
        return self.append_fn(self.ctx, alloc, timestamp_ms, workspace_root, text);
    }
    pub fn clearWorkspace(
        self: Provider,
        alloc: Allocator,
        workspace_root: []const u8,
    ) !void {
        return self.clear_workspace_fn(self.ctx, alloc, workspace_root);
    }
};
