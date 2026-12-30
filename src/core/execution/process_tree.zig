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
const platform = @import("../shared/platform.zig");
const builtin = @import("builtin");
const darwin_process_spawn = @import("../shared/darwin_process_spawn.zig");
const io_mod = @import("../shared/io.zig");

const Allocator = std.mem.Allocator;

const DarwinPipeIdentity = struct {
    handle: u64,
    peer_handle: u64,
    fn eql(self: DarwinPipeIdentity, other: DarwinPipeIdentity) bool {
        return self.handle == other.handle and self.peer_handle == other.peer_handle;
    }
};

pub const DarwinProcessWitness = struct {
    supervisor_fd: ?std.posix.fd_t,
    child_fd: ?std.posix.fd_t,
    descendant_fd: std.posix.fd_t,
    identity: DarwinPipeIdentity,
    pub fn init() !DarwinProcessWitness {
        if (comptime builtin.os.tag != .macos) return error.ProcessTreeUnsupported;
        var pipe: [2]std.posix.fd_t = undefined;
        switch (std.posix.errno(std.posix.system.pipe(&pipe))) {
            .SUCCESS => {},
            else => |err| return std.posix.unexpectedErrno(err),
        }
        errdefer closeFd(pipe[0]);
        errdefer closeFd(pipe[1]);
        try setCloseOnExec(pipe[0]);
        try setCloseOnExec(pipe[1]);
        return .{
            .supervisor_fd = pipe[0],
            .child_fd = pipe[1],
            .descendant_fd = darwin_process_spawn.inherited_fd_target(pipe[1]),
            .identity = try captureDarwinPipeIdentity(platform.getpid(), pipe[1]),
        };
    }
    pub fn childFd(self: DarwinProcessWitness) std.posix.fd_t {
        return self.child_fd orelse unreachable;
    }
    pub fn closeChildCopy(self: *DarwinProcessWitness) void {
        const fd = self.child_fd orelse return;
        closeFd(fd);
        self.child_fd = null;
    }
    pub fn deinit(self: *DarwinProcessWitness) void {
        if (self.child_fd) |fd| closeFd(fd);
        if (self.supervisor_fd) |fd| closeFd(fd);
        self.* = undefined;
    }
};

const Identity = union(enum) {
    linux_start_ticks: u64,
    macos_unique_id: u64,
    fn eql(self: Identity, other: Identity) bool {
        return switch (self) {
            .linux_start_ticks => |ticks| switch (other) {
                .linux_start_ticks => |other_ticks| ticks == other_ticks,
                else => false,
            },
            .macos_unique_id => |unique_id| switch (other) {
                .macos_unique_id => |other_unique_id| unique_id == other_unique_id,
                else => false,
            },
        };
    }
};

const TrackedProcess = struct {
    pid: i32,
    identity: Identity,
};

const ProcessSnapshot = struct {
    identity: Identity,
    parent_pid: i32,
    parent_unique_id: ?u64 = null,
    started_at_us: ?u64 = null,
    zombie: bool = false,
};

pub const DeliverySummary = struct {
    delivered: usize = 0,
    incomplete: bool = false,
};

pub const CompletionDelivery = struct {
    delivery: DeliverySummary = .{},
    kept_detached: usize = 0,
};

const ProcessGroupState = union(enum) {
    found: i32,
    vanished,
    unavailable,
};

const SessionState = union(enum) {
    found: i32,
    vanished,
    unavailable,
};

const CompletionStanding = enum {
    attached,
    detached,
    gone,
};

fn completionStanding(
    command_session: i32,
    session: SessionState,
) CompletionStanding {
    return switch (session) {
        .found => |value| if (value == command_session) .attached else .detached,
        .vanished => .gone,
        .unavailable => .attached,
    };
}

const SystemSignalEffects = struct {
    fn capture(alloc: Allocator, pid: i32) !ProcessSnapshot {
        return captureSnapshot(alloc, pid);
    }
    fn processGroup(pid: i32) ProcessGroupState {
        return inspectProcessGroup(pid);
    }
    fn session(pid: i32) SessionState {
        return inspectSession(pid);
    }
    fn send(pid: i32, signal: std.posix.SIG) std.posix.KillError!void {
        if (comptime builtin.os.tag == .windows) return error.PermissionDenied;
        return std.posix.kill(pid, signal);
    }
};

