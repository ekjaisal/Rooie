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
const debug_trace = @import("../shared/debug_trace.zig");
const io_mod = @import("../shared/io.zig");
const mcp_contract = @import("mcp_contract.zig");
const docker_run = @import("docker_run.zig");
const operation_control = @import("operation_control.zig");

const Allocator = std.mem.Allocator;
const request_poll_ns: u64 = 5 * std.time.ns_per_ms;
const shutdown_grace_ms: i64 = 1_000;
const termination_grace_ms: i64 = 1_000;

const immediate_drain_ms: i64 = 50;
const cancellation_write_timeout_ms: u32 = 100;
const server_request_write_timeout_ms: u32 = 1_000;

const stderr_head_capacity: usize = 1024;

const stderr_tail_capacity: usize = 3072;

const stderr_eof_grace_ms: i64 = 100;
const diagnostics_settle_ms: i64 = 2 * stderr_eof_grace_ms;

pub const StderrCapture = struct {
    head: [stderr_head_capacity]u8 = undefined,
    head_len: usize = 0,
    tail: [stderr_tail_capacity]u8 = undefined,
    tail_len: usize = 0,
    omitted: bool = false,
    pub fn append(self: *StderrCapture, bytes: []const u8) void {
        const head_take = @min(bytes.len, stderr_head_capacity - self.head_len);
        @memcpy(self.head[self.head_len..][0..head_take], bytes[0..head_take]);
        self.head_len += head_take;
        const rest = bytes[head_take..];
        if (rest.len >= stderr_tail_capacity) {
            self.omitted = self.omitted or self.tail_len > 0 or rest.len > stderr_tail_capacity;
            @memcpy(&self.tail, rest[rest.len - stderr_tail_capacity ..]);
            self.tail_len = stderr_tail_capacity;
            return;
        }
        const overflow = (self.tail_len + rest.len) -| stderr_tail_capacity;
        if (overflow > 0) {
            std.mem.copyForwards(u8, self.tail[0 .. self.tail_len - overflow], self.tail[overflow..self.tail_len]);
            self.tail_len -= overflow;
            self.omitted = true;
        }
        @memcpy(self.tail[self.tail_len..][0..rest.len], rest);
        self.tail_len += rest.len;
    }
    pub fn headSlice(self: *const StderrCapture) []const u8 {
        return self.head[0..self.head_len];
    }
    pub fn tailSlice(self: *const StderrCapture) []const u8 {
        return self.tail[0..self.tail_len];
    }
};

const rejected_output_capacity: usize = 256;

pub const RejectedOutput = struct {
    bytes: [rejected_output_capacity]u8 = undefined,
    len: usize = 0,
    truncated: bool = false,
    fn init(line: []const u8) RejectedOutput {
        var rejected: RejectedOutput = .{
            .len = @min(line.len, rejected_output_capacity),
            .truncated = line.len > rejected_output_capacity,
        };
        @memcpy(rejected.bytes[0..rejected.len], line[0..rejected.len]);
        return rejected;
    }
    pub fn slice(self: *const RejectedOutput) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const ChildDiagnostics = struct {
    term: ?std.process.Child.Term = null,
    stderr: StderrCapture = .{},
    rejected_output: ?RejectedOutput = null,
};

pub const Progress = mcp_contract.Progress;
pub const ProgressSink = mcp_contract.ProgressSink;
pub const NotificationSink = mcp_contract.NotificationSink;
pub const ResponseObserver = mcp_contract.ResponseObserver;
pub const ServerRequestSink = mcp_contract.ServerRequestSink;

pub const ServerRequestWait = struct {
    context: *anyopaque,
    callback: *const fn (*anyopaque) void,
};

pub const RequestOptions = struct {
    timeout_ms: u32,
    deadline: ?std.Io.Clock.Timestamp = null,
    cancel_flag: ?*std.atomic.Value(bool) = null,
    lifecycle_cancel_flag: ?*const std.atomic.Value(bool) = null,
    commit_deadline: ?std.Io.Clock.Timestamp = null,
    commit_cancel_flag: ?*std.atomic.Value(bool) = null,
    progress: ?ProgressSink = null,
    response_observer: ?ResponseObserver = null,
    server_requests: ?ServerRequestSink = null,
    server_request_wait: ?ServerRequestWait = null,
    deadline_gate: ?*operation_control.DeadlineGate = null,
    send_cancellation: bool = true,
    request_started: ?*bool = null,
    purpose: RequestPurpose = .ordinary,
    precommit: ?*mcp_contract.TransportPrecommit = null,
    readiness: ?*RequestReadiness = null,
};

pub const RequestPurpose = enum {
    ordinary,
    subscription,
};

pub const RequestReadiness = struct {
    pub const State = enum(u8) {
        spawned,
        registered,
        committed,
        failed,
        stopped,
    };
    state: std.atomic.Value(State) = .init(.spawned),
    state_mutex: std.Io.Mutex = .init,
    failure: ?anyerror = null,
    registered_event: std.Io.Event = .unset,
    terminal_event: std.Io.Event = .unset,
    pub fn current(self: *const RequestReadiness) State {
        return self.state.load(.acquire);
    }
    pub fn markRegistered(self: *RequestReadiness) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        if (self.state.load(.monotonic) == .spawned) {
            self.state.store(.registered, .release);
        }
        self.state_mutex.unlock(io_mod.getIo());
        self.registered_event.set(io_mod.getIo());
    }
    pub fn markCommitted(self: *RequestReadiness) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        const state = self.state.load(.monotonic);
        if (state == .spawned or state == .registered) {
            self.state.store(.committed, .release);
        }
        self.state_mutex.unlock(io_mod.getIo());
        self.registered_event.set(io_mod.getIo());
        self.terminal_event.set(io_mod.getIo());
    }
    pub fn markFailed(self: *RequestReadiness, err: anyerror) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        const state = self.state.load(.monotonic);
        if (state == .spawned or state == .registered) {
            self.failure = err;
            self.state.store(.failed, .release);
        }
        self.state_mutex.unlock(io_mod.getIo());
        self.registered_event.set(io_mod.getIo());
        self.terminal_event.set(io_mod.getIo());
    }
    pub fn markStopped(self: *RequestReadiness) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        const state = self.state.load(.monotonic);
        if (state == .spawned or state == .registered) {
            self.state.store(.stopped, .release);
        }
        self.state_mutex.unlock(io_mod.getIo());
        self.registered_event.set(io_mod.getIo());
        self.terminal_event.set(io_mod.getIo());
    }
    pub fn waitRegistered(
        self: *RequestReadiness,
        deadline: std.Io.Clock.Timestamp,
        cancel_flag: ?*std.atomic.Value(bool),
    ) !void {
        try waitForReadinessEvent(&self.registered_event, deadline, cancel_flag);
        return self.result(true);
    }
    pub fn waitCommitted(
        self: *RequestReadiness,
        deadline: std.Io.Clock.Timestamp,
        cancel_flag: ?*std.atomic.Value(bool),
    ) !void {
        try waitForReadinessEvent(&self.terminal_event, deadline, cancel_flag);
        return self.result(false);
    }
    fn result(self: *RequestReadiness, registered_is_ready: bool) !void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return switch (self.state.load(.acquire)) {
            .registered => if (registered_is_ready) {} else error.McpSubscriptionNotCommitted,
            .committed => {},
            .failed => self.failure orelse error.McpConnectionClosed,
            .stopped => error.McpConnectionClosed,
            .spawned => error.McpSubscriptionNotRegistered,
        };
    }
};

const ConnectionState = enum {
    running,
    stopping,
    failed,
    stopped,
};

const Pending = struct {
    max_frame_bytes: usize,
    progress: ?ProgressSink,
    purpose: RequestPurpose,
    active_progress_callbacks: usize = 0,
    active_response_callbacks: usize = 0,
    active_server_request_callbacks: usize = 0,
    response_observer: ?ResponseObserver = null,
    server_requests: ?ServerRequestSink = null,
    server_request_wait_required: bool = false,
    server_request_wait_released: bool = false,
    server_request_owner_retired: bool = false,
    write_committed: bool = false,
    response: ?[]u8 = null,
    failure: ?anyerror = null,
    changed: ChangeSignal = .{},
};

const ChangeSignal = struct {
    event: std.Io.Event = .unset,
    fn prepareLocked(self: *ChangeSignal) void {
        self.event.reset();
    }
    fn notifyLocked(self: *ChangeSignal) void {
        self.event.set(io_mod.getIo());
    }
    fn wait(self: *ChangeSignal, deadline: std.Io.Clock.Timestamp) !void {
        self.event.waitTimeout(
            io_mod.getIo(),
            .{ .deadline = deadline },
        ) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => return error.Cancelled,
        };
    }
};

const WritePhase = enum(u8) {
    waiting,
    writing,
    committed,
};

const WriteOutcome = struct {
    phase: WritePhase,
    result: anyerror!void,
};

const WriteControl = enum {
    none,
    cancelled,
    timed_out,
};

const ProgressEvent = struct {
    token: ProgressToken,
    value: Progress,
};

const Inbound = union(enum) {
    response: ResponseId,
    notification: []const u8,
    cancelled: u64,
    progress: ProgressEvent,
    request: struct {
        id: std.json.Value,
        method: []const u8,
    },
};

const ResponseId = union(enum) {
    integer: u64,
    string: []const u8,
};

const ProgressToken = union(enum) {
    integer: u64,
    string: []const u8,
};

const max_queued_stdin_bytes: usize = 16 * 1024 * 1024;

const QueuedWrite = struct {
    bytes: []u8,
    key: ?u64 = null,
    refs: std.atomic.Value(u8) = .init(2),
    committed: std.Io.Event = .unset,
    committed_ready: std.atomic.Value(bool) = .init(false),
    abandoned: std.atomic.Value(bool) = .init(false),
    phase_now: std.atomic.Value(WritePhase) = .init(.waiting),
    committed_phase: WritePhase = .waiting,
    committed_result: anyerror!void = {},

    fn unref(self: *QueuedWrite, dispatcher: *StdioDispatcher) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        const alloc = dispatcher.owner_allocator;
        @memset(self.bytes, 0);
        alloc.free(self.bytes);
        alloc.destroy(self);
    }

    fn commit(self: *QueuedWrite, dispatcher: *StdioDispatcher, phase: WritePhase, result: anyerror!void) void {
        self.committed_phase = phase;
        self.committed_result = result;
        self.phase_now.store(phase, .release);
        self.committed_ready.store(true, .release);
        self.committed.set(io_mod.getIo());
        _ = dispatcher;
    }
};

