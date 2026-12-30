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
const platform = @import("./platform.zig");
const builtin = @import("builtin");

var wrapped_vtable: std.Io.VTable = undefined;
var wrapped_original_vtable: ?*const std.Io.VTable = null;
const preferred_inherited_fd_target: std.posix.fd_t = 64;

pub fn wrap(original: std.Io) std.Io {
    if (wrapped_original_vtable) |original_vtable| {
        std.debug.assert(original_vtable == original.vtable);
    } else {
        wrapped_vtable = original.vtable.*;
        wrapped_vtable.processSpawn = process_spawn;
        wrapped_original_vtable = original.vtable;
    }
    return .{
        .userdata = original.userdata,
        .vtable = &wrapped_vtable,
    };
}

fn process_spawn(
    userdata: ?*anyopaque,
    options: std.process.SpawnOptions,
) std.process.SpawnError!std.process.Child {
    return process_spawn_inheriting_fd(userdata, options, null);
}

pub fn spawn_inheriting_fd(
    io: std.Io,
    options: std.process.SpawnOptions,
    inherited_fd: std.posix.fd_t,
) std.process.SpawnError!std.process.Child {
    if (comptime builtin.os.tag != .macos) return error.OperationUnsupported;
    return process_spawn_inheriting_fd(io.userdata, options, inherited_fd);
}

pub noinline fn rejectNulBytes(o: std.process.SpawnOptions) error{BadPathName}!void {
    for (o.argv) |arg| try rejectNul(arg);
    switch (o.cwd) {
        .path => |path| try rejectNul(path),
        else => {},
    }
    if (o.environ_map) |map| {
        for (map.keys(), map.values()) |key, value| {
            try rejectNul(key);
            try rejectNul(value);
        }
    }
}

fn rejectNul(text: []const u8) error{BadPathName}!void {
    if (std.mem.findScalar(u8, text, 0) != null) return error.BadPathName;
}