pub const Tracker = struct {
    alloc: Allocator,
    root: ?TrackedProcess = null,
    processes: std.ArrayList(TrackedProcess) = .empty,
    macos_child_buffer: []i32 = &.{},
    macos_pid_buffer: []i32 = &.{},
    darwin_process_witness: ?DarwinPipeIdentity = null,
    darwin_process_witness_fd: ?std.posix.fd_t = null,
    macos_root_started_at_us: ?u64 = null,
    pub fn init(alloc: Allocator) !Tracker {
        var tracker = Tracker{ .alloc = alloc };
        errdefer tracker.deinit();
        if (comptime builtin.os.tag == .macos) {
            const reported = Darwin.proc_listchildpids(0, null, 0);
            const capacity: usize = if (reported > 0)
                @max(@as(usize, @intCast(reported)) + 256, 1024)
            else
                1024;
            tracker.macos_child_buffer = try alloc.alloc(
                i32,
                capacity,
            );
            const process_count = Darwin.proc_listallpids(null, 0);
            const process_capacity: usize = if (process_count > 0)
                @max(@as(usize, @intCast(process_count)) + 256, 1024)
            else
                1024;
            tracker.macos_pid_buffer = try alloc.alloc(
                i32,
                process_capacity,
            );
        }
        return tracker;
    }
    pub fn deinit(self: *Tracker) void {
        self.processes.deinit(self.alloc);
        if (self.macos_child_buffer.len > 0) {
            self.alloc.free(self.macos_child_buffer);
        }
        if (self.macos_pid_buffer.len > 0) {
            self.alloc.free(self.macos_pid_buffer);
        }
        self.* = undefined;
    }
    pub fn bindProcessWitness(
        self: *Tracker,
        witness: *const DarwinProcessWitness,
    ) void {
        if (comptime builtin.os.tag != .macos) return;
        self.darwin_process_witness = witness.identity;
        self.darwin_process_witness_fd = witness.descendant_fd;
    }
    pub fn refresh(self: *Tracker, root_pid: i32) !void {
        if (comptime builtin.os.tag == .windows) {
            return error.ProcessTreeUnsupported;
        }
        const root_snapshot: ?ProcessSnapshot = captureSnapshot(self.alloc, root_pid) catch |err| switch (err) {
            error.ProcessNotFound => null,
            else => return err,
        };
        var traverse_root = false;
        if (root_snapshot) |snapshot| {
            if (self.root) |root| {
                traverse_root = root.pid == root_pid and
                    root.identity.eql(snapshot.identity);
            } else {
                self.root = .{
                    .pid = root_pid,
                    .identity = snapshot.identity,
                };
                self.macos_root_started_at_us = snapshot.started_at_us;
                traverse_root = true;
            }
        }
        if (traverse_root) try self.appendDirectChildren(self.root.?);
        if (comptime builtin.os.tag == .macos) {
            if (root_snapshot == null) try self.refreshLineageProcesses();
        }
        var parent_index: usize = 0;
        while (parent_index < self.processes.items.len) : (parent_index += 1) {
            const parent = self.processes.items[parent_index];
            const actual = captureSnapshot(self.alloc, parent.pid) catch continue;
            if (!shouldTraverseParent(parent.identity, actual.identity)) continue;
            try self.appendDirectChildren(parent);
        }
    }
    pub fn refreshAdditionalRoot(
        self: *Tracker,
        root_pid: i32,
    ) !void {
        const snapshot = captureSnapshot(self.alloc, root_pid) catch |err| switch (err) {
            error.ProcessNotFound => return,
            else => return err,
        };
        try self.appendDirectChildren(.{
            .pid = root_pid,
            .identity = snapshot.identity,
        });
    }
    pub fn refreshLineageProcesses(self: *Tracker) !void {
        if (comptime builtin.os.tag != .macos) return;
        const reported = Darwin.proc_listallpids(null, 0);
        if (reported <= 0) return;
        const required = @as(usize, @intCast(reported)) + 256;
        if (required > self.macos_pid_buffer.len) {
            self.macos_pid_buffer = try self.alloc.realloc(
                self.macos_pid_buffer,
                required,
            );
        }
        const count = Darwin.proc_listallpids(
            self.macos_pid_buffer.ptr,
            @intCast(self.macos_pid_buffer.len * @sizeOf(i32)),
        );
        if (count <= 0) return;
        const process_count = @min(
            @as(usize, @intCast(count)),
            self.macos_pid_buffer.len,
        );
        var changed = true;
        while (changed) {
            changed = false;
            for (self.macos_pid_buffer[0..process_count]) |pid| {
                if (pid <= 0 or pid == platform.getpid()) continue;
                if (try self.trackLineageProcess(pid)) changed = true;
            }
        }
    }
    pub fn signalAll(self: *Tracker, signal: std.posix.SIG) usize {
        return self.signalProcessesChecked(signal, null).delivered;
    }
    pub fn signalOutsideProcessGroup(
        self: *Tracker,
        signal: std.posix.SIG,
        preserved_group: i32,
    ) usize {
        return self.signalProcessesChecked(signal, preserved_group).delivered;
    }
    pub fn signalOutsideProcessGroupChecked(
        self: *Tracker,
        signal: std.posix.SIG,
        preserved_group: i32,
    ) DeliverySummary {
        return self.signalProcessesChecked(signal, preserved_group);
    }
    fn signalProcessesChecked(
        self: *Tracker,
        signal: std.posix.SIG,
        preserved_group: ?i32,
    ) DeliverySummary {
        return self.signalProcessesWith(
            signal,
            preserved_group,
            SystemSignalEffects,
        );
    }
    fn signalProcessesWith(
        self: *Tracker,
        signal: std.posix.SIG,
        preserved_group: ?i32,
        comptime Effects: type,
    ) DeliverySummary {
        var summary: DeliverySummary = .{};
        var index = self.processes.items.len;
        while (index > 0) {
            index -= 1;
            self.signalTrackedProcessWith(
                self.processes.items[index],
                signal,
                preserved_group,
                &summary,
                Effects,
            );
        }
        if (self.root) |root| {
            self.signalTrackedProcessWith(
                root,
                signal,
                preserved_group,
                &summary,
                Effects,
            );
        }
        return summary;
    }
    fn signalTrackedProcessWith(
        self: *Tracker,
        process: TrackedProcess,
        signal: std.posix.SIG,
        preserved_group: ?i32,
        summary: *DeliverySummary,
        comptime Effects: type,
    ) void {
        const actual = Effects.capture(self.alloc, process.pid) catch |err| {
            if (err != error.ProcessNotFound) summary.incomplete = true;
            return;
        };
        if (!process.identity.eql(actual.identity)) return;
        if (actual.zombie) return;
        const process_group = switch (Effects.processGroup(process.pid)) {
            .found => |value| value,
            .vanished => return,
            .unavailable => {
                summary.incomplete = true;
                return;
            },
        };
        if (!shouldSignalProcess(process_group, preserved_group)) return;
        Effects.send(process.pid, signal) catch |err| switch (err) {
            error.ProcessNotFound => return,
            else => {
                summary.incomplete = true;
                return;
            },
        };
        summary.delivered += 1;
    }
    pub fn anyAlive(self: *Tracker) bool {
        if (self.root) |root| {
            const actual: ?ProcessSnapshot = captureSnapshot(self.alloc, root.pid) catch null;
            if (actual) |snapshot| {
                if (root.identity.eql(snapshot.identity) and snapshotIsAlive(snapshot)) return true;
            }
        }
        for (self.processes.items) |process| {
            const actual = captureSnapshot(self.alloc, process.pid) catch continue;
            if (process.identity.eql(actual.identity) and snapshotIsAlive(actual)) return true;
        }
        return false;
    }
    pub fn reapExitedChildren(self: *Tracker, target_pid: i32) usize {
        if (comptime builtin.os.tag != .linux) return 0;
        var waiter: SystemReapWaiter = .{};
        return self.reapExitedChildrenWith(target_pid, &waiter);
    }
    fn reapExitedChildrenWith(
        self: *Tracker,
        target_pid: i32,
        waiter: anytype,
    ) usize {
        const root_pid: ?i32 = if (self.root) |root| root.pid else null;
        var reaped: usize = 0;
        var write_index: usize = 0;
        for (self.processes.items) |process| {
            const may_reap = process.pid > 0 and
                process.pid != target_pid and
                (root_pid == null or process.pid != root_pid.?);
            if (may_reap) {
                var status: c_int = undefined;
                if (waiter.waitpid(process.pid, &status) == .exited) {
                    reaped += 1;
                    continue;
                }
            }
            self.processes.items[write_index] = process;
            write_index += 1;
        }
        self.processes.items.len = write_index;
        return reaped;
    }
    pub fn signalAttached(
        self: *Tracker,
        signal: std.posix.SIG,
        command_session: i32,
    ) CompletionDelivery {
        return self.signalAttachedWith(signal, command_session, SystemSignalEffects);
    }
    pub fn anyAttachedAlive(
        self: *Tracker,
        command_session: i32,
    ) bool {
        return self.anyAttachedAliveWith(command_session, SystemSignalEffects);
    }
    fn signalAttachedWith(
        self: *Tracker,
        signal: std.posix.SIG,
        command_session: i32,
        comptime Effects: type,
    ) CompletionDelivery {
        var result: CompletionDelivery = .{};
        var index = self.processes.items.len;
        while (index > 0) {
            index -= 1;
            self.signalIfAttachedWith(
                self.processes.items[index],
                signal,
                command_session,
                &result,
                Effects,
            );
        }
        if (self.root) |root| {
            self.signalIfAttachedWith(root, signal, command_session, &result, Effects);
        }
        return result;
    }
    fn signalIfAttachedWith(
        self: *Tracker,
        process: TrackedProcess,
        signal: std.posix.SIG,
        command_session: i32,
        result: *CompletionDelivery,
        comptime Effects: type,
    ) void {
        switch (self.completionStandingWith(process, command_session, Effects)) {
            .attached => self.signalTrackedProcessWith(
                process,
                signal,
                null,
                &result.delivery,
                Effects,
            ),
            .detached => result.kept_detached += 1,
            .gone => {},
        }
    }
    fn anyAttachedAliveWith(
        self: *Tracker,
        command_session: i32,
        comptime Effects: type,
    ) bool {
        if (self.root) |root| {
            if (self.completionStandingWith(root, command_session, Effects) == .attached) return true;
        }
        for (self.processes.items) |process| {
            if (self.completionStandingWith(process, command_session, Effects) == .attached) return true;
        }
        return false;
    }
    fn completionStandingWith(
        self: *Tracker,
        process: TrackedProcess,
        command_session: i32,
        comptime Effects: type,
    ) CompletionStanding {
        const actual = Effects.capture(self.alloc, process.pid) catch |err| switch (err) {
            error.ProcessNotFound => return .gone,
            else => return .attached,
        };
        if (!process.identity.eql(actual.identity) or !snapshotIsAlive(actual)) {
            return .gone;
        }
        return completionStanding(command_session, Effects.session(process.pid));
    }
    fn appendDirectChildren(
        self: *Tracker,
        parent: TrackedProcess,
    ) !void {
        switch (builtin.os.tag) {
            .linux => try self.appendLinuxChildren(parent),
            .macos => try self.appendMacOSChildren(parent),
            else => return error.ProcessTreeUnsupported,
        }
    }
    fn appendLinuxChildren(
        self: *Tracker,
        parent: TrackedProcess,
    ) !void {
        if (comptime builtin.os.tag != .linux) return error.ProcessTreeUnsupported;
        if (!try self.parentIdentityMatches(parent)) return;
        const task_path = try std.fmt.allocPrint(
            self.alloc,
            "/proc/{d}/task",
            .{parent.pid},
        );
        defer self.alloc.free(task_path);
        var task_dir = (try openLinuxProcDir(task_path)) orelse return;
        defer task_dir.close(io_mod.getIo());
        var tasks = task_dir.iterate();
        while (try tasks.next(io_mod.getIo())) |entry| {
            const tid = std.fmt.parseInt(
                i32,
                entry.name,
                10,
            ) catch continue;
            if (tid <= 0) continue;
            try self.appendLinuxTaskChildren(parent, tid);
        }
    }
    fn appendLinuxTaskChildren(
        self: *Tracker,
        parent: TrackedProcess,
        tid: i32,
    ) !void {
        const path = try std.fmt.allocPrint(
            self.alloc,
            "/proc/{d}/task/{d}/children",
            .{ parent.pid, tid },
        );
        defer self.alloc.free(path);
        var file = (try openLinuxProcFile(path)) orelse return;
        defer file.close(io_mod.getIo());
        var buffer: [64 * 1024]u8 = undefined;
        const read_len = readLinuxChildrenFile(file, &buffer) catch |err| switch (err) {
            error.ProcessNotFound => return,
            else => return err,
        };
        if (!try self.parentIdentityMatches(parent)) return;
        var children = std.mem.tokenizeAny(u8, buffer[0..read_len], " \t\r\n");
        while (children.next()) |pid_text| {
            const pid = std.fmt.parseInt(i32, pid_text, 10) catch continue;
            try self.trackChild(pid, parent.pid);
        }
    }
    fn appendMacOSChildren(
        self: *Tracker,
        parent: TrackedProcess,
    ) !void {
        if (comptime builtin.os.tag != .macos) return error.ProcessTreeUnsupported;
        if (!try self.parentIdentityMatches(parent)) return;
        const count = Darwin.proc_listchildpids(
            parent.pid,
            self.macos_child_buffer.ptr,
            @intCast(self.macos_child_buffer.len * @sizeOf(i32)),
        );
        if (count <= 0) return;
        const child_count = @min(
            @as(usize, @intCast(count)),
            self.macos_child_buffer.len,
        );
        if (!try self.parentIdentityMatches(parent)) return;
        for (self.macos_child_buffer[0..child_count]) |pid| {
            if (pid > 0) try self.trackChild(pid, parent.pid);
        }
    }
    fn parentIdentityMatches(self: *Tracker, parent: TrackedProcess) !bool {
        const snapshot = captureSnapshot(self.alloc, parent.pid) catch |err| switch (err) {
            error.ProcessNotFound => return false,
            else => return err,
        };
        return parent.identity.eql(snapshot.identity);
    }
    fn trackChild(
        self: *Tracker,
        pid: i32,
        expected_parent_pid: i32,
    ) !void {
        const snapshot = captureSnapshot(self.alloc, pid) catch |err| switch (err) {
            error.ProcessNotFound => return,
            else => return err,
        };
        if (!snapshotBelongsToParent(snapshot, expected_parent_pid)) return;
        if (self.root) |root| {
            if (root.pid == pid and root.identity.eql(snapshot.identity)) return;
        }
        for (self.processes.items) |*process| {
            if (process.pid != pid) continue;
            process.identity = snapshot.identity;
            return;
        }
        try self.processes.append(self.alloc, .{
            .pid = pid,
            .identity = snapshot.identity,
        });
    }
    fn trackLineageProcess(self: *Tracker, pid: i32) !bool {
        const snapshot = captureSnapshot(self.alloc, pid) catch return false;
        if (!couldBelongByStart(
            self.macos_root_started_at_us,
            snapshot.started_at_us,
        )) return false;
        const parent_unique_id = snapshot.parent_unique_id orelse return false;
        if (!self.containsMacOSUniqueId(parent_unique_id) and
            !try self.processHasBoundWitness(pid))
        {
            return false;
        }
        if (self.root) |root| {
            if (root.pid == pid and root.identity.eql(snapshot.identity)) return false;
        }
        for (self.processes.items) |*process| {
            if (process.pid != pid) continue;
            if (process.identity.eql(snapshot.identity)) return false;
            process.identity = snapshot.identity;
            return true;
        }
        try self.processes.append(self.alloc, .{
            .pid = pid,
            .identity = snapshot.identity,
        });
        return true;
    }
    fn processHasBoundWitness(self: *Tracker, pid: i32) !bool {
        if (comptime builtin.os.tag != .macos) return false;
        const expected = self.darwin_process_witness orelse return false;
        const fd = self.darwin_process_witness_fd orelse return false;
        const actual = captureDarwinPipeIdentity(pid, fd) catch return false;
        return expected.eql(actual);
    }
    fn containsMacOSUniqueId(self: *Tracker, unique_id: u64) bool {
        if (self.root) |root| {
            if (identityHasMacOSUniqueId(root.identity, unique_id)) return true;
        }
        for (self.processes.items) |process| {
            if (identityHasMacOSUniqueId(process.identity, unique_id)) return true;
        }
        return false;
    }
};