pub const StdioDispatcher = struct {
    owner_allocator: Allocator,
    shared_allocator: Allocator,
    child: std.process.Child,
    child_id: std.process.Child.Id,
    stdin: ?std.Io.File,
    stdout: ?std.Io.File,
    reader_thread: ?std.Thread = null,
    writer_thread: ?std.Thread = null,
    stderr: ?std.Io.File = null,
    stderr_wake: ?[2]std.posix.fd_t = null,
    stderr_thread: ?std.Thread = null,
    stderr_done: bool = true,
    diagnostics: ChildDiagnostics = .{},
    state_mutex: std.Io.Mutex = .init,
    write_mutex: std.Io.Mutex = .init,
    write_queue_mutex: std.Io.Mutex = .init,
    write_cond: std.Io.Condition = .init,
    write_queue: std.ArrayList(*QueuedWrite) = .empty,
    write_queue_head: usize = 0,
    write_queue_bytes: usize = 0,
    write_queue_closed: bool = false,
    writer_abort: bool = false,
    writer_busy: std.atomic.Value(bool) = .init(false),
    writer_done: bool = false,
    state: ConnectionState = .running,
    reader_done: bool = false,
    pending: std.AutoHashMap(u64, *Pending),
    next_request_id: u64 = 0,
    generation: u64,
    max_frame_bytes: std.atomic.Value(usize),
    docker_cleanup: ?docker_run.Cleanup = null,
    notification_sink: ?NotificationSink = null,
    notification_callback_active: bool = false,
    active_server_request_workers: usize = 0,
    active_users: usize = 0,
    pub fn create(
        owner_allocator: Allocator,
        shared_allocator: Allocator,
        child_value: std.process.Child,
        generation: u64,
        initial_max_frame_bytes: usize,
    ) !*StdioDispatcher {
        var child = child_value;
        const stderr = child.stderr;
        child.stderr = null;
        var stderr_owned = true;
        defer if (stderr_owned) {
            if (stderr) |file| file.close(io_mod.getIo());
        };
        const child_id = child.id orelse return error.McpProcessNotStarted;
        const stdin = child.stdin orelse {
            terminateChild(child_id);
            _ = child.wait(io_mod.getIo()) catch {};
            return error.McpStdinClosed;
        };
        const stdout = child.stdout orelse {
            stdin.close(io_mod.getIo());
            child.stdin = null;
            terminateChild(child_id);
            _ = child.wait(io_mod.getIo()) catch {};
            return error.McpStdoutClosed;
        };
        child.stdin = null;
        child.stdout = null;
        const self = owner_allocator.create(StdioDispatcher) catch |err| {
            stdin.close(io_mod.getIo());
            stdout.close(io_mod.getIo());
            terminateChild(child_id);
            _ = child.wait(io_mod.getIo()) catch {};
            return err;
        };
        self.* = .{
            .owner_allocator = owner_allocator,
            .shared_allocator = shared_allocator,
            .child = child,
            .child_id = child_id,
            .stdin = stdin,
            .stdout = stdout,
            .stderr = stderr,
            .pending = std.AutoHashMap(u64, *Pending).init(shared_allocator),
            .generation = generation,
            .max_frame_bytes = .init(initial_max_frame_bytes),
        };
        stderr_owned = false;
        errdefer {
            self.stopWriter();
            self.closePipes();
            terminateChild(self.child_id);
            self.stopStderrDrain();
            _ = self.child.wait(io_mod.getIo()) catch {};
            self.pending.deinit();
            owner_allocator.destroy(self);
        }
        registerForProcessExit(self);
        errdefer unregisterForProcessExit(self);
        if (self.stderr != null) try self.startStderrDrain();
        self.writer_thread = try std.Thread.spawn(.{}, writerMain, .{self});
        self.reader_thread = try std.Thread.spawn(.{}, readerMain, .{self});
        debug_trace.logf(
            "mcp",
            "stdio dispatcher started generation={d} child={any}",
            .{ generation, child_id },
        );
        return self;
    }
    pub fn deinit(self: *StdioDispatcher) void {
        self.shutdown();
        self.destroy();
    }
    pub fn deinitForced(self: *StdioDispatcher) void {
        self.shutdownForced();
        self.destroy();
    }
    pub fn installDockerCleanup(
        self: *StdioDispatcher,
        cleanup: docker_run.Cleanup,
    ) void {
        std.debug.assert(self.docker_cleanup == null);
        self.docker_cleanup = cleanup;
        requireProcessExitTeardown(self);
    }
    fn destroy(self: *StdioDispatcher) void {
        unregisterForProcessExit(self);
        std.debug.assert(self.docker_cleanup == null);
        std.debug.assert(self.stderr_thread == null and self.stderr == null and self.stderr_wake == null);
        self.stopWriter();
        self.write_queue.deinit(self.owner_allocator);
        self.pending.deinit();
        const owner_allocator = self.owner_allocator;
        owner_allocator.destroy(self);
    }
    pub fn connectionGeneration(self: *const StdioDispatcher) u64 {
        return self.generation;
    }
    pub fn isRunning(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.state == .running;
    }
    pub fn retainPublished(self: *StdioDispatcher) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        self.active_users += 1;
    }
    pub fn releaseUse(self: *StdioDispatcher) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        std.debug.assert(self.active_users > 0);
        self.active_users -= 1;
    }
    pub fn pendingRequestCount(self: *StdioDispatcher) usize {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.pending.count();
    }
    pub fn hasNotificationSink(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.notification_sink != null;
    }
    pub fn reserveRequestId(self: *StdioDispatcher) !u64 {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        if (self.state != .running) return error.McpConnectionClosed;
        const request_id = self.next_request_id;
        self.next_request_id = std.math.add(u64, request_id, 1) catch
            return error.McpRequestIdExhausted;
        return request_id;
    }
    pub fn setNotificationSink(
        self: *StdioDispatcher,
        sink: NotificationSink,
    ) !void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        if (self.state != .running) return error.McpConnectionClosed;
        if (self.notification_sink != null) return error.McpNotificationSinkExists;
        self.notification_sink = sink;
    }
    pub fn clearNotificationSink(self: *StdioDispatcher) void {
        while (true) {
            self.state_mutex.lockUncancelable(io_mod.getIo());
            self.notification_sink = null;
            const drained = !self.notification_callback_active;
            self.state_mutex.unlock(io_mod.getIo());
            if (drained) return;
            io_mod.sleep(request_poll_ns);
        }
    }
    pub fn request(
        self: *StdioDispatcher,
        alloc: Allocator,
        request_id: u64,
        body: []const u8,
        max_frame_bytes: usize,
        options: RequestOptions,
    ) ![]u8 {
        return self.requestInner(
            alloc,
            request_id,
            body,
            max_frame_bytes,
            options,
        ) catch |err| {
            if (options.readiness) |readiness| readiness.markFailed(err);
            return err;
        };
    }
    fn requestInner(
        self: *StdioDispatcher,
        alloc: Allocator,
        request_id: u64,
        body: []const u8,
        max_frame_bytes: usize,
        options: RequestOptions,
    ) ![]u8 {
        if (options.request_started) |started| started.* = false;
        if (cancelRequested(options.cancel_flag) or
            cancelRequested(options.lifecycle_cancel_flag) or
            cancelRequested(options.commit_cancel_flag)) return error.Cancelled;
        const io = io_mod.getIo();
        const deadline = requestDeadline(io, options.timeout_ms, options.deadline);
        const commit_deadline = earlierDeadline(options.commit_deadline, deadline);
        var pending = Pending{
            .max_frame_bytes = max_frame_bytes,
            .progress = options.progress,
            .response_observer = options.response_observer,
            .server_requests = options.server_requests,
            .server_request_wait_required = options.server_request_wait != null,
            .purpose = options.purpose,
        };
        try self.registerPending(request_id, &pending, max_frame_bytes);
        if (options.readiness) |readiness| readiness.markRegistered();
        var registered = true;
        defer if (registered) self.retirePending(request_id, &pending);
        if (options.request_started) |started| started.* = true;
        defer _ = self.dropQueuedWrite(request_id);
        const write_outcome = try self.writeBodyBounded(
            body,
            commit_deadline,
            options.cancel_flag,
            options.lifecycle_cancel_flag,
            options.commit_cancel_flag,
            options.precommit,
            request_id,
            true,
        );
        if (options.request_started) |started| {
            started.* = write_outcome.phase != .waiting;
        }
        var write_control: WriteControl = .none;
        if (write_outcome.phase == .committed) {
            if (options.readiness) |readiness| readiness.markCommitted();
        }
        write_outcome.result catch |err| switch (err) {
            error.Cancelled => write_control = .cancelled,
            error.McpRequestTimedOut => write_control = .timed_out,
            else => {
                if (write_outcome.phase == .waiting) return err;
                self.failConnection(if (err == error.BrokenPipe) error.McpConnectionClosed else err);
                if (self.childMayBeRunning()) terminateChild(self.child_id);
            },
        };
        if (write_outcome.phase == .committed) {
            self.state_mutex.lockUncancelable(io);
            if (self.pending.get(request_id) == &pending) {
                pending.write_committed = true;
            }
            self.state_mutex.unlock(io);
        }
        var connection_tainted = false;
        var server_request_wait_started = false;
        while (true) {
            var response: ?[]u8 = null;
            var failure: ?anyerror = null;
            var send_cancel = false;
            var taint_connection = false;
            var begin_server_request_wait = false;
            self.state_mutex.lockUncancelable(io);
            pending.changed.prepareLocked();
            begin_server_request_wait = !server_request_wait_started and
                pending.active_server_request_callbacks > 0 and
                options.server_request_wait != null;
            const requested_cancel = write_control == .cancelled or
                cancelRequested(options.cancel_flag) or
                cancelRequested(options.lifecycle_cancel_flag);
            const timed_out = write_control == .timed_out or
                requestDeadlineExpired(io, deadline, options.deadline_gate);
            if (requested_cancel or timed_out) {
                if (self.pending.get(request_id) == &pending) {
                    _ = self.pending.remove(request_id);
                    registered = false;
                    if (pending.response) |frame| {
                        self.freeSharedFrame(frame);
                        pending.response = null;
                    }
                    if (self.dropQueuedWrite(request_id)) pending.write_committed = false;
                    send_cancel = pending.write_committed and options.send_cancellation;
                    if (requested_cancel) {
                        debug_trace.logf(
                            "mcp",
                            "cancelling stdio request generation={d} request_id={d} committed={any} caller={any} lifecycle={any}",
                            .{
                                self.generation,
                                request_id,
                                pending.write_committed,
                                cancelRequested(options.cancel_flag),
                                cancelRequested(options.lifecycle_cancel_flag),
                            },
                        );
                    }
                    pending.failure = if (requested_cancel)
                        error.Cancelled
                    else
                        error.McpRequestTimedOut;
                    if (pending.active_progress_callbacks == 0 and
                        pending.active_response_callbacks == 0 and
                        pending.active_server_request_callbacks == 0)
                    {
                        failure = pending.failure;
                    }
                    taint_connection = write_outcome.phase == .writing;
                }
            } else if (pending.response) |frame| {
                if (pending.active_response_callbacks == 0 and
                    pending.active_server_request_callbacks == 0)
                {
                    response = frame;
                    pending.response = null;
                    registered = false;
                }
            } else if (pending.failure) |err| {
                if (pending.active_progress_callbacks == 0 and
                    pending.active_response_callbacks == 0 and
                    pending.active_server_request_callbacks == 0)
                {
                    failure = err;
                    registered = false;
                }
            }
            self.state_mutex.unlock(io);
            if (begin_server_request_wait) {
                server_request_wait_started = true;
                const wait = options.server_request_wait.?;
                wait.callback(wait.context);
                self.state_mutex.lockUncancelable(io);
                pending.server_request_wait_released = true;
                self.state_mutex.unlock(io);
            }
            if (response) |frame| {
                defer self.freeSharedFrame(frame);
                return try alloc.dupe(u8, frame);
            }
            if (taint_connection and !connection_tainted) {
                connection_tainted = true;
                self.failConnection(error.McpWriteInterrupted);
                terminateChild(self.child_id);
            }
            if (send_cancel) {
                self.sendCancellation(request_id, @errorName(pending.failure.?));
            }
            if (failure) |err| return err;
            const change_deadline = pendingChangeDeadline(io, deadline, options);
            try pending.changed.wait(change_deadline);
        }
    }
    pub fn sendNotification(
        self: *StdioDispatcher,
        body: []const u8,
        timeout_ms: u32,
    ) !void {
        return self.sendNotificationWithControl(body, timeout_ms, null, null);
    }
    pub fn sendNotificationWithControl(
        self: *StdioDispatcher,
        body: []const u8,
        timeout_ms: u32,
        operation_deadline: ?std.Io.Clock.Timestamp,
        cancel_flag: ?*std.atomic.Value(bool),
    ) !void {
        return self.sendNotificationWithLifecycleControl(
            body,
            timeout_ms,
            operation_deadline,
            cancel_flag,
            null,
        );
    }
    pub fn sendNotificationWithLifecycleControl(
        self: *StdioDispatcher,
        body: []const u8,
        timeout_ms: u32,
        operation_deadline: ?std.Io.Clock.Timestamp,
        cancel_flag: ?*std.atomic.Value(bool),
        lifecycle_cancel_flag: ?*const std.atomic.Value(bool),
    ) !void {
        const io = io_mod.getIo();
        const deadline = requestDeadline(io, timeout_ms, operation_deadline);
        const outcome = try self.writeBodyBounded(
            body,
            deadline,
            cancel_flag,
            lifecycle_cancel_flag,
            null,
            null,
            null,
            false,
        );
        return outcome.result catch |err| {
            if (outcome.phase == .writing or
                (err != error.McpRequestTimedOut and err != error.Cancelled))
            {
                self.failConnection(err);
                terminateChild(self.child_id);
            }
            return err;
        };
    }
    fn writeBodyBounded(
        self: *StdioDispatcher,
        body: []const u8,
        deadline: std.Io.Clock.Timestamp,
        cancel_flag: ?*std.atomic.Value(bool),
        lifecycle_cancel_flag: ?*const std.atomic.Value(bool),
        commit_cancel_flag: ?*std.atomic.Value(bool),
        precommit: ?*mcp_contract.TransportPrecommit,
        queue_key: ?u64,
        wait_commit: bool,
    ) !WriteOutcome {
        const io = io_mod.getIo();
        if (cancelRequested(cancel_flag) or
            cancelRequested(lifecycle_cancel_flag) or
            cancelRequested(commit_cancel_flag))
        {
            return .{ .phase = .waiting, .result = error.Cancelled };
        }
        if (deadlineExpired(io, deadline)) {
            return .{ .phase = .waiting, .result = error.McpRequestTimedOut };
        }
        var acquired = false;
        if (precommit) |guard| {
            guard.acquire() catch |err| return .{ .phase = .waiting, .result = err };
            acquired = true;
        }
        defer if (acquired) precommit.?.release();
        const item = self.enqueueWrite(body, queue_key) catch |err| {
            if (err == error.McpStdinBackpressure) {
                self.failConnection(error.McpWriteInterrupted);
                if (self.childMayBeRunning()) terminateChild(self.child_id);
                return .{ .phase = .waiting, .result = error.McpWriteInterrupted };
            }
            return .{ .phase = .waiting, .result = err };
        };
        defer item.unref(self);
        if (!wait_commit) return .{ .phase = .committed, .result = {} };
        while (true) {
            if (item.committed_ready.load(.acquire)) {
                return .{ .phase = item.committed_phase, .result = item.committed_result };
            }
            if (cancelRequested(cancel_flag) or
                cancelRequested(lifecycle_cancel_flag) or
                cancelRequested(commit_cancel_flag))
            {
                const phase = self.abandonQueuedWrite(item);
                return .{ .phase = phase, .result = error.Cancelled };
            }
            if (deadlineExpired(io, deadline)) {
                const phase = self.abandonQueuedWrite(item);
                return .{ .phase = phase, .result = error.McpRequestTimedOut };
            }
            const now = std.Io.Clock.Timestamp.now(io, .awake);
            const poll_deadline = now.addDuration(.{ .clock = .awake, .raw = .fromMilliseconds(5) });
            const wait_deadline = if (std.Io.Clock.Timestamp.compare(deadline, .lt, poll_deadline)) deadline else poll_deadline;
            item.committed.waitTimeout(io, .{ .deadline = wait_deadline }) catch |err| switch (err) {
                error.Timeout => {},
                error.Canceled => {
                    const phase = self.abandonQueuedWrite(item);
                    return .{ .phase = phase, .result = error.Cancelled };
                },
            };
        }
    }
    fn enqueueWrite(self: *StdioDispatcher, body: []const u8, key: ?u64) !*QueuedWrite {
        const io = io_mod.getIo();
        const line_len = std.math.add(usize, body.len, 1) catch return error.McpWriteBackpressure;
        self.write_queue_mutex.lockUncancelable(io);
        defer self.write_queue_mutex.unlock(io);
        if (self.write_queue_closed or self.writer_done or self.stdin == null) {
            return error.McpStdinClosed;
        }
        if (self.write_queue_bytes != 0) {
            const next_bytes = std.math.add(usize, self.write_queue_bytes, line_len) catch
                return error.McpStdinBackpressure;
            if (next_bytes > max_queued_stdin_bytes) return error.McpStdinBackpressure;
        }
        const item = try self.owner_allocator.create(QueuedWrite);
        errdefer self.owner_allocator.destroy(item);
        const line = try self.owner_allocator.alloc(u8, line_len);
        errdefer self.owner_allocator.free(line);
        @memcpy(line[0..body.len], body);
        line[body.len] = '\n';
        item.* = .{ .bytes = line, .key = key };
        self.write_queue.append(self.owner_allocator, item) catch |err| {
            self.owner_allocator.free(line);
            self.owner_allocator.destroy(item);
            return err;
        };
        self.write_queue_bytes += line_len;
        self.write_cond.signal(io);
        return item;
    }
    fn abandonQueuedWrite(self: *StdioDispatcher, item: *QueuedWrite) WritePhase {
        const io = io_mod.getIo();
        self.write_queue_mutex.lockUncancelable(io);
        item.abandoned.store(true, .release);
        var removed = false;
        var read = self.write_queue_head;
        var write = self.write_queue_head;
        while (read < self.write_queue.items.len) : (read += 1) {
            const queued = self.write_queue.items[read];
            if (queued == item) {
                self.write_queue_bytes -= queued.bytes.len;
                removed = true;
            } else {
                self.write_queue.items[write] = queued;
                write += 1;
            }
        }
        if (removed) self.write_queue.shrinkRetainingCapacity(write);
        const phase = item.phase_now.load(.acquire);
        self.write_queue_mutex.unlock(io);
        if (removed) item.unref(self);
        return phase;
    }
    fn dropQueuedWrite(self: *StdioDispatcher, key: u64) bool {
        const io = io_mod.getIo();
        self.write_queue_mutex.lockUncancelable(io);
        var removed_any = false;
        var read = self.write_queue_head;
        var write = self.write_queue_head;
        while (read < self.write_queue.items.len) : (read += 1) {
            const item = self.write_queue.items[read];
            if (item.key != null and item.key.? == key) {
                self.write_queue_bytes -= item.bytes.len;
                item.abandoned.store(true, .release);
                item.commit(self, .waiting, error.Cancelled);
                item.unref(self);
                removed_any = true;
            } else {
                self.write_queue.items[write] = item;
                write += 1;
            }
        }
        if (removed_any) self.write_queue.shrinkRetainingCapacity(write);
        self.write_queue_mutex.unlock(io);
        return removed_any;
    }
    fn clearWriteQueueLocked(self: *StdioDispatcher, result: anyerror!void) void {
        while (self.write_queue_head < self.write_queue.items.len) {
            const item = self.write_queue.items[self.write_queue_head];
            self.write_queue_head += 1;
            self.write_queue_bytes -= item.bytes.len;
            item.abandoned.store(true, .release);
            item.commit(self, .waiting, result);
            item.unref(self);
        }
        self.write_queue.clearRetainingCapacity();
        self.write_queue_head = 0;
        self.write_queue_bytes = 0;
    }
    fn finishQueuedWriteBytes(self: *StdioDispatcher, byte_count: usize) void {
        const io = io_mod.getIo();
        self.write_queue_mutex.lockUncancelable(io);
        self.write_queue_bytes -= byte_count;
        self.write_queue_mutex.unlock(io);
    }
    fn writerMain(self: *StdioDispatcher) void {
        const io = io_mod.getIo();
        const file = self.stdin orelse return;
        while (true) {
            self.write_queue_mutex.lockUncancelable(io);
            while (self.write_queue_head == self.write_queue.items.len and
                !self.write_queue_closed and !self.writer_abort)
            {
                self.write_cond.waitUncancelable(io, &self.write_queue_mutex);
            }
            if (self.writer_abort or self.write_queue_head == self.write_queue.items.len) {
                self.write_queue_mutex.unlock(io);
                break;
            }
            const item = self.write_queue.items[self.write_queue_head];
            self.write_queue_head += 1;
            if (self.write_queue_head == self.write_queue.items.len) {
                self.write_queue.clearRetainingCapacity();
                self.write_queue_head = 0;
            }
            self.write_queue_mutex.unlock(io);
            if (item.abandoned.load(.acquire)) {
                self.finishQueuedWriteBytes(item.bytes.len);
                item.commit(self, .waiting, error.Cancelled);
                item.unref(self);
                continue;
            }
            self.write_mutex.lockUncancelable(io);
            self.state_mutex.lockUncancelable(io);
            const running = self.state == .running;
            const stdin_open = self.stdin != null;
            self.state_mutex.unlock(io);
            if (!running or !stdin_open) {
                self.write_mutex.unlock(io);
                self.finishQueuedWriteBytes(item.bytes.len);
                item.commit(self, .waiting, error.McpConnectionClosed);
                item.unref(self);
                continue;
            }
            self.write_queue_mutex.lockUncancelable(io);
            const skip = item.abandoned.load(.acquire) or self.writer_abort;
            if (!skip) item.phase_now.store(.writing, .release);
            self.write_queue_mutex.unlock(io);
            if (skip) {
                self.write_mutex.unlock(io);
                self.finishQueuedWriteBytes(item.bytes.len);
                item.commit(self, .waiting, error.Cancelled);
                item.unref(self);
                continue;
            }
            self.writer_busy.store(true, .release);
            var write_result: anyerror!void = {};
            file.writeStreamingAll(io, item.bytes) catch |err| {
                write_result = err;
            };
            self.writer_busy.store(false, .release);
            self.write_mutex.unlock(io);
            self.finishQueuedWriteBytes(item.bytes.len);
            if (write_result) |_| {
                item.commit(self, .committed, {});
                item.unref(self);
            } else |err| {
                item.commit(self, .writing, err);
                debug_trace.logf(
                    "mcp",
                    "stdio dispatcher write failed generation={d} err={s}",
                    .{ self.generation, @errorName(err) },
                );
                self.failConnection(if (err == error.BrokenPipe) error.McpConnectionClosed else err);
                if (self.childMayBeRunning()) terminateChild(self.child_id);
                self.write_queue_mutex.lockUncancelable(io);
                self.write_queue_closed = true;
                self.clearWriteQueueLocked(error.McpConnectionClosed);
                self.write_queue_mutex.unlock(io);
                item.unref(self);
                break;
            }
        }
        self.write_queue_mutex.lockUncancelable(io);
        self.write_queue_closed = true;
        self.clearWriteQueueLocked(error.McpConnectionClosed);
        self.writer_done = true;
        self.write_cond.broadcast(io);
        self.write_queue_mutex.unlock(io);
        self.state_mutex.lockUncancelable(io);
        if (self.stdin) |stored| {
            if (stored.handle == file.handle) self.stdin = null;
        }
        self.state_mutex.unlock(io);
        file.close(io);
    }
    fn stopWriter(self: *StdioDispatcher) void {
        const io = io_mod.getIo();
        self.write_queue_mutex.lockUncancelable(io);
        self.write_queue_closed = true;
        self.writer_abort = true;
        const busy = self.writer_busy.load(.acquire);
        self.write_cond.broadcast(io);
        self.write_queue_mutex.unlock(io);
        if (busy and self.childMayBeRunning()) terminateChild(self.child_id);
        if (self.writer_thread) |thread| {
            thread.join();
            self.writer_thread = null;
        }
        self.write_queue_mutex.lockUncancelable(io);
        self.clearWriteQueueLocked(error.McpConnectionClosed);
        self.write_queue_mutex.unlock(io);
        self.state_mutex.lockUncancelable(io);
        if (self.stdin) |file| {
            self.stdin = null;
            self.state_mutex.unlock(io);
            file.close(io);
        } else {
            self.state_mutex.unlock(io);
        }
    }
    pub fn shutdown(self: *StdioDispatcher) void {
        self.shutdownWithMode(.graceful);
    }
    fn shutdownForced(self: *StdioDispatcher) void {
        self.shutdownWithMode(.forced);
    }
    pub fn deinitImmediate(self: *StdioDispatcher) void {
        self.shutdownImmediate();
        self.destroy();
    }
    fn shutdownImmediate(self: *StdioDispatcher) void {
        self.shutdownWithMode(.immediate);
    }
    pub fn deinitAbandoned(self: *StdioDispatcher) void {
        self.shutdownWithMode(.abandon);
        self.destroy();
    }
    const ShutdownMode = enum { graceful, forced, immediate, abandon };
    fn shutdownWithMode(self: *StdioDispatcher, mode: ShutdownMode) void {
        var should_join = false;
        self.state_mutex.lockUncancelable(io_mod.getIo());
        switch (self.state) {
            .stopped => {},
            .stopping => should_join = self.reader_thread != null,
            .running, .failed => {
                self.state = .stopping;
                self.failAllLocked(error.McpConnectionClosed);
                should_join = self.reader_thread != null;
            },
        }
        self.state_mutex.unlock(io_mod.getIo());
        self.closeStdin();
        if (!should_join) {
            self.stopWriter();
            self.stopStderrDrain();
            self.markStopped();
            self.runDockerCleanupOnce();
            return;
        }
        if (mode == .graceful) {
            const deadline_ms = std.math.add(
                i64,
                io_mod.milliTimestamp(),
                shutdown_grace_ms,
            ) catch std.math.maxInt(i64);
            while (!self.readerIsDone() and io_mod.milliTimestamp() < deadline_ms) {
                io_mod.sleep(request_poll_ns);
            }
        }
        if (mode == .immediate and !self.readerIsDone()) {
            const deadline_ms = std.math.add(
                i64,
                io_mod.milliTimestamp(),
                immediate_drain_ms,
            ) catch std.math.maxInt(i64);
            while (!self.readerIsDone() and io_mod.milliTimestamp() < deadline_ms) {
                io_mod.sleep(request_poll_ns);
            }
        }
        if ((mode == .graceful or mode == .forced) and self.childMayBeRunning()) {
            debug_trace.logf(
                "mcp",
                "stdio dispatcher requesting child termination generation={d}",
                .{self.generation},
            );
            terminateChildGracefully(self.child_id);
            const deadline_ms = std.math.add(
                i64,
                io_mod.milliTimestamp(),
                termination_grace_ms,
            ) catch std.math.maxInt(i64);
            while (!self.readerIsDone() and io_mod.milliTimestamp() < deadline_ms) {
                io_mod.sleep(request_poll_ns);
            }
        }
        if (self.childMayBeRunning()) {
            debug_trace.logf(
                "mcp",
                "stdio dispatcher forcing child termination generation={d}",
                .{self.generation},
            );
            terminateChild(self.child_id);
        }
        if (self.reader_thread) |thread| {
            thread.join();
            self.reader_thread = null;
        }
        self.stopWriter();
        self.stopStderrDrain();
        while (!self.serverRequestWorkersDone()) io_mod.sleep(request_poll_ns);
        while (!self.usersDone()) io_mod.sleep(request_poll_ns);
        self.stdout = null;
        self.markStopped();
        self.runDockerCleanupOnce();
        debug_trace.logf(
            "mcp",
            "stdio dispatcher stopped generation={d} reader_joined=true",
            .{self.generation},
        );
    }
    fn runDockerCleanupOnce(self: *StdioDispatcher) void {
        var cleanup = self.docker_cleanup orelse return;
        self.docker_cleanup = null;
        defer cleanup.deinit(self.owner_allocator);
        cleanup.run(self.owner_allocator);
    }
    fn registerPending(
        self: *StdioDispatcher,
        request_id: u64,
        pending: *Pending,
        max_frame_bytes: usize,
    ) !void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        if (self.state != .running) return error.McpConnectionClosed;
        if (self.pending.contains(request_id)) return error.McpDuplicateRequestId;
        try self.pending.put(request_id, pending);
        _ = self.max_frame_bytes.fetchMax(max_frame_bytes, .monotonic);
    }
    fn retirePending(
        self: *StdioDispatcher,
        request_id: u64,
        pending: *Pending,
    ) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        if (self.pending.get(request_id) == pending) {
            _ = self.pending.remove(request_id);
        }
        pending.server_request_owner_retired = true;
        pending.server_request_wait_released = true;
        self.state_mutex.unlock(io_mod.getIo());
        while (true) {
            self.state_mutex.lockUncancelable(io_mod.getIo());
            const drained = pending.active_progress_callbacks == 0 and
                pending.active_response_callbacks == 0 and
                pending.active_server_request_callbacks == 0;
            self.state_mutex.unlock(io_mod.getIo());
            if (drained) break;
            io_mod.sleep(request_poll_ns);
        }
        if (pending.response) |frame| {
            self.freeSharedFrame(frame);
            pending.response = null;
        }
    }
    fn sendCancellation(self: *StdioDispatcher, request_id: u64, reason: []const u8) void {
        const body = buildCancellation(self.shared_allocator, request_id, reason) catch |err| {
            debug_trace.logf(
                "mcp",
                "failed to build cancellation generation={d} request_id={d} err={s}",
                .{ self.generation, request_id, @errorName(err) },
            );
            return;
        };
        defer self.shared_allocator.free(body);
        self.sendNotification(body, cancellation_write_timeout_ms) catch |err| {
            debug_trace.logf(
                "mcp",
                "failed to send cancellation generation={d} request_id={d} err={s}",
                .{ self.generation, request_id, @errorName(err) },
            );
        };
    }
    fn readerMain(self: *StdioDispatcher) void {
        defer {
            const stdout = self.stdout;
            if (stdout) |file| file.close(io_mod.getIo());
            self.finishReader();
        }
        const stdout = self.stdout orelse {
            self.failConnection(error.McpStdoutClosed);
            return;
        };
        var read_buf: [4096]u8 = undefined;
        var file_reader = stdout.reader(io_mod.getIo(), &read_buf);
        var terminal_error: ?anyerror = null;
        while (true) {
            const frame = readFrame(
                self.shared_allocator,
                &file_reader.interface,
                &self.max_frame_bytes,
            ) catch |err| {
                terminal_error = err;
                break;
            };
            self.dispatchFrame(frame) catch |err| {
                if (err == error.McpInvalidJson) self.recordRejectedOutput(frame);
                self.freeSharedFrame(frame);
                terminal_error = err;
                break;
            };
        }
        if (self.isStopping()) {
            self.reapChild();
            return;
        }
        self.failConnection(terminal_error orelse error.McpConnectionClosed);
        terminateChild(self.child_id);
        self.reapChild();
        self.awaitStderrEof();
    }
    pub fn hasRejectedOutput(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.diagnostics.rejected_output != null;
    }
    fn recordRejectedOutput(self: *StdioDispatcher, line: []const u8) void {
        const rejected = RejectedOutput.init(line);
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        self.diagnostics.rejected_output = rejected;
    }
    fn reapChild(self: *StdioDispatcher) void {
        const term = self.child.wait(io_mod.getIo()) catch |err| {
            debug_trace.logf(
                "mcp",
                "stdio dispatcher child wait failed generation={d} err={s}",
                .{ self.generation, @errorName(err) },
            );
            return;
        };
        self.state_mutex.lockUncancelable(io_mod.getIo());
        self.diagnostics.term = term;
        self.state_mutex.unlock(io_mod.getIo());
    }
    pub fn childDiagnostics(self: *StdioDispatcher) ChildDiagnostics {
        const deadline_ms = std.math.add(
            i64,
            io_mod.milliTimestamp(),
            diagnostics_settle_ms,
        ) catch std.math.maxInt(i64);
        while (self.diagnosticsPending() and io_mod.milliTimestamp() < deadline_ms) {
            io_mod.sleep(request_poll_ns);
        }
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.diagnostics;
    }
    fn diagnosticsPending(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.state == .failed and !self.reader_done;
    }
    fn childMayBeRunning(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return !self.reader_done and self.diagnostics.term == null;
    }
    fn awaitStderrEof(self: *StdioDispatcher) void {
        const deadline_ms = std.math.add(
            i64,
            io_mod.milliTimestamp(),
            stderr_eof_grace_ms,
        ) catch std.math.maxInt(i64);
        while (!self.stderrDrainDone() and io_mod.milliTimestamp() < deadline_ms) {
            io_mod.sleep(request_poll_ns);
        }
    }
    fn stderrDrainDone(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.stderr_done;
    }
    fn startStderrDrain(self: *StdioDispatcher) !void {
        if (comptime builtin.os.tag == .windows) return;
        self.stderr_wake = try std.Io.Threaded.pipe2(.{ .CLOEXEC = true });
        self.stderr_done = false;
        self.stderr_thread = try std.Thread.spawn(.{}, stderrMain, .{self});
    }
    fn stderrMain(self: *StdioDispatcher) void {
        defer {
            self.state_mutex.lockUncancelable(io_mod.getIo());
            self.stderr_done = true;
            self.state_mutex.unlock(io_mod.getIo());
        }
        if (comptime builtin.os.tag == .windows) return;
        const file = self.stderr orelse return;
        const wake = self.stderr_wake orelse return;
        var fds = [_]std.posix.pollfd{
            .{ .fd = file.handle, .events = std.posix.POLL.IN, .revents = 0 },
            .{ .fd = wake[0], .events = std.posix.POLL.IN, .revents = 0 },
        };
        var buffer: [1024]u8 = undefined;
        while (true) {
            _ = std.posix.poll(&fds, -1) catch |err| {
                logStderrFailure(self.generation, "poll", "err", @errorName(err));
                return;
            };
            if (fds[1].revents != 0) return;
            if (fds[0].revents == 0) continue;
            const count = std.posix.read(file.handle, &buffer) catch |err| switch (err) {
                error.WouldBlock => continue,
                else => {
                    logStderrFailure(self.generation, "read", "err", @errorName(err));
                    return;
                },
            };
            if (count == 0) return;
            self.state_mutex.lockUncancelable(io_mod.getIo());
            self.diagnostics.stderr.append(buffer[0..count]);
            self.state_mutex.unlock(io_mod.getIo());
        }
    }
    fn stopStderrDrain(self: *StdioDispatcher) void {
        if (comptime builtin.os.tag != .windows) {
            if (self.stderr_wake) |wake| {
                if (self.stderr_thread) |thread| {
                    const byte = [_]u8{0};
                    switch (std.posix.errno(std.posix.system.write(wake[1], &byte, byte.len))) {
                        .SUCCESS => {},
                        else => |err| logStderrFailure(self.generation, "wake", "errno", @tagName(err)),
                    }
                    thread.join();
                    self.stderr_thread = null;
                }
                for (wake) |fd| (std.Io.File{ .handle = fd, .flags = .{ .nonblocking = false } }).close(io_mod.getIo());
                self.stderr_wake = null;
            }
        }
        if (self.stderr) |file| file.close(io_mod.getIo());
        self.stderr = null;
    }
    fn logStderrFailure(generation: u64, operation: []const u8, reason_name: []const u8, reason: []const u8) void {
        debug_trace.logf(
            "mcp",
            "stdio dispatcher stderr {s} failed generation={d} {s}={s}",
            .{ operation, generation, reason_name, reason },
        );
    }
    fn dispatchFrame(self: *StdioDispatcher, frame: []u8) !void {
        var parsed = std.json.parseFromSlice(std.json.Value, self.shared_allocator, frame, .{}) catch
            return error.McpInvalidJson;
        defer parsed.deinit();
        const inbound = try classifyInbound(parsed.value);
        switch (inbound) {
            .response => |response_id| {
                const request_id = switch (response_id) {
                    .integer => |value| value,
                    .string => |value| {
                        debug_trace.logf(
                            "mcp",
                            "ignored unknown string response generation={d} request_id={s}",
                            .{ self.generation, value },
                        );
                        self.freeSharedFrame(frame);
                        return;
                    },
                };
                const observer_lease = self.acquireResponseObserver(request_id);
                var observer_error: ?anyerror = null;
                if (observer_lease) |lease| {
                    lease.observer.callback(
                        lease.observer.context,
                        self.shared_allocator,
                        parsed.value,
                    ) catch |err| {
                        observer_error = err;
                    };
                }
                self.state_mutex.lockUncancelable(io_mod.getIo());
                if (observer_lease) |lease| {
                    std.debug.assert(lease.pending.active_response_callbacks > 0);
                    lease.pending.active_response_callbacks -= 1;
                    lease.pending.changed.notifyLocked();
                }
                if (observer_error) |err| {
                    if (self.pending.fetchRemove(request_id)) |entry| {
                        entry.value.failure = err;
                        entry.value.changed.notifyLocked();
                        self.freeSharedFrame(frame);
                        self.state_mutex.unlock(io_mod.getIo());
                        return;
                    }
                }
                if (self.pending.fetchRemove(request_id)) |entry| {
                    const pending = entry.value;
                    if (frame.len > pending.max_frame_bytes) {
                        pending.failure = error.McpResponseFrameTooLarge;
                        pending.changed.notifyLocked();
                        self.freeSharedFrame(frame);
                        self.state_mutex.unlock(io_mod.getIo());
                        self.failConnection(error.McpResponseFrameTooLarge);
                        terminateChild(self.child_id);
                        return;
                    } else {
                        pending.response = frame;
                        pending.changed.notifyLocked();
                    }
                    self.state_mutex.unlock(io_mod.getIo());
                    return;
                }
                self.state_mutex.unlock(io_mod.getIo());
                debug_trace.logf(
                    "mcp",
                    "ignored late or unknown response generation={d} request_id={d}",
                    .{ self.generation, request_id },
                );
            },
            .progress => |progress| {
                const lease = self.acquireProgressSink(progress.token);
                if (lease) |active| {
                    active.sink.callback(active.sink.context, progress.value);
                    self.releaseProgressSink(active.pending);
                    debug_trace.logf(
                        "mcp",
                        "routed server progress generation={d}",
                        .{self.generation},
                    );
                } else {
                    debug_trace.logf(
                        "mcp",
                        "ignored late or unknown progress generation={d}",
                        .{self.generation},
                    );
                }
            },
            .notification => |method| {
                if (self.acquireNotificationSink()) |sink| {
                    sink.callback(sink.context, parsed.value);
                    self.releaseNotificationSink();
                } else {
                    debug_trace.logf(
                        "mcp",
                        "ignored server notification generation={d} method={s}",
                        .{ self.generation, method },
                    );
                }
            },
            .cancelled => |request_id| {
                self.state_mutex.lockUncancelable(io_mod.getIo());
                const pending = self.pending.get(request_id);
                if (pending != null and pending.?.purpose == .subscription) {
                    _ = self.pending.remove(request_id);
                    pending.?.failure = error.McpRequestCancelled;
                    self.state_mutex.unlock(io_mod.getIo());
                    debug_trace.logf(
                        "mcp",
                        "server cancelled subscription generation={d} request_id={d}",
                        .{ self.generation, request_id },
                    );
                } else {
                    self.state_mutex.unlock(io_mod.getIo());
                    debug_trace.logf(
                        "mcp",
                        "ignored unknown or non-subscription server cancellation generation={d} request_id={d}",
                        .{ self.generation, request_id },
                    );
                }
            },
            .request => |server_request| {
                debug_trace.logf(
                    "mcp",
                    "routing server request generation={d} method={s}",
                    .{ self.generation, server_request.method },
                );
                try self.dispatchServerRequest(frame);
                return;
            },
        }
        self.freeSharedFrame(frame);
    }
    fn freeSharedFrame(self: *StdioDispatcher, frame: []u8) void {
        @memset(frame, 0);
        self.shared_allocator.free(frame);
    }
    const ProgressLease = struct {
        pending: *Pending,
        sink: ProgressSink,
    };
    const ResponseObserverLease = struct {
        pending: *Pending,
        observer: ResponseObserver,
    };
    fn acquireResponseObserver(
        self: *StdioDispatcher,
        request_id: u64,
    ) ?ResponseObserverLease {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        const pending = self.pending.get(request_id) orelse return null;
        const observer = pending.response_observer orelse return null;
        pending.active_response_callbacks += 1;
        return .{ .pending = pending, .observer = observer };
    }
    fn acquireNotificationSink(self: *StdioDispatcher) ?NotificationSink {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        const sink = self.notification_sink orelse return null;
        if (self.notification_callback_active) return null;
        self.notification_callback_active = true;
        return sink;
    }
    fn releaseNotificationSink(self: *StdioDispatcher) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        self.notification_callback_active = false;
    }
    fn acquireProgressSink(
        self: *StdioDispatcher,
        token: ProgressToken,
    ) ?ProgressLease {
        const request_id = switch (token) {
            .integer => |value| value,
            .string => return null,
        };
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        const pending = self.pending.get(request_id) orelse return null;
        const sink = pending.progress orelse return null;
        pending.active_progress_callbacks += 1;
        return .{ .pending = pending, .sink = sink };
    }
    fn releaseProgressSink(self: *StdioDispatcher, pending: *Pending) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        std.debug.assert(pending.active_progress_callbacks > 0);
        pending.active_progress_callbacks -= 1;
        pending.changed.notifyLocked();
    }
    const ServerRequestLease = struct {
        pending: *Pending,
        sink: ServerRequestSink,
    };
    const ServerRequestWork = struct {
        dispatcher: *StdioDispatcher,
        frame: []u8,
        lease: ?ServerRequestLease,
        fn run(self: *@This()) void {
            defer {
                self.dispatcher.shared_allocator.free(self.frame);
                self.dispatcher.releaseServerRequestWorker(self.lease);
                self.dispatcher.shared_allocator.destroy(self);
            }
            if (self.lease) |lease| {
                if (!self.dispatcher.waitForServerRequestOwner(lease.pending)) {
                    debug_trace.logf(
                        "mcp",
                        "discarded server request after owner retired generation={d}",
                        .{self.dispatcher.generation},
                    );
                    return;
                }
                lease.sink.callback(
                    lease.sink.context,
                    self.dispatcher.shared_allocator,
                    self.frame,
                ) catch |err| {
                    debug_trace.logf(
                        "mcp",
                        "server request callback failed generation={d} err={s}",
                        .{ self.dispatcher.generation, @errorName(err) },
                    );
                    self.dispatcher.sendServerRequestError(
                        self.frame,
                        -32603,
                        "Server request failed",
                    ) catch {};
                };
                return;
            }
            self.dispatcher.sendServerRequestError(
                self.frame,
                -32601,
                "Method not found",
            ) catch |err| {
                debug_trace.logf(
                    "mcp",
                    "server request rejection failed generation={d} err={s}",
                    .{ self.dispatcher.generation, @errorName(err) },
                );
            };
        }
    };
    fn waitForServerRequestOwner(self: *StdioDispatcher, pending: *Pending) bool {
        while (true) {
            self.state_mutex.lockUncancelable(io_mod.getIo());
            const ready = !pending.server_request_wait_required or
                pending.server_request_wait_released;
            const retired = pending.server_request_owner_retired;
            self.state_mutex.unlock(io_mod.getIo());
            if (retired) return false;
            if (ready) return true;
            io_mod.sleep(request_poll_ns);
        }
    }
    fn dispatchServerRequest(self: *StdioDispatcher, frame: []u8) !void {
        const lease = self.acquireServerRequestLease();
        if (lease) |active| {
            if (active.sink.prepare_callback) |prepare| {
                prepare(active.sink.context, self.shared_allocator, frame) catch |err| {
                    defer {
                        self.freeSharedFrame(frame);
                        self.releaseServerRequestWorker(lease);
                    }
                    debug_trace.logf(
                        "mcp",
                        "server request preparation failed generation={d} err={s}",
                        .{ self.generation, @errorName(err) },
                    );
                    self.sendServerRequestError(
                        frame,
                        -32603,
                        "Server request failed",
                    ) catch {};
                    return;
                };
            }
        }
        const work = self.shared_allocator.create(ServerRequestWork) catch |err| {
            self.releaseServerRequestWorker(lease);
            return err;
        };
        work.* = .{ .dispatcher = self, .frame = frame, .lease = lease };
        const thread = std.Thread.spawn(.{}, ServerRequestWork.run, .{work}) catch |err| {
            self.shared_allocator.destroy(work);
            self.releaseServerRequestWorker(lease);
            return err;
        };
        thread.detach();
    }
    fn acquireServerRequestLease(self: *StdioDispatcher) ?ServerRequestLease {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        var selected: ?ServerRequestLease = null;
        var iterator = self.pending.valueIterator();
        while (iterator.next()) |pending_ptr| {
            const pending = pending_ptr.*;
            const sink = pending.server_requests orelse continue;
            if (selected != null) {
                self.active_server_request_workers += 1;
                return null;
            }
            selected = .{ .pending = pending, .sink = sink };
        }
        if (selected) |lease| {
            lease.pending.active_server_request_callbacks += 1;
            lease.pending.changed.notifyLocked();
        }
        self.active_server_request_workers += 1;
        return selected;
    }
    fn releaseServerRequestWorker(
        self: *StdioDispatcher,
        lease: ?ServerRequestLease,
    ) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        if (lease) |active| {
            std.debug.assert(active.pending.active_server_request_callbacks > 0);
            active.pending.active_server_request_callbacks -= 1;
            active.pending.changed.notifyLocked();
        }
        std.debug.assert(self.active_server_request_workers > 0);
        self.active_server_request_workers -= 1;
    }
    fn serverRequestWorkersDone(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.active_server_request_workers == 0;
    }
    fn usersDone(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.active_users == 0;
    }
    fn sendServerRequestError(
        self: *StdioDispatcher,
        request_frame: []const u8,
        code: i64,
        message: []const u8,
    ) !void {
        var parsed = std.json.parseFromSlice(
            std.json.Value,
            self.shared_allocator,
            request_frame,
            .{ .parse_numbers = false },
        ) catch return error.McpInvalidJson;
        defer parsed.deinit();
        const id = if (parsed.value == .object)
            parsed.value.object.get("id") orelse std.json.Value.null
        else
            std.json.Value.null;
        var response: std.Io.Writer.Allocating = .init(self.shared_allocator);
        defer response.deinit();
        try response.writer.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
        try std.json.Stringify.value(id, .{}, &response.writer);
        try response.writer.print(",\"error\":{{\"code\":{d},\"message\":", .{code});
        try std.json.Stringify.value(message, .{}, &response.writer);
        try response.writer.writeAll("}}");
        try self.sendNotification(response.writer.buffered(), server_request_write_timeout_ms);
    }
    fn failConnection(self: *StdioDispatcher, err: anyerror) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        if (self.state == .stopping or self.state == .stopped) return;
        self.state = .failed;
        self.failAllLocked(err);
        debug_trace.logf(
            "mcp",
            "stdio dispatcher failed generation={d} err={s}",
            .{ self.generation, @errorName(err) },
        );
    }
    fn failAllLocked(self: *StdioDispatcher, err: anyerror) void {
        var iterator = self.pending.valueIterator();
        while (iterator.next()) |pending| {
            pending.*.failure = err;
            pending.*.changed.notifyLocked();
        }
        self.pending.clearRetainingCapacity();
    }
    fn isStopping(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.state == .stopping or self.state == .stopped;
    }
    fn readerIsDone(self: *StdioDispatcher) bool {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        defer self.state_mutex.unlock(io_mod.getIo());
        return self.reader_done;
    }
    fn finishReader(self: *StdioDispatcher) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        self.reader_done = true;
        if (self.state != .stopping) self.state = .failed;
        self.state_mutex.unlock(io_mod.getIo());
    }
    fn markStopped(self: *StdioDispatcher) void {
        self.state_mutex.lockUncancelable(io_mod.getIo());
        self.state = .stopped;
        self.reader_done = true;
        self.state_mutex.unlock(io_mod.getIo());
    }
    fn closeStdin(self: *StdioDispatcher) void {
        const io = io_mod.getIo();
        self.write_queue_mutex.lockUncancelable(io);
        self.write_queue_closed = true;
        const busy = self.writer_busy.load(.acquire);
        self.write_cond.broadcast(io);
        self.write_queue_mutex.unlock(io);
        if (busy and self.childMayBeRunning()) {
            debug_trace.logf(
                "mcp",
                "stdio dispatcher interrupting active writer generation={d}",
                .{self.generation},
            );
            terminateChild(self.child_id);
        }
    }
    fn closePipes(self: *StdioDispatcher) void {
        const io = io_mod.getIo();
        if (self.stdin) |stdin| stdin.close(io);
        self.stdin = null;
        if (self.stdout) |stdout| stdout.close(io);
        self.stdout = null;
    }
};