fn process_spawn_inheriting_fd(
    userdata: ?*anyopaque,
    options: std.process.SpawnOptions,
    inherited_fd: ?std.posix.fd_t,
) std.process.SpawnError!std.process.Child {
    if (comptime builtin.os.tag != .macos) return error.OperationUnsupported;
    if (options.uid != null or options.gid != null) return error.OperationUnsupported;
    if (options.argv.len == 0) return error.InvalidName;
    if (options.expand_arg0 == .expand) return error.OperationUnsupported;
    try rejectNulBytes(options);
    const stdin_pipe = if (options.stdin == .pipe) try create_pipe(false) else null;
    errdefer if (stdin_pipe) |pipe| close_pipe(pipe);
    const stdout_pipe = if (options.stdout == .pipe) try create_pipe(false) else null;
    errdefer if (stdout_pipe) |pipe| close_pipe(pipe);
    const stderr_pipe = if (options.stderr == .pipe) try create_pipe(false) else null;
    errdefer if (stderr_pipe) |pipe| close_pipe(pipe);
    const progress_pipe = if (options.progress_node.index != .none) try create_pipe(true) else null;
    errdefer if (progress_pipe) |pipe| close_pipe(pipe);
    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const argv = try arena.allocSentinel(?[*:0]const u8, options.argv.len, null);
    for (options.argv, 0..) |arg, index| {
        argv[index] = (try arena.dupeZ(u8, arg)).ptr;
    }
    const progress_fileno: std.posix.fd_t = 3;
    const child_environment = if (options.environ_map) |environment|
        try environment.createPosixBlock(arena, .{
            .zig_progress_fd = if (progress_pipe == null) -1 else progress_fileno,
        })
    else
        try inherited_environment().createPosixBlock(arena, .{
            .zig_progress_fd = if (progress_pipe == null) -1 else progress_fileno,
        });
    var actions: std.c.posix_spawn_file_actions_t = undefined;
    try check_spawn_call(std.c.posix_spawn_file_actions_init(&actions));
    defer _ = std.c.posix_spawn_file_actions_destroy(&actions);
    try add_cwd_action(&actions, options.cwd, arena);
    try add_stdio_action(&actions, options.stdin, stdin_pipe, std.posix.STDIN_FILENO, true);
    try add_stdio_action(&actions, options.stdout, stdout_pipe, std.posix.STDOUT_FILENO, false);
    try add_stdio_action(&actions, options.stderr, stderr_pipe, std.posix.STDERR_FILENO, false);
    if (progress_pipe) |pipe| {
        try add_inherit_or_dup(&actions, pipe[1], progress_fileno);
    }
    if (inherited_fd) |fd| {
        try add_inherit_or_dup(&actions, fd, inherited_fd_target(fd));
    }
    var attributes: std.c.posix_spawnattr_t = undefined;
    try check_spawn_call(std.c.posix_spawnattr_init(&attributes));
    defer _ = std.c.posix_spawnattr_destroy(&attributes);
    var flags: std.c.POSIX_SPAWN = .{
        .CLOEXEC_DEFAULT = true,
        .START_SUSPENDED = options.start_suspended,
        .DISABLE_ASLR = options.disable_aslr,
    };
    if (options.pgid) |process_group| {
        flags.SETPGROUP = true;
        try set_process_group(&attributes, process_group);
    }
    try check_spawn_call(std.c.posix_spawnattr_setflags(&attributes, flags));
    var pid: i32 = undefined;
    const spawn_result = std.c.posix_spawnp(
        &pid,
        argv[0].?,
        &actions,
        &attributes,
        argv.ptr,
        child_environment.slice.ptr,
    );
    if (spawn_result != 0) return map_spawn_error(spawn_result, options);
    if (stdin_pipe) |pipe| close_fd(pipe[0]);
    if (stdout_pipe) |pipe| close_fd(pipe[1]);
    if (stderr_pipe) |pipe| close_fd(pipe[1]);
    if (progress_pipe) |pipe| {
        close_fd(pipe[1]);
        options.progress_node.setIpcFile(userdata, .{
            .handle = pipe[0],
            .flags = .{ .nonblocking = true },
        });
    }
    return .{
        .id = pid,
        .thread_handle = {},
        .stdin = if (stdin_pipe) |pipe| .{
            .handle = pipe[1],
            .flags = .{ .nonblocking = false },
        } else null,
        .stdout = if (stdout_pipe) |pipe| .{
            .handle = pipe[0],
            .flags = .{ .nonblocking = false },
        } else null,
        .stderr = if (stderr_pipe) |pipe| .{
            .handle = pipe[0],
            .flags = .{ .nonblocking = false },
        } else null,
        .request_resource_usage_statistics = options.request_resource_usage_statistics,
    };
}

fn inherited_environment() std.process.Environ {
    const environment: [*:null]const ?[*:0]const u8 = @ptrCast(std.c.environ);
    var count: usize = 0;
    while (environment[count] != null) : (count += 1) {}
    return .{ .block = .{ .slice = environment[0..count :null] } };
}

fn create_pipe(nonblocking: bool) std.process.SpawnError![2]std.posix.fd_t {
    var pipe: [2]std.posix.fd_t = undefined;
    const result = std.posix.system.pipe(&pipe);
    switch (std.posix.errno(result)) {
        .SUCCESS => {},
        .MFILE => return error.ProcessFdQuotaExceeded,
        .NFILE => return error.SystemFdQuotaExceeded,
        else => |err| return std.posix.unexpectedErrno(err),
    }
    errdefer close_pipe(pipe);
    for (pipe) |fd| {
        const set_descriptor = std.posix.system.fcntl(
            fd,
            std.posix.F.SETFD,
            @as(usize, std.posix.FD_CLOEXEC),
        );
        switch (std.posix.errno(set_descriptor)) {
            .SUCCESS => {},
            else => |err| return std.posix.unexpectedErrno(err),
        }
        if (nonblocking) {
            const status_flags: u32 = @bitCast(std.posix.O{ .NONBLOCK = true });
            const set_status = std.posix.system.fcntl(
                fd,
                std.posix.F.SETFL,
                status_flags,
            );
            switch (std.posix.errno(set_status)) {
                .SUCCESS => {},
                else => |err| return std.posix.unexpectedErrno(err),
            }
        }
    }
    return pipe;
}