fn identityHasMacOSUniqueId(identity: Identity, unique_id: u64) bool {
    return switch (identity) {
        .macos_unique_id => |actual| actual == unique_id,
        else => false,
    };
}

fn setCloseOnExec(fd: std.posix.fd_t) !void {
    while (true) switch (std.posix.errno(std.posix.system.fcntl(
        fd,
        std.posix.F.SETFD,
        @as(usize, std.posix.FD_CLOEXEC),
    ))) {
        .SUCCESS => return,
        .INTR => continue,
        else => return error.FileControlFailed,
    };
}

fn closeFd(fd: std.posix.fd_t) void {
    switch (std.posix.errno(std.posix.system.close(fd))) {
        .SUCCESS, .INTR => {},
        else => {},
    }
}

fn captureDarwinPipeIdentity(
    pid: i32,
    fd: std.posix.fd_t,
) !DarwinPipeIdentity {
    if (comptime builtin.os.tag != .macos) return error.ProcessTreeUnsupported;
    var info: Darwin.PipeFdInfo = undefined;
    const read_len = Darwin.proc_pidfdinfo(
        pid,
        fd,
        Darwin.proc_pid_fd_pipe_info,
        &info,
        @sizeOf(Darwin.PipeFdInfo),
    );
    if (read_len == 0) return error.ProcessNotFound;
    if (read_len != @sizeOf(Darwin.PipeFdInfo)) {
        return error.ProcessIdentityUnavailable;
    }
    return .{
        .handle = info.pipeinfo.pipe_handle,
        .peer_handle = info.pipeinfo.pipe_peerhandle,
    };
}