fn waitForWriteDeadline(deadline: std.Io.Clock.Timestamp) anyerror!void {
    try deadline.wait(io_mod.getIo());
}

fn waitForWriteCancellation(cancel_flag: *const std.atomic.Value(bool)) anyerror!void {
    while (!cancel_flag.load(.seq_cst)) {
        try io_mod.getIo().sleep(.fromMilliseconds(5), .awake);
    }
}

fn requestDeadline(
    io: std.Io,
    timeout_ms: u32,
    outer_deadline: ?std.Io.Clock.Timestamp,
) std.Io.Clock.Timestamp {
    const local_deadline = std.Io.Clock.Timestamp.fromNow(io, .{
        .clock = .awake,
        .raw = .fromMilliseconds(timeout_ms),
    });
    const outer = outer_deadline orelse return local_deadline;
    return if (std.Io.Clock.Timestamp.compare(outer, .lt, local_deadline))
        outer
    else
        local_deadline;
}

fn pendingChangeDeadline(
    io: std.Io,
    deadline: std.Io.Clock.Timestamp,
    options: RequestOptions,
) std.Io.Clock.Timestamp {
    if (!pendingNeedsControlPolling(options)) return deadline;
    const control_poll_deadline = std.Io.Clock.Timestamp.fromNow(io, .{
        .clock = .awake,
        .raw = .fromNanoseconds(request_poll_ns),
    });
    return earlierDeadline(control_poll_deadline, deadline);
}