fn add_cwd_action(
    actions: *std.c.posix_spawn_file_actions_t,
    cwd: std.process.Child.Cwd,
    arena: std.mem.Allocator,
) std.process.SpawnError!void {
    switch (cwd) {
        .inherit => {},
        .dir => |dir| try check_spawn_call(
            std.c.posix_spawn_file_actions_addfchdir_np(actions, dir.handle),
        ),
        .path => |path| {
            const path_z = try arena.dupeZ(u8, path);
            try check_spawn_call(
                std.c.posix_spawn_file_actions_addchdir_np(actions, path_z.ptr),
            );
        },
    }
}

fn add_stdio_action(
    actions: *std.c.posix_spawn_file_actions_t,
    stdio: std.process.SpawnOptions.StdIo,
    pipe: ?[2]std.posix.fd_t,
    target: std.posix.fd_t,
    input: bool,
) std.process.SpawnError!void {
    switch (stdio) {
        .inherit => try check_spawn_call(
            std.c.posix_spawn_file_actions_addinherit_np(actions, target),
        ),
        .file => |file| try add_inherit_or_dup(actions, file.handle, target),
        .ignore => {
            const open_flags: c_int = @bitCast(std.posix.O{
                .ACCMODE = if (input) .RDONLY else .WRONLY,
            });
            try check_spawn_call(std.c.posix_spawn_file_actions_addopen(
                actions,
                target,
                "/dev/null",
                open_flags,
                0,
            ));
        },
        .pipe => {
            const pipe_fd = if (input) pipe.?[0] else pipe.?[1];
            try add_inherit_or_dup(actions, pipe_fd, target);
        },
        .close => try check_spawn_call(
            std.c.posix_spawn_file_actions_addclose(actions, target),
        ),
    }
}

fn add_inherit_or_dup(
    actions: *std.c.posix_spawn_file_actions_t,
    source: std.posix.fd_t,
    target: std.posix.fd_t,
) std.process.SpawnError!void {
    if (source == target) {
        try check_spawn_call(
            std.c.posix_spawn_file_actions_addinherit_np(actions, target),
        );
    } else {
        try check_spawn_call(
            std.c.posix_spawn_file_actions_adddup2(actions, source, target),
        );
    }
}

pub fn inherited_fd_target(source: std.posix.fd_t) std.posix.fd_t {
    return if (source == preferred_inherited_fd_target)
        preferred_inherited_fd_target + 1
    else
        preferred_inherited_fd_target;
}

extern "c" fn posix_spawnattr_setpgroup(
    attributes: *std.c.posix_spawnattr_t,
    process_group: i32,
) c_int;

fn set_process_group(
    attributes: *std.c.posix_spawnattr_t,
    process_group: i32,
) std.process.SpawnError!void {
    const result = posix_spawnattr_setpgroup(attributes, process_group);
    if (result == 0) return;
    const err: std.posix.E = @enumFromInt(@as(u16, @intCast(result)));
    if (err == .INVAL) return error.InvalidProcessGroupId;
    return map_errno(err);
}

fn check_spawn_call(result: c_int) std.process.SpawnError!void {
    if (result == 0) return;
    return map_errno(@enumFromInt(@as(u16, @intCast(result))));
}

fn map_spawn_error(
    result: c_int,
    options: std.process.SpawnOptions,
) std.process.SpawnError {
    const err: std.posix.E = @enumFromInt(@as(u16, @intCast(result)));
    if (err == .INVAL and options.pgid != null) return error.InvalidProcessGroupId;
    return map_errno(err);
}