fn couldBelongByStart(root_started_at_us: ?u64, candidate_started_at_us: ?u64) bool {
    const root = root_started_at_us orelse return true;
    const candidate = candidate_started_at_us orelse return false;
    return candidate >= root;
}

fn darwinStartTimeUs(seconds: u64, microseconds: u64) u64 {
    const scaled = @mulWithOverflow(seconds, @as(u64, std.time.us_per_s));
    if (scaled[1] != 0) return std.math.maxInt(u64);
    const total = @addWithOverflow(scaled[0], microseconds);
    return if (total[1] == 0) total[0] else std.math.maxInt(u64);
}

fn shouldTraverseParent(expected: Identity, actual: Identity) bool {
    return expected.eql(actual);
}

fn snapshotBelongsToParent(
    snapshot: ProcessSnapshot,
    expected_parent_pid: i32,
) bool {
    return snapshot.parent_pid == expected_parent_pid;
}

fn shouldSignalProcess(
    process_group: ?i32,
    preserved_group: ?i32,
) bool {
    const preserved = preserved_group orelse return true;
    const actual = process_group orelse return false;
    return actual != preserved;
}

fn inspectProcessGroup(pid: i32) ProcessGroupState {
    if (comptime builtin.os.tag == .windows) {
        return .unavailable;
    }
    const process_group = getpgid(pid);
    if (process_group >= 0) return .{ .found = process_group };
    return switch (std.c.errno(process_group)) {
        .SRCH => .vanished,
        else => .unavailable,
    };
}