fn pendingNeedsControlPolling(options: RequestOptions) bool {
    return options.cancel_flag != null or
        options.lifecycle_cancel_flag != null or
        options.deadline_gate != null;
}

fn earlierDeadline(
    requested: ?std.Io.Clock.Timestamp,
    fallback: std.Io.Clock.Timestamp,
) std.Io.Clock.Timestamp {
    const candidate = requested orelse return fallback;
    return if (std.Io.Clock.Timestamp.compare(candidate, .lt, fallback))
        candidate
    else
        fallback;
}

fn waitForReadinessEvent(
    event: *std.Io.Event,
    deadline: std.Io.Clock.Timestamp,
    cancel_flag: ?*std.atomic.Value(bool),
) !void {
    if (cancelRequested(cancel_flag)) return error.Cancelled;
    event.waitTimeout(io_mod.getIo(), .{ .deadline = deadline }) catch |err| switch (err) {
        error.Timeout => return if (cancelRequested(cancel_flag))
            error.Cancelled
        else
            error.McpRequestTimedOut,
        else => return err,
    };
    if (cancelRequested(cancel_flag)) return error.Cancelled;
}

fn deadlineExpired(io: std.Io, deadline: std.Io.Clock.Timestamp) bool {
    const now = std.Io.Clock.Timestamp.now(io, .awake);
    return !std.Io.Clock.Timestamp.compare(now, .lt, deadline);
}

