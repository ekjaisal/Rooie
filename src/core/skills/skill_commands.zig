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

pub const InstallResult = struct {
    installed: std.ArrayList([]u8),
    pub fn deinit(self: *InstallResult, alloc: Allocator) void {
        for (self.installed.items) |name| alloc.free(name);
        self.installed.deinit(alloc);
    }
};

pub const SkillInfo = struct {
    path: []const u8,
    source_label: []const u8,
    managed_install: bool,
};

pub const FindSkillFn = *const fn (ctx: *anyopaque, name: []const u8) ?SkillInfo;

pub const CommandRequest = struct {
    skills_dir: []const u8,
    find_ctx: *anyopaque,
    find_skill: FindSkillFn,
};

pub const InstallCommand = struct {
    source: []const u8,
    filter: ?[]const u8,
};

pub const Command = union(enum) {
    list,
    show: []const u8,
    install: InstallCommand,
    create: []const u8,
    remove: []const u8,
    path,
    usage,
};

pub const Notice = struct {
    text: []u8,
    reload: bool = false,
};

pub const CommandResult = union(enum) {
    open_menu,
    focus_menu: []u8,
    notice: Notice,
    installed: InstallResult,
    pub fn deinit(self: *CommandResult, alloc: Allocator) void {
        switch (self.*) {
            .open_menu => {},
            .focus_menu => |name| alloc.free(name),
            .notice => |notice| alloc.free(notice.text),
            .installed => |*result| result.deinit(alloc),
        }
        self.* = undefined;
    }
};

pub const ParseCommandFn = *const fn (rest: []const u8) Command;
pub const ExecuteCommandFn = *const fn (
    alloc: Allocator,
    command: Command,
    request: CommandRequest,
) anyerror!CommandResult;

pub const Provider = struct {
    parse_command_fn: ParseCommandFn,
    execute_command_fn: ExecuteCommandFn,
    pub fn parseCommand(self: Provider, rest: []const u8) Command {
        return self.parse_command_fn(rest);
    }
    pub fn executeCommand(
        self: Provider,
        alloc: Allocator,
        command: Command,
        request: CommandRequest,
    ) !CommandResult {
        return self.execute_command_fn(alloc, command, request);
    }
};