extern "c" fn getpgid(pid: i32) i32;

fn inspectSession(pid: i32) SessionState {
    if (comptime builtin.os.tag == .windows) {
        return .unavailable;
    }
    const session = getsid(pid);
    if (session >= 0) return .{ .found = session };
    return switch (std.c.errno(session)) {
        .SRCH => .vanished,
        else => .unavailable,
    };
}

extern "c" fn getsid(pid: i32) i32;

fn readLinuxChildrenFile(file: std.Io.File, buffer: []u8) !usize {
    if (comptime builtin.os.tag != .linux) return error.ProcessTreeUnsupported;
    while (true) {
        const result = std.posix.system.read(file.handle, buffer.ptr, buffer.len);
        switch (std.posix.errno(result)) {
            .SUCCESS => return @intCast(result),
            .INTR => continue,
            .SRCH, .NOENT => return error.ProcessNotFound,
            else => return error.ProcessTreeInspectionFailed,
        }
    }
}

fn openLinuxProcDir(path: []const u8) !?std.Io.Dir {
    if (comptime builtin.os.tag != .linux) return error.ProcessTreeUnsupported;
    const fd = std.posix.openat(std.posix.AT.FDCWD, path, .{
        .ACCMODE = .RDONLY,
        .NOFOLLOW = true,
        .DIRECTORY = true,
        .CLOEXEC = true,
    }, 0) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    return .{ .handle = fd };
}

fn openLinuxProcFile(path: []const u8) !?std.Io.File {
    if (comptime builtin.os.tag != .linux) return error.ProcessTreeUnsupported;
    const fd = std.posix.openat(std.posix.AT.FDCWD, path, .{
        .ACCMODE = .RDONLY,
        .NOFOLLOW = true,
        .CLOEXEC = true,
    }, 0) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    return .{
        .handle = fd,
        .flags = .{ .nonblocking = false },
    };
}

