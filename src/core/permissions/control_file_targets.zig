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
const profile_paths = @import("../shared/profile_paths.zig");
const pathing = @import("../workspace/pathing.zig");

const Allocator = std.mem.Allocator;

const guidance_files = [_][]const u8{"AGENTS.md"};
const guidance_folders = [_][]const u8{"skills"};

const Folder = struct {
    raw: []const u8,
    resolved: []const u8,
};

pub fn resolveStored(arena: Allocator, absolute: []const u8) ![]const u8 {
    if (!std.fs.path.isAbsolute(absolute)) return error.InvalidPath;
    const resolved = try pathing.resolveAbsoluteCreateTargetPath(arena, absolute);
    return std.mem.trimEnd(u8, resolved, "/");
}

pub fn storedSpelling(arena: Allocator, target: []const u8) Allocator.Error!?[]const u8 {
    const folder = std.fs.path.dirname(target) orelse return null;
    const resolved = resolveStored(arena, folder) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    const stored = try std.fs.path.join(arena, &.{ resolved, std.fs.path.basename(target) });
    if (std.mem.eql(u8, stored, target)) return null;
    return stored;
}

pub fn guidesAgent(alloc: Allocator, written: ?[]const u8, target: []const u8) !bool {
    return checkAutoReviewTarget(alloc, written, target, false);
}

pub fn inRooieFolderOrGuidesAgent(alloc: Allocator, written: ?[]const u8, target: []const u8) !bool {
    return checkAutoReviewTarget(alloc, written, target, true);
}

pub const inFxFolderOrGuidesAgent = inRooieFolderOrGuidesAgent;

fn checkAutoReviewTarget(
    alloc: Allocator,
    written: ?[]const u8,
    target: []const u8,
    include_rooie_folder: bool,
) !bool {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const folder = (try rooieFolder(arena)) orelse return false;
    return checkTargetWithFolder(arena, folder, written, target, include_rooie_folder);
}

fn checkTargetWithFolder(
    arena: Allocator,
    folder: Folder,
    written: ?[]const u8,
    target: []const u8,
    include_rooie_folder: bool,
) !bool {
    const stored = try storedSpelling(arena, target);
    if (include_rooie_folder) {
        if (written) |path| if (try writtenReachesFolder(arena, folder, path)) return true;
        if (isPathInFolder(folder.resolved, target)) return true;
        if (stored) |path| if (isPathInFolder(folder.resolved, path)) return true;
        return symlinkedChildMatches(arena, folder.resolved, target, stored);
    }
    if (written) |path| if (isGuidancePlace(folder.raw, path)) return true;
    if (isGuidancePlace(folder.resolved, target)) return true;
    if (stored) |path| if (isGuidancePlace(folder.resolved, path)) return true;
    for (guidance_files) |name| switch (try resolveUnder(arena, folder.resolved, &.{name})) {
        .resolved => |path| if (path.len == 0 or foldEql(path, target) or
            (if (stored) |other| foldEql(path, other) else false)) return true,
        .nothing => {},
        .unchecked => return true,
    };
    for (guidance_folders) |name| switch (try resolveUnder(arena, folder.resolved, &.{name})) {
        .resolved => |path| if (path.len == 0 or isPathInFolder(path, target) or
            (if (stored) |other| isPathInFolder(path, other) else false)) return true,
        .nothing => {},
        .unchecked => return true,
    };
    return false;
}

fn writtenReachesFolder(arena: Allocator, folder: Folder, written: []const u8) !bool {
    if (written.len == 0) return false;
    if (isPathInFolder(folder.raw, written) or isPathInFolder(folder.resolved, written)) return true;
    var i: usize = 1;
    while (std.mem.findScalarPos(u8, written, i, '/')) |slash| : (i = slash + 1) {
        const prefix = written[0..slash];
        const resolved = resolveStored(arena, prefix) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return true,
        };
        if (isPathInFolder(folder.resolved, resolved)) return true;
    }
    return false;
}

fn symlinkedChildMatches(
    arena: Allocator,
    root: []const u8,
    target: []const u8,
    stored: ?[]const u8,
) !bool {
    if (!std.fs.path.isAbsolute(root)) return true;
    const io = io_mod.getIo();
    var dir = std.Io.Dir.openDirAbsolute(io, root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return false,
        else => return true,
    };
    defer dir.close(io);
    var it = dir.iterate();
    while (true) {
        const entry = (it.next(io) catch return true) orelse break;
        const kind = if (entry.kind == .unknown)
            (dir.statFile(io, entry.name, .{ .follow_symlinks = false }) catch return true).kind
        else
            entry.kind;
        if (kind != .sym_link) continue;
        switch (try resolveUnder(arena, root, &.{entry.name})) {
            .resolved => |path| if (path.len == 0 or isPathInFolder(path, target) or
                (if (stored) |other| isPathInFolder(path, other) else false)) return true,
            .nothing => {},
            .unchecked => return true,
        }
    }
    return false;
}

fn isPathInFolder(root: []const u8, path: []const u8) bool {
    const rest = restInside(root, path) orelse return false;
    _ = rest;
    return true;
}

fn isGuidancePlace(root: []const u8, path: []const u8) bool {
    const rest = restInside(root, path) orelse return false;
    for (guidance_files) |name| {
        if (foldEql(rest, name)) return true;
    }
    for (guidance_folders) |name| {
        if (isInsideFolderNamed(rest, name)) return true;
    }
    return false;
}

fn isInsideFolderNamed(rest: []const u8, name: []const u8) bool {
    const slash = firstSep(rest) orelse return false;
    return slash + 1 < rest.len and foldEql(rest[0..slash], name);
}