fn map_errno(err: std.posix.E) std.process.SpawnError {
    return switch (err) {
        .SUCCESS => unreachable,
        .@"2BIG", .AGAIN, .NOMEM => error.SystemResources,
        .MFILE => error.ProcessFdQuotaExceeded,
        .NFILE => error.SystemFdQuotaExceeded,
        .ACCES => error.AccessDenied,
        .PERM => error.PermissionDenied,
        .INVAL, .NOEXEC => error.InvalidExe,
        .IO => error.FileSystem,
        .LOOP => error.SymLinkLoop,
        .ISDIR => error.IsDir,
        .NOENT => error.FileNotFound,
        .NOTDIR => error.NotDir,
        .TXTBSY => error.FileBusy,
        .NAMETOOLONG => error.NameTooLong,
        .NODEV => error.NoDevice,
        .BADEXEC, .BADARCH => error.InvalidExe,
        else => std.posix.unexpectedErrno(err),
    };
}

fn close_pipe(pipe: [2]std.posix.fd_t) void {
    close_fd(pipe[0]);
    close_fd(pipe[1]);
}

fn close_fd(fd: std.posix.fd_t) void {
    switch (std.posix.errno(std.posix.system.close(fd))) {
        .SUCCESS, .INTR => {},
        else => {},
    }
}

fn darwin_io() !std.Io {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    return wrap(std.testing.io);
}

fn expect_exited(term: std.process.Child.Term, expected: u8) !void {
    switch (term) {
        .exited => |code| try std.testing.expectEqual(expected, code),
        else => return error.UnexpectedTermination,
    }
}

fn wait_exited(child: *std.process.Child, io: std.Io, expected: u8) !void {
    defer if (child.id != null) child.kill(io);
    try expect_exited(try child.wait(io), expected);
}

fn read_pipe_alloc(alloc: std.mem.Allocator, io: std.Io, file: *std.Io.File) ![]u8 {
    var buffer: [256]u8 = undefined;
    var reader = file.reader(io, &buffer);
    return reader.interface.allocRemaining(alloc, .limited(4096));
}

const max_tracked_children = 256;

const ChildPidSnapshot = struct {
    pids: [max_tracked_children]i32 = undefined,
    len: usize,
    fn contains(self: ChildPidSnapshot, pid: i32) bool {
        return std.mem.containsAtLeastScalar(i32, self.pids[0..self.len], 1, pid);
    }
};

extern "c" fn proc_listchildpids(
    parent_pid: i32,
    buffer: ?*anyopaque,
    buffer_size: c_int,
) c_int;

fn child_pid_snapshot() !ChildPidSnapshot {
    if (comptime builtin.os.tag != .macos) return error.OperationUnsupported;
    var snapshot: ChildPidSnapshot = .{ .len = 0 };
    const result = proc_listchildpids(
        platform.getpid(),
        &snapshot.pids,
        @intCast(@sizeOf(@TypeOf(snapshot.pids))),
    );
    if (result < 0) return std.posix.unexpectedErrno(std.posix.errno(-1));
    snapshot.len = @intCast(result);
    return snapshot;
}

fn has_new_child(before: ChildPidSnapshot, after: ChildPidSnapshot) bool {
    for (after.pids[0..after.len]) |pid| {
        if (!before.contains(pid)) return true;
    }
    return false;
}

fn wait_for_children_to_settle(
    io: std.Io,
    before: ChildPidSnapshot,
) !ChildPidSnapshot {
    var after = try child_pid_snapshot();
    for (0..100) |_| {
        if (!has_new_child(before, after)) return after;
        try io.sleep(.{ .nanoseconds = std.time.ns_per_ms }, .real);
        after = try child_pid_snapshot();
    }
    return after;
}