fn captureSnapshot(alloc: Allocator, pid: i32) !ProcessSnapshot {
    return switch (builtin.os.tag) {
        .linux => try captureLinuxSnapshot(alloc, pid),
        .macos => try captureMacOSSnapshot(pid),
        else => error.ProcessTreeUnsupported,
    };
}

fn captureLinuxSnapshot(alloc: Allocator, pid: i32) !ProcessSnapshot {
    if (comptime builtin.os.tag != .linux) return error.ProcessTreeUnsupported;
    const path = try std.fmt.allocPrint(alloc, "/proc/{d}/stat", .{pid});
    defer alloc.free(path);
    var file = (try openLinuxProcFile(path)) orelse return error.ProcessNotFound;
    defer file.close(io_mod.getIo());
    var buffer: [4096]u8 = undefined;
    const read_len = try readLinuxProcFile(file, &buffer);
    const stat = buffer[0..read_len];
    const close_paren = std.mem.lastIndexOfScalar(u8, stat, ')') orelse
        return error.ProcessIdentityUnavailable;
    var fields = std.mem.tokenizeScalar(u8, stat[close_paren + 1 ..], ' ');
    var field_number: usize = 3;
    var parent_pid: ?i32 = null;
    var zombie = false;
    while (fields.next()) |field| : (field_number += 1) {
        if (field_number == 3) zombie = field.len == 1 and linuxStateHasExited(field[0]);
        if (field_number == 4) {
            parent_pid = std.fmt.parseInt(i32, field, 10) catch
                return error.ProcessIdentityUnavailable;
        }
        if (field_number == 22) {
            const start_ticks = std.fmt.parseUnsigned(u64, field, 10) catch
                return error.ProcessIdentityUnavailable;
            return .{
                .identity = .{ .linux_start_ticks = start_ticks },
                .parent_pid = parent_pid orelse
                    return error.ProcessIdentityUnavailable,
                .zombie = zombie,
            };
        }
    }
    return error.ProcessIdentityUnavailable;
}

fn readLinuxProcFile(file: std.Io.File, buffer: []u8) !usize {
    if (comptime builtin.os.tag != .linux) return error.ProcessTreeUnsupported;
    while (true) {
        const result = std.posix.system.read(file.handle, buffer.ptr, buffer.len);
        switch (std.posix.errno(result)) {
            .SUCCESS => {
                const read_len: usize = @intCast(result);
                if (read_len == 0) return error.ProcessNotFound;
                return read_len;
            },
            .INTR => continue,
            .SRCH => return error.ProcessNotFound,
            else => return error.ProcessIdentityUnavailable,
        }
    }
}

fn captureMacOSSnapshot(pid: i32) !ProcessSnapshot {
    if (comptime builtin.os.tag != .macos) return error.ProcessTreeUnsupported;
    var unique: Darwin.ProcUniqueIdentifierInfo = undefined;
    const unique_len = Darwin.proc_pidinfo(
        pid,
        Darwin.proc_pid_unique_identifier_info,
        0,
        &unique,
        @sizeOf(Darwin.ProcUniqueIdentifierInfo),
    );
    if (unique_len == 0) return error.ProcessNotFound;
    if (unique_len != @sizeOf(Darwin.ProcUniqueIdentifierInfo)) {
        return error.ProcessIdentityUnavailable;
    }
    var info: Darwin.ProcBsdInfo = undefined;
    const read_len = Darwin.proc_pidinfo(
        pid,
        3,
        0,
        &info,
        @sizeOf(Darwin.ProcBsdInfo),
    );
    if (read_len == 0) return error.ProcessNotFound;
    if (read_len != @sizeOf(Darwin.ProcBsdInfo)) {
        return error.ProcessIdentityUnavailable;
    }
    return .{
        .identity = .{ .macos_unique_id = unique.p_uniqueid },
        .parent_pid = @intCast(info.pbi_ppid),
        .parent_unique_id = unique.p_puniqueid,
        .started_at_us = darwinStartTimeUs(
            info.pbi_start_tvsec,
            info.pbi_start_tvusec,
        ),
        .zombie = info.pbi_status == Darwin.process_status_zombie,
    };
}

pub const ChildEnd = union(enum) {
    exited: u8,
    signaled: u32,
};

extern "c" fn waitid(id_type: c_uint, id: c_uint, info: *std.c.siginfo_t, options: c_int) c_int;

const wait_for_pid: c_uint = 1;
const wait_no_hang: c_int = 0x1;
const wait_exited: c_int = 0x4;
const wait_leave_waitable: c_int = if (builtin.target.os.tag == .linux) 0x1000000 else 0x20;
const child_exited_code: i32 = 1;
const child_killed_code: i32 = 2;
const child_dumped_code: i32 = 3;
const running_check_first_step_ms: i64 = 1;
const running_check_max_step_ms: i64 = 50;

fn reportsExit(code: i32) bool {
    return code == child_exited_code or code == child_killed_code or code == child_dumped_code;
}