const Resolution = union(enum) {
    resolved: []const u8,
    nothing,
    unchecked: []const u8,
};

fn resolveUnder(arena: Allocator, base: []const u8, parts: []const []const u8) !Resolution {
    var joined = base;
    for (parts) |part| joined = try std.fs.path.join(arena, &.{ joined, part });
    return resolve(arena, joined);
}

fn resolve(arena: Allocator, path: []const u8) !Resolution {
    const value = resolveStored(arena, path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .unchecked = path },
    };
    return .{ .resolved = value };
}

fn rooieFolder(arena: Allocator) !?Folder {
    const raw = if (io_mod.getenv("ROOIE_HOME")) |configured|
        if (configured.len > 0) try arena.dupe(u8, configured) else return null
    else blk: {
        const home = io_mod.getenv("HOME") orelse io_mod.getenv("USERPROFILE") orelse return null;
        if (home.len == 0) return null;
        break :blk try std.fs.path.join(arena, &.{ home, profile_paths.root_dir_name });
    };
    const resolved = resolveStored(arena, raw) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => raw,
    };
    return .{
        .raw = std.mem.trimEnd(u8, raw, "/"),
        .resolved = std.mem.trimEnd(u8, resolved, "/"),
    };
}

fn firstSep(path: []const u8) ?usize {
    for (path, 0..) |byte, index| {
        if (std.fs.path.isSep(byte)) return index;
    }
    return null;
}

fn foldEql(left: []const u8, right: []const u8) bool {
    return std.ascii.eqlIgnoreCase(left, right);
}

fn restInside(root: []const u8, path: []const u8) ?[]const u8 {
    const trimmed_root = std.mem.trimEnd(u8, root, "/");
    if (trimmed_root.len == 0) return null;
    const trimmed_path = std.mem.trimEnd(u8, path, "/");
    if (trimmed_path.len == 0) return null;
    if (foldEql(trimmed_root, trimmed_path)) return "";
    if (trimmed_path.len <= trimmed_root.len) return null;
    if (!std.ascii.eqlIgnoreCase(trimmed_path[0..trimmed_root.len], trimmed_root)) return null;
    if (!std.fs.path.isSep(trimmed_path[trimmed_root.len])) return null;
    return trimmed_path[trimmed_root.len + 1 ..];
}

test "control folder checks follow written directory prefixes and symlinked children" {
    const builtin = @import("builtin");
    if (comptime builtin.os.tag == .windows or builtin.os.tag == .wasi) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = io_mod.getIo();
    try tmp.dir.createDirPath(io, "home/.rooie/skills");
    try tmp.dir.createDirPath(io, "home/dotfiles/hosts");
    try tmp.dir.createDirPath(io, "home/outside");
    try tmp.dir.symLink(io, ".rooie", "home/alias", .{ .is_directory = true });
    try tmp.dir.symLink(io, "../../home/dotfiles/hosts", "home/.rooie/hosts", .{ .is_directory = true });
    const top = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(top);
    const folder_path = try std.fs.path.join(alloc, &.{ top, "home", ".rooie" });
    defer alloc.free(folder_path);
    const folder: Folder = .{ .raw = folder_path, .resolved = folder_path };
    const inside = try std.fs.path.join(alloc, &.{ folder_path, "settings.toml" });
    defer alloc.free(inside);
    const sibling = try std.fs.path.join(alloc, &.{ top, "home", ".rooie-other" });
    defer alloc.free(sibling);
    try std.testing.expect(try checkTargetWithFolder(arena, folder, inside, inside, true));
    try std.testing.expect(!try checkTargetWithFolder(arena, folder, sibling, sibling, true));
    try std.testing.expect(!try checkTargetWithFolder(arena, folder, null, inside, false));
    const guide = try std.fs.path.join(alloc, &.{ folder_path, "AGENTS.md" });
    defer alloc.free(guide);
    try std.testing.expect(try checkTargetWithFolder(arena, folder, guide, guide, false));
    const skill = try std.fs.path.join(alloc, &.{ folder_path, "skills", "demo", "SKILL.md" });
    defer alloc.free(skill);
    try std.testing.expect(try checkTargetWithFolder(arena, folder, skill, skill, false));
    const alias_written = try std.fs.path.join(alloc, &.{ top, "home", "alias", "linked", "x.json" });
    defer alloc.free(alias_written);
    const linked_target = try std.fs.path.join(alloc, &.{ top, "home", "dotfiles", "linked", "x.json" });
    defer alloc.free(linked_target);
    try std.testing.expect(try checkTargetWithFolder(arena, folder, alias_written, linked_target, true));
    const host_target = try std.fs.path.join(alloc, &.{ top, "home", "dotfiles", "hosts", "group.json" });
    defer alloc.free(host_target);
    try std.testing.expect(try checkTargetWithFolder(arena, folder, null, host_target, true));
    const plain = try std.fs.path.join(alloc, &.{ top, "home", "outside", "plain.txt" });
    defer alloc.free(plain);
    try std.testing.expect(!try checkTargetWithFolder(arena, folder, "", plain, true));
    const root_folder_path = try std.fs.path.join(alloc, &.{ top, "root-fx" });
    defer alloc.free(root_folder_path);
    try tmp.dir.createDirPath(io, "root-fx");
    try tmp.dir.symLink(io, "/", "root-fx/skills", .{ .is_directory = true });
    const root_folder: Folder = .{ .raw = root_folder_path, .resolved = root_folder_path };
    try std.testing.expect(try checkTargetWithFolder(arena, root_folder, null, plain, true));
    const empty_folder: Folder = .{ .raw = "", .resolved = "" };
    try std.testing.expect(try checkTargetWithFolder(arena, empty_folder, null, plain, true));
}