fn requestDeadlineExpired(
    io: std.Io,
    deadline: std.Io.Clock.Timestamp,
    gate: ?*const operation_control.DeadlineGate,
) bool {
    const active = gate orelse return deadlineExpired(io, deadline);
    const now = std.Io.Clock.Timestamp.now(io, .awake);
    const now_ms = @divFloor(now.raw.nanoseconds, std.time.ns_per_ms);
    return active.expired(std.math.cast(i64, now_ms) orelse std.math.maxInt(i64));
}

fn buildCancellation(
    alloc: Allocator,
    request_id: u64,
    reason: []const u8,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll(
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":",
    );
    try out.writer.print("{d}", .{request_id});
    try out.writer.writeAll(",\"reason\":");
    try std.json.Stringify.value(reason, .{}, &out.writer);
    try out.writer.writeAll("}}");
    return try out.toOwnedSlice();
}

fn cancelRequested(flag: ?*const std.atomic.Value(bool)) bool {
    return if (flag) |value| value.load(.seq_cst) else false;
}

fn readFrame(
    alloc: Allocator,
    reader: *std.Io.Reader,
    max_frame_bytes: *const std.atomic.Value(usize),
) ![]u8 {
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(alloc);
    while (true) {
        var byte_buf: [1]u8 = undefined;
        const count = try reader.readSliceShort(&byte_buf);
        if (count == 0) {
            if (line.items.len == 0) return error.McpConnectionClosed;
            return error.McpIncompleteBody;
        }
        if (byte_buf[0] != '\n') {
            if (line.items.len >= max_frame_bytes.load(.monotonic)) {
                return error.McpResponseFrameTooLarge;
            }
            try line.append(alloc, byte_buf[0]);
            continue;
        }
        line.shrinkRetainingCapacity(std.mem.trimEnd(u8, line.items, "\r").len);
        if (line.items.len == 0) continue;
        return try line.toOwnedSlice(alloc);
    }
}

