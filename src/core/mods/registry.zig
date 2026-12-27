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

pub fn ToolRegistry(comptime Tool: type) type {
    return struct {
        const Self = @This();
        tools: []const Tool = &.{},
        pub fn lookup(self: Self, name: []const u8) ?*const Tool {
            for (self.tools) |*tool| {
                if (std.mem.eql(u8, tool.name, name)) return tool;
            }
            return null;
        }
    };
}

pub fn CommandRegistry(comptime Command: type) type {
    return struct {
        const Self = @This();
        pub const Match = struct {
            command: *const Command,
            token: []const u8,
        };
        commands: []const Command = &.{},
        pub fn lookup(self: Self, command: []const u8) ?*const Command {
            const matched = self.matchExact(command) orelse return null;
            return matched.command;
        }
        pub fn matchExact(self: Self, command: []const u8) ?Match {
            for (self.commands) |*entry| {
                if (matchesCommandToken(command, entry.command)) return .{ .command = entry, .token = entry.command };
                for (entry.aliases) |alias| {
                    if (matchesCommandToken(command, alias)) return .{ .command = entry, .token = alias };
                }
            }
            return null;
        }
        pub fn matchEntryPrefix(self: Self, command: []const u8, entry: *const Command) ?[]const u8 {
            for (self.commands) |*candidate| {
                if (candidate != entry) continue;
                if (startsWithCommandPrefix(command, candidate.command)) return candidate.command;
                for (candidate.aliases) |alias| {
                    if (startsWithCommandPrefix(command, alias)) return alias;
                }
                return null;
            }
            return null;
        }
        fn matchesCommandToken(input: []const u8, command: []const u8) bool {
            if (std.mem.eql(u8, input, command)) return true;
            if (input.len == 0) return false;
            const last = input[input.len - 1];
            if (last != ' ' and last != '\t') return false;
            const trimmed = std.mem.trimEnd(u8, input, " \t");
            return std.mem.eql(u8, trimmed, command);
        }
        fn startsWithCommandPrefix(input: []const u8, command: []const u8) bool {
            if (!std.mem.startsWith(u8, input, command)) return false;
            return input.len == command.len or input[command.len] == ' ' or input[command.len] == '\t';
        }
    };
}