pub fn waitUntilExitedUncollected(pid: std.posix.pid_t) !ChildEnd {
    if (comptime builtin.target.os.tag != .linux and builtin.target.os.tag != .macos) {
        return error.ProcessTreeUnsupported;
    }
    if (pid <= 0) return error.WaitForChildFailed;
    var info: std.c.siginfo_t = undefined;
    while (true) {
        @memset(std.mem.asBytes(&info), 0);
        const result = waitid(wait_for_pid, @intCast(pid), &info, wait_exited | wait_leave_waitable);
        switch (std.c.errno(result)) {
            .SUCCESS => if (reportsExit(info.code)) break,
            .INTR => continue,
            else => return error.WaitForChildFailed,
        }
        waitWhileStopped(pid);
    }
    const status: u32 = @bitCast(switch (builtin.target.os.tag) {
        .linux => info.fields.common.second.sigchld.status,
        else => info.status,
    });
    if (info.code == child_exited_code) return .{ .exited = @truncate(status) };
    return .{ .signaled = status };
}

fn waitWhileStopped(pid: std.posix.pid_t) void {
    var step_ms = running_check_first_step_ms;
    while (childIsRunning(pid)) {
        io_mod.sleep(@intCast(step_ms * std.time.ns_per_ms));
        step_ms = @min(step_ms * 2, running_check_max_step_ms);
    }
}

pub fn childHeldUntilCollected(pid: std.posix.pid_t) bool {
    if (comptime builtin.target.os.tag != .linux and builtin.target.os.tag != .macos) return false;
    if (kernelCollectsExitedChildren()) return false;
    return peekChild(pid) != .none;
}

pub fn kernelCollectsExitedChildren() bool {
    if (comptime builtin.target.os.tag != .linux and builtin.target.os.tag != .macos) return false;
    var current: std.posix.Sigaction = undefined;
    std.posix.sigaction(std.posix.SIG.CHLD, null, &current);
    return actionCollectsExitedChildren(current);
}

fn actionCollectsExitedChildren(action: std.posix.Sigaction) bool {
    if (action.handler.handler == std.posix.SIG.IGN) return true;
    return action.flags & std.posix.SA.NOCLDWAIT != 0;
}

pub fn exitedChildIsUncollected(pid: std.posix.pid_t) bool {
    return peekChild(pid) == .exited;
}

pub fn childIsRunning(pid: std.posix.pid_t) bool {
    return peekChild(pid) == .running;
}

const ChildPeek = enum {
    running,
    exited,
    none,
};

fn peekChild(pid: std.posix.pid_t) ChildPeek {
    if (comptime builtin.target.os.tag != .linux and builtin.target.os.tag != .macos) return .none;
    if (pid <= 0) return .none;
    var info: std.c.siginfo_t = undefined;
    while (true) {
        @memset(std.mem.asBytes(&info), 0);
        const result = waitid(wait_for_pid, @intCast(pid), &info, wait_exited | wait_leave_waitable | wait_no_hang);
        switch (std.c.errno(result)) {
            .SUCCESS => break,
            .INTR => continue,
            else => return .none,
        }
    }
    const reported = switch (builtin.target.os.tag) {
        .linux => info.fields.common.first.piduid.pid,
        else => info.pid,
    };
    if (reported == 0) return .running;
    if (reported != pid) return .none;
    return if (reportsExit(info.code)) .exited else .running;
}

const ReapOutcome = enum {
    exited,
    running,
    unavailable,
};

const SystemReapWaiter = struct {
    fn waitpid(_: *SystemReapWaiter, pid: i32, status: *c_int) ReapOutcome {
        const waited = std.c.waitpid(pid, status, std.c.W.NOHANG);
        return switch (std.c.errno(waited)) {
            .SUCCESS => if (waited == pid) .exited else .running,
            .INTR => .running,
            else => .unavailable,
        };
    }
};

pub fn processIsAlive(alloc: Allocator, pid: i32) !bool {
    const snapshot = captureSnapshot(alloc, pid) catch |err| switch (err) {
        error.ProcessNotFound => return false,
        else => return err,
    };
    return snapshotIsAlive(snapshot);
}

pub fn linuxStateHasExited(state: u8) bool {
    return switch (state) {
        'Z', 'X', 'x' => true,
        else => false,
    };
}

fn snapshotIsAlive(snapshot: ProcessSnapshot) bool {
    return !snapshot.zombie;
}

