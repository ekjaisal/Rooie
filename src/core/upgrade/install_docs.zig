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
const builtin = @import("builtin");
const io_mod = @import("../shared/io.zig");

const Allocator = std.mem.Allocator;

pub const document_names = [_][]const u8{ "LICENSE", "NOTICE" };

pub const Environment = struct {
    local_app_data: ?[]const u8 = null,
    user_profile: ?[]const u8 = null,
    xdg_data_home: ?[]const u8 = null,
    home: ?[]const u8 = null,
};

pub const DirectoryError = error{
    HomeNotSet,
    OutOfMemory,
};

pub const InstallError = error{
    HomeNotSet,
    OutOfMemory,
    MissingDocumentation,
    InstallFailed,
};

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const text = value orelse return null;
    return if (text.len == 0) null else text;
}

fn joinForOs(
    alloc: Allocator,
    os: std.Target.Os.Tag,
    parts: []const []const u8,
) Allocator.Error![]u8 {
    const separator: u8 = if (os == .windows) '\\' else '/';
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    for (parts, 0..) |part, index| {
        if (index > 0) {
            while (out.items.len > 0 and
                (out.items[out.items.len - 1] == '/' or out.items[out.items.len - 1] == '\\'))
            {
                _ = out.pop();
            }
            if (out.items.len == 0 and parts[0].len > 0 and
                (parts[0][0] == '/' or parts[0][0] == '\\'))
            {
                try out.append(alloc, parts[0][0]);
            }
            if (out.items.len > 0 and out.items[out.items.len - 1] != separator) {
                try out.append(alloc, separator);
            }
        }
        try out.appendSlice(alloc, part);
    }
    return try out.toOwnedSlice(alloc);
}

fn resolveDirectory(
    alloc: Allocator,
    os: std.Target.Os.Tag,
    environment: Environment,
) DirectoryError![]u8 {
    return switch (os) {
        .windows => blk: {
            const local_app_data = nonEmpty(environment.local_app_data);
            if (local_app_data) |base| {
                break :blk try joinForOs(alloc, os, &.{ base, "Rooie" });
            }
            const profile = nonEmpty(environment.user_profile) orelse
                nonEmpty(environment.home) orelse return error.HomeNotSet;
            break :blk try joinForOs(alloc, os, &.{ profile, "AppData", "Local", "Rooie" });
        },
        .macos => blk: {
            const home = nonEmpty(environment.home) orelse return error.HomeNotSet;
            break :blk try joinForOs(alloc, os, &.{ home, "Library", "Application Support", "Rooie" });
        },
        else => blk: {
            if (nonEmpty(environment.xdg_data_home)) |base| {
                break :blk try joinForOs(alloc, os, &.{ base, "rooie" });
            }
            const home = nonEmpty(environment.home) orelse return error.HomeNotSet;
            break :blk try joinForOs(alloc, os, &.{ home, ".local", "share", "rooie" });
        },
    };
}

pub fn directoryFromEnvironment(
    alloc: Allocator,
    environment: Environment,
) DirectoryError![]u8 {
    return resolveDirectory(alloc, builtin.os.tag, environment);
}

pub fn installDir(alloc: Allocator) DirectoryError![]u8 {
    return directoryFromEnvironment(alloc, .{
        .local_app_data = io_mod.getenv("LOCALAPPDATA"),
        .user_profile = io_mod.getenv("USERPROFILE"),
        .xdg_data_home = io_mod.getenv("XDG_DATA_HOME"),
        .home = io_mod.getenv("HOME"),
    });
}

pub fn documentPath(
    alloc: Allocator,
    directory: []const u8,
    name: []const u8,
) Allocator.Error![]u8 {
    return joinForOs(alloc, builtin.os.tag, &.{ directory, name });
}

fn isRegularFile(path: []const u8) bool {
    const stat = std.Io.Dir.cwd().statFile(
        io_mod.getIo(),
        path,
        .{ .follow_symlinks = false },
    ) catch return false;
    return stat.kind == .file;
}

pub fn documentationPresent(path: []const u8) bool {
    return isRegularFile(path);
}

pub fn installFromDir(
    alloc: Allocator,
    source_dir: []const u8,
    destination_dir: []const u8,
) InstallError!void {
    for (document_names) |name| {
        const source = documentPath(alloc, source_dir, name) catch return error.OutOfMemory;
        defer alloc.free(source);
        if (!isRegularFile(source)) return error.MissingDocumentation;
    }
    io_mod.makeDirRecursive(destination_dir) catch return error.InstallFailed;
    for (document_names) |name| {
        const source = documentPath(alloc, source_dir, name) catch return error.OutOfMemory;
        defer alloc.free(source);
        const destination = documentPath(alloc, destination_dir, name) catch return error.OutOfMemory;
        defer alloc.free(destination);
        io_mod.copyFileAtomic(alloc, source, destination) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.InstallFailed,
        };
    }
}

pub fn installFromRelease(
    alloc: Allocator,
    source_dir: []const u8,
) InstallError![]u8 {
    const destination = installDir(alloc) catch |err| return switch (err) {
        error.HomeNotSet => error.HomeNotSet,
        error.OutOfMemory => error.OutOfMemory,
    };
    errdefer alloc.free(destination);
    try installFromDir(alloc, source_dir, destination);
    return destination;
}

test "documentation directory matches platform installers" {
    const alloc = std.testing.allocator;
    const windows_local = try resolveDirectory(alloc, .windows, .{
        .local_app_data = "C:\\Users\\Test\\AppData\\Local",
        .user_profile = "C:\\Users\\Test",
    });
    defer alloc.free(windows_local);
    try std.testing.expectEqualStrings(
        "C:\\Users\\Test\\AppData\\Local\\Rooie",
        windows_local,
    );
    const windows_fallback = try resolveDirectory(alloc, .windows, .{
        .user_profile = "C:\\Users\\Test",
    });
    defer alloc.free(windows_fallback);
    try std.testing.expectEqualStrings(
        "C:\\Users\\Test\\AppData\\Local\\Rooie",
        windows_fallback,
    );
    const linux_xdg = try resolveDirectory(alloc, .linux, .{
        .xdg_data_home = "/var/lib/rooie-data",
        .home = "/home/test",
    });
    defer alloc.free(linux_xdg);
    try std.testing.expectEqualStrings("/var/lib/rooie-data/rooie", linux_xdg);
    const linux_home = try resolveDirectory(alloc, .linux, .{
        .xdg_data_home = "",
        .home = "/home/test",
    });
    defer alloc.free(linux_home);
    try std.testing.expectEqualStrings("/home/test/.local/share/rooie", linux_home);
    const macos = try resolveDirectory(alloc, .macos, .{
        .home = "/Users/test",
    });
    defer alloc.free(macos);
    try std.testing.expectEqualStrings(
        "/Users/test/Library/Application Support/Rooie",
        macos,
    );
    try std.testing.expectError(
        error.HomeNotSet,
        resolveDirectory(alloc, .macos, .{}),
    );
}
