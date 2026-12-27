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

const Allocator = std.mem.Allocator;

pub const Workflow = enum {
    pull_request,
    issue,
};

pub const Draft = struct {
    title: []u8,
    body: []u8,
    pub fn deinit(self: Draft, alloc: Allocator) void {
        alloc.free(self.title);
        alloc.free(self.body);
    }
};

pub const PublishResult = struct {
    ok: bool,
    text: []u8,
    pub fn deinit(self: PublishResult, alloc: Allocator) void {
        alloc.free(self.text);
    }
};

const CompletedProcess = struct {
    term: std.process.Child.Term,
    stdout: []u8,
    stderr: []u8,
};

pub fn parseDraft(alloc: Allocator, text: []const u8) !Draft {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    const first_break = std.mem.findScalar(u8, trimmed, '\n') orelse return error.InvalidGithubDraft;
    const title_slice = plainTitle(trimmed[0..first_break]);
    if (title_slice.len == 0) return error.InvalidGithubDraft;
    const body_slice = std.mem.trimStart(u8, trimmed[first_break + 1 ..], " \t\r\n");
    const title = try alloc.dupe(u8, title_slice);
    errdefer alloc.free(title);
    const body = try alloc.dupe(u8, body_slice);
    return .{
        .title = title,
        .body = body,
    };
}

fn plainTitle(line: []const u8) []const u8 {
    var title = std.mem.trim(u8, line, " \t\r\n");
    const hashes = std.mem.findNone(u8, title, "#") orelse title.len;
    if (hashes >= 1 and hashes <= 6 and (hashes == title.len or title[hashes] == ' ' or title[hashes] == '\t')) {
        title = std.mem.trim(u8, title[hashes..], " \t");
    }
    const bold = "**";
    if (title.len > 2 * bold.len and std.mem.startsWith(u8, title, bold) and std.mem.endsWith(u8, title, bold)) {
        const inner = title[bold.len .. title.len - bold.len];
        if (std.mem.find(u8, inner, bold) == null) title = std.mem.trim(u8, inner, " \t");
    }
    return title;
}

pub fn publish(alloc: Allocator, workflow: Workflow, draft: Draft) !PublishResult {
    var argv = try buildPublishArgv(alloc, workflow, draft.title, draft.body);
    defer argv.deinit(alloc);
    const result = runPublishCommand(alloc, argv.items) catch |err| {
        return publishResultFromRunError(alloc, err);
    };
    return publishResultFromProcess(alloc, result);
}

fn buildPublishArgv(alloc: Allocator, workflow: Workflow, title: []const u8, body: []const u8) !std.ArrayList([]const u8) {
    var argv = std.ArrayList([]const u8).empty;
    errdefer argv.deinit(alloc);
    try argv.append(alloc, "gh");
    try argv.append(alloc, switch (workflow) {
        .pull_request => "pr",
        .issue => "issue",
    });
    try argv.append(alloc, "create");
    try argv.append(alloc, "--title");
    try argv.append(alloc, title);
    try argv.append(alloc, "--body");
    try argv.append(alloc, body);
    return argv;
}

fn runPublishCommand(alloc: Allocator, argv: []const []const u8) !CompletedProcess {
    const result = try std.process.run(alloc, io_mod.getIo(), .{
        .argv = argv,
    });
    return .{
        .term = result.term,
        .stdout = result.stdout,
        .stderr = result.stderr,
    };
}

fn publishResultFromRunError(alloc: Allocator, err: anyerror) !PublishResult {
    return switch (err) {
        error.FileNotFound => .{ .ok = false, .text = try alloc.dupe(u8, "gh CLI not found in PATH") },
        else => err,
    };
}

fn publishResultFromProcess(alloc: Allocator, result: CompletedProcess) !PublishResult {
    defer alloc.free(result.stderr);
    if (result.term.exited != 0) {
        defer alloc.free(result.stdout);
        const stderr_trimmed = std.mem.trim(u8, result.stderr, " \t\r\n");
        if (stderr_trimmed.len > 0) {
            return .{ .ok = false, .text = try alloc.dupe(u8, stderr_trimmed) };
        }
        return .{ .ok = false, .text = try alloc.dupe(u8, "gh command failed") };
    }
    const stdout_trimmed = std.mem.trim(u8, result.stdout, " \t\r\n");
    if (stdout_trimmed.len == 0) {
        alloc.free(result.stdout);
        return .{ .ok = true, .text = try alloc.dupe(u8, "created successfully") };
    }
    if (stdout_trimmed.len == result.stdout.len) {
        return .{ .ok = true, .text = result.stdout };
    }
    const text = alloc.dupe(u8, stdout_trimmed) catch |err| {
        alloc.free(result.stdout);
        return err;
    };
    alloc.free(result.stdout);
    return .{ .ok = true, .text = text };
}