fn reap_new_children(
    io: std.Io,
    before: ChildPidSnapshot,
    after: ChildPidSnapshot,
) void {
    for (after.pids[0..after.len]) |pid| {
        if (!before.contains(pid)) reap_child(io, pid);
    }
}

fn reap_child(io: std.Io, pid: i32) void {
    var status: c_int = undefined;
    for (0..100) |_| {
        const result = std.posix.system.waitpid(pid, &status, std.posix.W.NOHANG);
        switch (std.posix.errno(result)) {
            .SUCCESS => if (result > 0) return,
            .CHILD => return,
            .INTR => continue,
            else => return,
        }
        io.sleep(.{ .nanoseconds = std.time.ns_per_ms }, .real) catch return;
    }
}

const max_tracked_fd = if (builtin.os.tag == .macos) std.c.OPEN_MAX else 256;

fn open_fd_snapshot() [max_tracked_fd]bool {
    var result = [_]bool{false} ** max_tracked_fd;
    for (&result, 0..) |*open, fd| {
        const rc = std.posix.system.fcntl(@intCast(fd), std.posix.F.GETFD, @as(usize, 0));
        open.* = std.posix.errno(rc) == .SUCCESS;
    }
    return result;
}

fn close_new_fds(before: [max_tracked_fd]bool, after: [max_tracked_fd]bool) void {
    for (before, after, 0..) |was_open, is_open, fd| {
        if (!was_open and is_open) _ = std.posix.system.close(@intCast(fd));
    }
}

extern "c" fn getpgid(pid: i32) i32;

const ParallelSpawn = struct {
    io: std.Io,
    start: *std.Io.Semaphore,
    token: []const u8,
    passed: bool = false,
    fn run(self: *ParallelSpawn) void {
        self.start.waitUncancelable(self.io);
        const result = std.process.run(std.heap.c_allocator, self.io, .{
            .argv = &.{ "/bin/sh", "-c", "printf '%s' \"$1\"", "sh", self.token },
        }) catch return;
        defer std.heap.c_allocator.free(result.stdout);
        defer std.heap.c_allocator.free(result.stderr);
        const exited = switch (result.term) {
            .exited => |code| code == 0,
            else => false,
        };
        self.passed = exited and
            std.mem.eql(u8, self.token, result.stdout) and
            result.stderr.len == 0;
    }
};

test "rejectNulBytes rejects embedded NUL in argv, cwd, and environ_map" {
    const alloc = std.testing.allocator;
    try std.testing.expectError(error.BadPathName, rejectNulBytes(.{
        .argv = &.{ "/bin/sh", "echo\x00extra" },
    }));
    try std.testing.expectError(error.BadPathName, rejectNulBytes(.{
        .argv = &.{ "/bin/sh", "-c", "true" },
        .cwd = .{ .path = "/tmp\x00extra" },
    }));

    var bad_key = std.process.Environ.Map.init(alloc);
    defer bad_key.deinit();
    {
        const key = try alloc.dupe(u8, "FOO\x00BAR");
        errdefer alloc.free(key);
        const value = try alloc.dupe(u8, "1");
        errdefer alloc.free(value);
        try bad_key.array_hash_map.put(alloc, key, value);
    }
    try std.testing.expectError(error.BadPathName, rejectNulBytes(.{
        .argv = &.{ "/bin/sh", "-c", "true" },
        .environ_map = &bad_key,
    }));

    var bad_value = std.process.Environ.Map.init(alloc);
    defer bad_value.deinit();
    try bad_value.put("FOO", "ok\x00tail");
    try std.testing.expectError(error.BadPathName, rejectNulBytes(.{
        .argv = &.{ "/bin/sh", "-c", "true" },
        .environ_map = &bad_value,
    }));

    var good = std.process.Environ.Map.init(alloc);
    defer good.deinit();
    try good.put("FOO", "ok");
    try rejectNulBytes(.{
        .argv = &.{ "/bin/sh", "-c", "true" },
        .cwd = .{ .path = "/tmp" },
        .environ_map = &good,
    });
}