fn classifyInbound(value: std.json.Value) !Inbound {
    if (value != .object) return error.McpInvalidJson;
    const object = value.object;
    const method_value = object.get("method");
    const id_value = object.get("id");
    if (method_value) |method| {
        if (method != .string) return error.McpInvalidJson;
        if (id_value) |id| return .{ .request = .{ .id = id, .method = method.string } };
        if (std.mem.eql(u8, method.string, "notifications/progress")) {
            const params = object.get("params") orelse return error.McpInvalidProgress;
            return .{ .progress = try parseProgress(params) };
        }
        if (std.mem.eql(u8, method.string, "notifications/cancelled")) {
            if (parseCancelledRequestId(object.get("params"))) |request_id| {
                return .{ .cancelled = request_id };
            }
        }
        return .{ .notification = method.string };
    }
    try mcp_contract.validateJsonRpcResponseEnvelope(value);
    const id = id_value orelse return error.McpInvalidJson;
    return switch (id) {
        .integer => |number| .{ .response = .{
            .integer = std.math.cast(u64, number) orelse
                return error.McpUnsupportedResponseId,
        } },
        .string => |text| .{ .response = .{ .string = text } },
        else => error.McpUnsupportedResponseId,
    };
}

fn parseCancelledRequestId(params_value: ?std.json.Value) ?u64 {
    const params = params_value orelse return null;
    if (params != .object) return null;
    const request_id = params.object.get("requestId") orelse return null;
    if (request_id != .integer) return null;
    return std.math.cast(u64, request_id.integer);
}