const Darwin = struct {
    const proc_pid_unique_identifier_info: c_int = 17;
    const proc_pid_fd_pipe_info: c_int = 6;
    const process_status_zombie: u32 = 5;
    const ProcFileInfo = extern struct {
        fi_openflags: u32,
        fi_status: u32,
        fi_offset: i64,
        fi_type: i32,
        fi_guardflags: u32,
    };
    const VinfoStat = extern struct {
        vst_dev: u32,
        vst_mode: u16,
        vst_nlink: u16,
        vst_ino: u64,
        vst_uid: u32,
        vst_gid: u32,
        vst_atime: i64,
        vst_atimensec: i64,
        vst_mtime: i64,
        vst_mtimensec: i64,
        vst_ctime: i64,
        vst_ctimensec: i64,
        vst_birthtime: i64,
        vst_birthtimensec: i64,
        vst_size: i64,
        vst_blocks: i64,
        vst_blksize: i32,
        vst_flags: u32,
        vst_gen: u32,
        vst_rdev: u32,
        vst_qspare: [2]i64,
    };
    const PipeInfo = extern struct {
        pipe_stat: VinfoStat,
        pipe_handle: u64,
        pipe_peerhandle: u64,
        pipe_status: i32,
        rfu_1: i32,
    };
    const PipeFdInfo = extern struct {
        pfi: ProcFileInfo,
        pipeinfo: PipeInfo,
    };
    const ProcUniqueIdentifierInfo = extern struct {
        p_uuid: [16]u8,
        p_uniqueid: u64,
        p_puniqueid: u64,
        p_idversion: i32,
        p_orig_ppidversion: i32,
        p_reserve2: u64,
        p_reserve3: u64,
    };
    const ProcBsdInfo = extern struct {
        pbi_flags: u32,
        pbi_status: u32,
        pbi_xstatus: u32,
        pbi_pid: u32,
        pbi_ppid: u32,
        pbi_uid: u32,
        pbi_gid: u32,
        pbi_ruid: u32,
        pbi_rgid: u32,
        pbi_svuid: u32,
        pbi_svgid: u32,
        rfu_1: u32,
        pbi_comm: [16]u8,
        pbi_name: [32]u8,
        pbi_nfiles: u32,
        pbi_pgid: u32,
        pbi_pjobc: u32,
        e_tdev: u32,
        e_tpgid: u32,
        pbi_nice: i32,
        pbi_start_tvsec: u64,
        pbi_start_tvusec: u64,
    };
    extern "c" fn proc_listchildpids(
        ppid: c_int,
        buffer: ?*anyopaque,
        buffersize: c_int,
    ) c_int;
    extern "c" fn proc_listallpids(
        buffer: ?*anyopaque,
        buffersize: c_int,
    ) c_int;
    extern "c" fn proc_pidinfo(
        pid: c_int,
        flavor: c_int,
        arg: u64,
        buffer: *anyopaque,
        buffersize: c_int,
    ) c_int;
    extern "c" fn proc_pidfdinfo(
        pid: c_int,
        fd: c_int,
        flavor: c_int,
        buffer: *anyopaque,
        buffersize: c_int,
    ) c_int;
};

test "Linux exited process states include Z X and x" {
    for ([_]struct { state: u8, exited: bool }{
        .{ .state = 'Z', .exited = true },
        .{ .state = 'X', .exited = true },
        .{ .state = 'x', .exited = true },
        .{ .state = 'T', .exited = false },
        .{ .state = 't', .exited = false },
        .{ .state = 'R', .exited = false },
        .{ .state = 'S', .exited = false },
        .{ .state = 'D', .exited = false },
        .{ .state = 'I', .exited = false },
    }) |case| {
        try std.testing.expectEqual(case.exited, linuxStateHasExited(case.state));
    }
}

const FakeReapWaiter = struct {
    exited_pid: i32,
    running_pid: i32,
    asked: [8]i32 = undefined,
    asked_count: usize = 0,

    fn waitpid(self: *FakeReapWaiter, pid: i32, status: *c_int) ReapOutcome {
        self.asked[self.asked_count] = pid;
        self.asked_count += 1;
        status.* = 0;
        if (pid == self.exited_pid) return .exited;
        if (pid == self.running_pid) return .running;
        return .unavailable;
    }
};

test "reapExitedChildren reaps only an exited child, never the root or target" {
    const alloc = std.testing.allocator;
    var tracker = try Tracker.init(alloc);
    defer tracker.deinit();
    const identity: Identity = .{ .linux_start_ticks = 1 };
    tracker.root = .{ .pid = 100, .identity = identity };
    try tracker.processes.appendSlice(alloc, &.{
        .{ .pid = 100, .identity = identity },
        .{ .pid = 200, .identity = identity },
        .{ .pid = 301, .identity = identity },
        .{ .pid = 302, .identity = identity },
        .{ .pid = 303, .identity = identity },
        .{ .pid = 0, .identity = identity },
    });
    var waiter: FakeReapWaiter = .{ .exited_pid = 301, .running_pid = 302 };
    try std.testing.expectEqual(@as(usize, 1), tracker.reapExitedChildrenWith(200, &waiter));
    try std.testing.expectEqualSlices(i32, &.{ 301, 302, 303 }, waiter.asked[0..waiter.asked_count]);
    var left: [6]i32 = undefined;
    for (tracker.processes.items, 0..) |process, index| left[index] = process.pid;
    try std.testing.expectEqualSlices(i32, &.{ 100, 200, 302, 303, 0 }, left[0..tracker.processes.items.len]);
}

test "waitUntilExitedUncollected reports exit and leaves the child for wait" {
    if (comptime builtin.target.os.tag != .linux and builtin.target.os.tag != .macos) return error.SkipZigTest;
    var child = try std.process.spawn(std.testing.io, .{
        .argv = &.{ "/bin/sh", "-c", "exit 7" },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    defer if (child.id != null) child.kill(std.testing.io);
    const pid = child.id.?;
    try std.testing.expectEqual(ChildEnd{ .exited = 7 }, try waitUntilExitedUncollected(pid));
    try std.testing.expect(exitedChildIsUncollected(pid));
    const term = try child.wait(std.testing.io);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 7 }, term);
    try std.testing.expect(!exitedChildIsUncollected(pid));
}

test "waitUntilExitedUncollected rejects non-positive pids" {
    try std.testing.expectError(error.WaitForChildFailed, waitUntilExitedUncollected(0));
    try std.testing.expectError(error.WaitForChildFailed, waitUntilExitedUncollected(-1));
}