fn parseProgress(value: std.json.Value) !ProgressEvent {
    if (value != .object) return error.McpInvalidProgress;
    const token_value = value.object.get("progressToken") orelse
        return error.McpInvalidProgress;
    const token: ProgressToken = switch (token_value) {
        .integer => |number| .{ .integer = std.math.cast(u64, number) orelse
            return error.McpInvalidProgress },
        .string => |text| .{ .string = text },
        else => return error.McpInvalidProgress,
    };
    const progress_value = value.object.get("progress") orelse
        return error.McpInvalidProgress;
    const progress = try jsonNumber(progress_value);
    const total = if (value.object.get("total")) |total_value|
        try jsonNumber(total_value)
    else
        null;
    const message = if (value.object.get("message")) |message_value| switch (message_value) {
        .string => |text| text,
        else => return error.McpInvalidProgress,
    } else null;
    return .{ .token = token, .value = .{
        .progress = progress,
        .total = total,
        .message = message,
    } };
}

fn jsonNumber(value: std.json.Value) !f64 {
    return switch (value) {
        .integer => |number| @floatFromInt(number),
        .float => |number| number,
        else => error.McpInvalidProgress,
    };
}

fn terminateChild(child_id: std.process.Child.Id) void {
    switch (builtin.os.tag) {
        .windows => {
            const windows = std.os.windows;
            switch (windows.ntdll.NtTerminateProcess(child_id, @enumFromInt(1))) {
                .SUCCESS, .PROCESS_IS_TERMINATING, .ACCESS_DENIED => {},
                else => |status| debug_trace.logf(
                    "mcp",
                    "failed to terminate stdio child status={any}",
                    .{status},
                ),
            }
        },
        else => std.posix.kill(-child_id, .KILL) catch |group_err| {
            std.posix.kill(child_id, .KILL) catch |child_err| switch (child_err) {
                error.ProcessNotFound => {},
                else => debug_trace.logf(
                    "mcp",
                    "failed to terminate stdio child pid={d} group_err={s} child_err={s}",
                    .{ child_id, @errorName(group_err), @errorName(child_err) },
                ),
            };
        },
    }
}

fn terminateChildGracefully(child_id: std.process.Child.Id) void {
    switch (builtin.os.tag) {
        .windows => terminateChild(child_id),
        else => std.posix.kill(child_id, .TERM) catch |err| switch (err) {
            error.ProcessNotFound => {},
            else => debug_trace.logf(
                "mcp",
                "failed to request stdio child termination pid={d} err={s}",
                .{ child_id, @errorName(err) },
            ),
        },
    }
}

const ProcessExitKills = struct {
    mutex: std.Io.Mutex = .init,
    entries: [capacity]Entry = undefined,
    len: usize = 0,
    launching: usize = 0,
    overflowed: bool = false,
    closed: bool = false,
    const capacity = 64;
    const Entry = struct {
        dispatcher: *StdioDispatcher,
        needs_teardown: bool = false,
    };
};

var process_exit_kills: ProcessExitKills = .{};

const process_exit_launch_settle_ms: i64 = 1_000;

pub fn beginChildLaunch() error{Cancelled}!void {
    const io = io_mod.getIo();
    process_exit_kills.mutex.lockUncancelable(io);
    defer process_exit_kills.mutex.unlock(io);
    if (process_exit_kills.closed) return error.Cancelled;
    process_exit_kills.launching += 1;
}

pub fn endChildLaunch() void {
    const io = io_mod.getIo();
    process_exit_kills.mutex.lockUncancelable(io);
    defer process_exit_kills.mutex.unlock(io);
    std.debug.assert(process_exit_kills.launching > 0);
    process_exit_kills.launching -= 1;
}

fn registerForProcessExit(dispatcher: *StdioDispatcher) void {
    const io = io_mod.getIo();
    process_exit_kills.mutex.lockUncancelable(io);
    defer process_exit_kills.mutex.unlock(io);
    if (process_exit_kills.len == ProcessExitKills.capacity) {
        process_exit_kills.overflowed = true;
        debug_trace.logf(
            "mcp",
            "stdio child not tracked for process exit generation={d} capacity={d}",
            .{ dispatcher.generation, ProcessExitKills.capacity },
        );
        return;
    }
    process_exit_kills.entries[process_exit_kills.len] = .{ .dispatcher = dispatcher };
    process_exit_kills.len += 1;
}

fn requireProcessExitTeardown(dispatcher: *StdioDispatcher) void {
    const io = io_mod.getIo();
    process_exit_kills.mutex.lockUncancelable(io);
    defer process_exit_kills.mutex.unlock(io);
    for (process_exit_kills.entries[0..process_exit_kills.len]) |*entry| {
        if (entry.dispatcher == dispatcher) entry.needs_teardown = true;
    }
}

fn unregisterForProcessExit(dispatcher: *StdioDispatcher) void {
    const io = io_mod.getIo();
    process_exit_kills.mutex.lockUncancelable(io);
    defer process_exit_kills.mutex.unlock(io);
    const entries = process_exit_kills.entries[0..process_exit_kills.len];
    for (entries, 0..) |entry, index| {
        if (entry.dispatcher != dispatcher) continue;
        entries[index] = entries[entries.len - 1];
        process_exit_kills.len -= 1;
        return;
    }
}

pub fn killAllForProcessExit() bool {
    const io = io_mod.getIo();
    process_exit_kills.mutex.lockUncancelable(io);
    defer process_exit_kills.mutex.unlock(io);
    process_exit_kills.closed = true;
    const deadline_ms = io_mod.milliTimestamp() + process_exit_launch_settle_ms;
    while (process_exit_kills.launching > 0) {
        if (io_mod.milliTimestamp() >= deadline_ms) {
            debug_trace.logf(
                "mcp",
                "process exit fell back to stdio teardown reason=launch_unsettled launching={d}",
                .{process_exit_kills.launching},
            );
            return false;
        }
        process_exit_kills.mutex.unlock(io);
        io_mod.sleep(std.time.ns_per_ms);
        process_exit_kills.mutex.lockUncancelable(io);
    }
    const entries = process_exit_kills.entries[0..process_exit_kills.len];
    for (entries) |entry| {
        if (!entry.needs_teardown) continue;
        debug_trace.logf("mcp", "process exit fell back to stdio teardown reason=docker", .{});
        return false;
    }
    if (process_exit_kills.overflowed) {
        debug_trace.logf("mcp", "process exit fell back to stdio teardown reason=untracked_child", .{});
        return false;
    }
    var killed: usize = 0;
    for (entries) |entry| {
        if (!entry.dispatcher.childMayBeRunning()) continue;
        terminateChild(entry.dispatcher.child_id);
        killed += 1;
    }
    debug_trace.logf("mcp", "process exit killed stdio children count={d}", .{killed});
    return true;
}

fn resetProcessExitKillsForTest() void {
    std.debug.assert(builtin.is_test);
    const io = io_mod.getIo();
    process_exit_kills.mutex.lockUncancelable(io);
    defer process_exit_kills.mutex.unlock(io);
    process_exit_kills.launching = 0;
    process_exit_kills.overflowed = false;
    process_exit_kills.closed = false;
}

const ConcurrentRequest = struct {
    dispatcher: *StdioDispatcher,
    request_id: ?u64 = null,
    response: ?[]u8 = null,
    err: ?anyerror = null,
    fn run(self: *ConcurrentRequest) void {
        const request_id = self.dispatcher.reserveRequestId() catch |err| {
            self.err = err;
            return;
        };
        self.request_id = request_id;
        const body = std.fmt.allocPrint(
            std.heap.c_allocator,
            "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"fixture/call\"}}",
            .{request_id},
        ) catch |err| {
            self.err = err;
            return;
        };
        defer std.heap.c_allocator.free(body);
        self.response = self.dispatcher.request(
            std.heap.c_allocator,
            request_id,
            body,
            4096,
            .{ .timeout_ms = 2_000 },
        ) catch |err| {
            self.err = err;
            return;
        };
    }
};

const ReadinessRequest = struct {
    dispatcher: *StdioDispatcher,
    readiness: *RequestReadiness,
    commit_cancel_flag: ?*std.atomic.Value(bool) = null,
    response: ?[]u8 = null,
    err: ?anyerror = null,
    fn run(self: *ReadinessRequest) void {
        const request_id = self.dispatcher.reserveRequestId() catch |err| {
            self.err = err;
            return;
        };
        self.response = self.dispatcher.request(
            std.testing.allocator,
            request_id,
            "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"subscriptions/listen\"}",
            4096,
            .{
                .timeout_ms = 2_000,
                .commit_cancel_flag = self.commit_cancel_flag,
                .purpose = .subscription,
                .readiness = self.readiness,
            },
        ) catch |err| {
            self.err = err;
            return;
        };
    }
};

fn createShellDispatcher(script: []const u8) !struct {
    dispatcher: *StdioDispatcher,
    pid: i32,
} {
    if (builtin.os.tag == .windows) {
        return error.SkipZigTest;
    }
    const child = try std.process.spawn(io_mod.getIo(), .{
        .argv = &.{ "sh", "-c", script },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
        .pgid = 0,
    });
    const pid = child.id.?;
    return .{
        .dispatcher = try StdioDispatcher.create(
            std.testing.allocator,
            std.heap.c_allocator,
            child,
            1,
            4096,
        ),
        .pid = pid,
    };
}

fn expectProcessReaped(pid: i32) !void {
    for (0..100) |_| {
        std.posix.kill(pid, @enumFromInt(0)) catch |err| switch (err) {
            error.ProcessNotFound => return,
            else => {},
        };
        io_mod.sleep(5 * std.time.ns_per_ms);
    }
    return error.TestProcessStillRunning;
}

const uncooperative_child_script =
    \\trap '' TERM
    \\while :; do sleep 1; done
;

test "a stdio server that stops reading does not freeze notifications or requests" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const setup = createShellDispatcher("exec sleep 30") catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    const dispatcher = setup.dispatcher;
    defer dispatcher.deinitForced();
    const big = try std.testing.allocator.alloc(u8, 1024 * 1024);
    defer std.testing.allocator.free(big);
    @memset(big, 'x');
    const started = std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake).raw.toMilliseconds();
    try dispatcher.sendNotificationWithControl(big, 5_000, null, null);
    try dispatcher.sendNotificationWithControl("{}", 5_000, null, null);
    const elapsed = std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake).raw.toMilliseconds() - started;
    try std.testing.expect(elapsed < 2_000);
    const request_id = try dispatcher.reserveRequestId();
    try std.testing.expectError(error.McpRequestTimedOut, dispatcher.request(
        std.testing.allocator,
        request_id,
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"fixture/call\"}",
        4096,
        .{ .timeout_ms = 150, .send_cancellation = false },
    ));
}

test "a blocked request write fails at its deadline and taints the connection" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const setup = createShellDispatcher("exec sleep 30") catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    const dispatcher = setup.dispatcher;
    defer dispatcher.deinitForced();
    const big = try std.testing.allocator.alloc(u8, 1024 * 1024);
    defer std.testing.allocator.free(big);
    @memset(big, 'x');
    const request_id = try dispatcher.reserveRequestId();
    const started = std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake).raw.toMilliseconds();
    try std.testing.expectError(error.McpRequestTimedOut, dispatcher.request(
        std.testing.allocator,
        request_id,
        big,
        4096,
        .{ .timeout_ms = 150, .send_cancellation = false },
    ));
    const elapsed = std.Io.Clock.Timestamp.now(io_mod.getIo(), .awake).raw.toMilliseconds() - started;
    try std.testing.expect(elapsed < 2_000);
    try std.testing.expect(!dispatcher.isRunning());
}

test "cancelling a queued write drops only its line" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const setup = createShellDispatcher("exec sleep 30") catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    const dispatcher = setup.dispatcher;
    defer dispatcher.deinitForced();
    const big = try std.testing.allocator.alloc(u8, 1024 * 1024);
    defer std.testing.allocator.free(big);
    @memset(big, 'x');
    dispatcher.write_mutex.lockUncancelable(io_mod.getIo());
    var write_locked = true;
    defer if (write_locked) dispatcher.write_mutex.unlock(io_mod.getIo());
    const first = try dispatcher.enqueueWrite(big, null);
    first.unref(dispatcher);
    const queued = try dispatcher.enqueueWrite("{\"jsonrpc\":\"2.0\",\"id\":42,\"method\":\"cancelled\"}", 42);
    queued.unref(dispatcher);
    const peer = try dispatcher.enqueueWrite("{\"jsonrpc\":\"2.0\",\"id\":43,\"method\":\"peer\"}", 43);
    peer.unref(dispatcher);
    try std.testing.expect(dispatcher.dropQueuedWrite(42));
    dispatcher.write_queue_mutex.lockUncancelable(io_mod.getIo());
    for (dispatcher.write_queue.items[dispatcher.write_queue_head..]) |item| {
        try std.testing.expect(item.key == null or item.key.? != 42);
    }
    dispatcher.write_queue_mutex.unlock(io_mod.getIo());
    try std.testing.expect(!dispatcher.dropQueuedWrite(42));
    dispatcher.write_mutex.unlock(io_mod.getIo());
    write_locked = false;
}

test "a request commit waits for the serialized writer lock" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const setup = createShellDispatcher(
        \\IFS= read -r request
        \\printf '%s\n' '{"jsonrpc":"2.0","id":0,"result":{}}'
    ) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    const dispatcher = setup.dispatcher;
    defer dispatcher.deinit();
    const Runner = struct {
        dispatcher: *StdioDispatcher,
        response: ?[]u8 = null,
        err: ?anyerror = null,
        done: std.atomic.Value(bool) = .init(false),
        fn run(self: *@This()) void {
            defer self.done.store(true, .release);
            self.response = self.dispatcher.request(
                std.testing.allocator,
                self.dispatcher.reserveRequestId() catch |err| {
                    self.err = err;
                    return;
                },
                "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"fixture/call\"}",
                4096,
                .{ .timeout_ms = 2_000 },
            ) catch |err| {
                self.err = err;
                return;
            };
        }
    };
    dispatcher.write_mutex.lockUncancelable(io_mod.getIo());
    var write_locked = true;
    defer if (write_locked) dispatcher.write_mutex.unlock(io_mod.getIo());
    var runner = Runner{ .dispatcher = dispatcher };
    const thread = try std.Thread.spawn(.{}, Runner.run, .{&runner});
    defer thread.join();
    for (0..200) |_| {
        if (dispatcher.pendingRequestCount() != 0) break;
        io_mod.sleep(std.time.ns_per_ms);
    }
    try std.testing.expectEqual(@as(usize, 1), dispatcher.pendingRequestCount());
    try std.testing.expect(!runner.done.load(.acquire));
    dispatcher.write_mutex.unlock(io_mod.getIo());
    write_locked = false;
    for (0..2_000) |_| {
        if (runner.done.load(.acquire)) break;
        io_mod.sleep(std.time.ns_per_ms);
    }
    try std.testing.expect(runner.done.load(.acquire));
    try std.testing.expect(runner.err == null);
    if (runner.response) |response| std.testing.allocator.free(response);
}
