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
const host = @import("host.zig");
const native_secret_store = @import("native_secret_store.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const io_mod = @import("../shared/io.zig");

pub const clipboard = host.Clipboard{
    .copy_fn = copyToClipboard,
    .copy_file_fn = copy_file_to_clipboard,
};

pub const secret_store = native_secret_store.provider;

fn copyToClipboard(_: ?*anyopaque, text: []const u8) host.ClipboardError!bool {
    if (comptime builtin.os.tag == .windows) {
        return copyTextWindows(text);
    }
    const commands = clipboardCommands(builtin.os.tag);
    if (commands.len == 0) return false;
    for (commands) |argv| {
        if (copyWithCommand(argv, text)) return true;
    }
    return error.CopyFailed;
}

fn copyWithCommand(argv: []const []const u8, text: []const u8) bool {
    const io = io_mod.getIo();
    var child = std.process.spawn(io, .{
        .argv = argv,
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch |err| {
        debug_trace.logf("host", "clipboard copy spawn failed err={s}", .{@errorName(err)});
        return false;
    };
    defer child.kill(io);
    if (child.stdin) |*stdin| {
        stdin.writeStreamingAll(io, text) catch |err| {
            stdin.close(io);
            child.stdin = null;
            debug_trace.logf("host", "clipboard copy write failed err={s}", .{@errorName(err)});
            return false;
        };
        stdin.close(io);
        child.stdin = null;
    } else {
        debug_trace.logf("host", "clipboard copy failed reason=stdin_unavailable", .{});
        return false;
    }
    const term = child.wait(io) catch |err| {
        debug_trace.logf("host", "clipboard copy wait failed err={s}", .{@errorName(err)});
        return false;
    };
    if (!copySucceeded(term)) {
        logUnsuccessfulTerm(term);
        return false;
    }
    return true;
}

const WindowsClipboard = struct {
    const windows = std.os.windows;
    const cf_unicodetext: u32 = 13;
    const cf_hdrop: u32 = 15;
    const gmem_moveable: u32 = 0x0002;
    const gmem_zeroinit: u32 = 0x0040;
    const DropFiles = extern struct {
        pFiles: u32,
        pt: extern struct { x: i32, y: i32 },
        fNC: i32,
        fWide: i32,
    };
    extern "user32" fn OpenClipboard(hWndNewOwner: ?*anyopaque) callconv(.winapi) windows.BOOL;
    extern "user32" fn EmptyClipboard() callconv(.winapi) windows.BOOL;
    extern "user32" fn CloseClipboard() callconv(.winapi) windows.BOOL;
    extern "user32" fn SetClipboardData(uFormat: u32, hMem: ?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GlobalAlloc(uFlags: u32, dwBytes: usize) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GlobalLock(hMem: *anyopaque) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GlobalUnlock(hMem: *anyopaque) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn GlobalFree(hMem: *anyopaque) callconv(.winapi) ?*anyopaque;
    fn open() bool {
        var attempts: usize = 0;
        while (attempts < 10) : (attempts += 1) {
            if (OpenClipboard(null).toBool()) return true;
            io_mod.sleep(10 * std.time.ns_per_ms);
        }
        return false;
    }
    fn setData(format: u32, bytes: []const u8) bool {
        const handle = GlobalAlloc(gmem_moveable | gmem_zeroinit, bytes.len) orelse return false;
        var owns_handle = true;
        defer if (owns_handle) {
            _ = GlobalFree(handle);
        };
        const locked = GlobalLock(handle) orelse return false;
        @memcpy(@as([*]u8, @ptrCast(locked))[0..bytes.len], bytes);
        _ = GlobalUnlock(handle);
        if (!open()) return false;
        defer _ = CloseClipboard();
        if (!EmptyClipboard().toBool()) return false;
        if (SetClipboardData(format, handle) == null) return false;
        owns_handle = false;
        return true;
    }
};

fn copyTextWindows(text: []const u8) bool {
    if (comptime builtin.os.tag != .windows) return false;
    const alloc = std.heap.c_allocator;
    const wide = std.unicode.utf8ToUtf16LeAllocZ(alloc, text) catch return false;
    defer alloc.free(wide);
    const bytes = std.mem.sliceAsBytes(wide[0 .. wide.len + 1]);
    return WindowsClipboard.setData(WindowsClipboard.cf_unicodetext, bytes);
}

fn copyFileWindows(alloc: std.mem.Allocator, path: []const u8) bool {
    if (comptime builtin.os.tag != .windows) return false;
    const absolute = io_mod.realpathAlloc(alloc, path) catch alloc.dupe(u8, path) catch return false;
    defer alloc.free(absolute);
    const wide = std.unicode.utf8ToUtf16LeAllocZ(alloc, absolute) catch return false;
    defer alloc.free(wide);
    const path_bytes = std.mem.sliceAsBytes(wide[0 .. wide.len + 1]);
    const total = @sizeOf(WindowsClipboard.DropFiles) + path_bytes.len + @sizeOf(u16);
    const storage = alloc.alloc(u8, total) catch return false;
    defer alloc.free(storage);
    @memset(storage, 0);
    const header = WindowsClipboard.DropFiles{
        .pFiles = @sizeOf(WindowsClipboard.DropFiles),
        .pt = .{ .x = 0, .y = 0 },
        .fNC = 0,
        .fWide = 1,
    };
    @memcpy(storage[0..@sizeOf(WindowsClipboard.DropFiles)], std.mem.asBytes(&header));
    @memcpy(storage[@sizeOf(WindowsClipboard.DropFiles)..][0..path_bytes.len], path_bytes);
    return WindowsClipboard.setData(WindowsClipboard.cf_hdrop, storage);
}

const ClipboardProcessResult = struct {
    term: std.process.Child.Term,
    stderr: []u8,
};

fn collect_clipboard_process_output(
    alloc: std.mem.Allocator,
    child: *std.process.Child,
    deadline: std.Io.Clock.Timestamp,
) std.process.RunError![]u8 {
    var multi_reader_buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var multi_reader: std.Io.File.MultiReader = undefined;
    multi_reader.init(alloc, io_mod.getIo(), multi_reader_buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer multi_reader.deinit();
    const stdout_reader = multi_reader.reader(0);
    const stderr_reader = multi_reader.reader(1);
    while (multi_reader.fill(64, .{ .deadline = deadline })) |_| {
        if (stdout_reader.buffered().len > 1024 or stderr_reader.buffered().len > 4096) {
            return error.StreamTooLong;
        }
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => |fill_err| return fill_err,
    }
    try multi_reader.checkAnyError();
    return multi_reader.toOwnedSlice(1);
}

fn clipboard_process_term(status: c_int) std.process.Child.Term {
    const raw_status: u32 = @bitCast(status);
    return if (std.c.W.IFEXITED(raw_status))
        .{ .exited = std.c.W.EXITSTATUS(raw_status) }
    else if (std.c.W.IFSIGNALED(raw_status))
        .{ .signal = std.c.W.TERMSIG(raw_status) }
    else if (std.c.W.IFSTOPPED(raw_status))
        .{ .stopped = std.c.W.STOPSIG(raw_status) }
    else
        .{ .unknown = raw_status };
}

fn close_clipboard_process_streams(child: *std.process.Child) void {
    const io = io_mod.getIo();
    if (child.stdin) |stdin| stdin.close(io);
    if (child.stdout) |stdout| stdout.close(io);
    if (child.stderr) |stderr| stderr.close(io);
    child.stdin = null;
    child.stdout = null;
    child.stderr = null;
}

fn try_reap_clipboard_process(child: *std.process.Child) error{WaitFailed}!?std.process.Child.Term {
    const pid = child.id orelse return error.WaitFailed;
    var status: c_int = undefined;
    const waited = std.c.waitpid(pid, &status, std.c.W.NOHANG);
    if (waited == 0) return null;
    if (waited != pid) return error.WaitFailed;
    child.id = null;
    return clipboard_process_term(status);
}

fn kill_and_wait_clipboard_process(child: *std.process.Child) !std.process.Child.Term {
    const pid = child.id orelse return error.WaitFailed;
    std.posix.kill(pid, .KILL) catch |err| switch (err) {
        error.ProcessNotFound => {},
        else => |kill_err| return kill_err,
    };
    return child.wait(io_mod.getIo());
}

fn wait_for_clipboard_process(
    child: *std.process.Child,
    deadline: std.Io.Clock.Timestamp,
) !std.process.Child.Term {
    const io = io_mod.getIo();
    while (true) {
        if (try try_reap_clipboard_process(child)) |term| return term;
        const now = std.Io.Clock.Timestamp.now(io, .awake);
        if (!std.Io.Clock.Timestamp.compare(now, .lt, deadline)) {
            _ = try kill_and_wait_clipboard_process(child);
            return error.Timeout;
        }
        try std.Io.sleep(io, .fromMilliseconds(10), .awake);
    }
}

fn run_clipboard_process(
    alloc: std.mem.Allocator,
    argv: []const []const u8,
    deadline: std.Io.Clock.Timestamp,
) !ClipboardProcessResult {
    var child = try std.process.spawn(io_mod.getIo(), .{
        .argv = argv,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer child.kill(io_mod.getIo());
    defer close_clipboard_process_streams(&child);
    const term = wait_for_clipboard_process(&child, deadline) catch |err| {
        if (child.id != null) {
            _ = kill_and_wait_clipboard_process(&child) catch |cleanup_err| {
                debug_trace.logf("host", "clipboard file copy cleanup failed err={s}", .{@errorName(cleanup_err)});
            };
        }
        return err;
    };
    const stderr = try collect_clipboard_process_output(alloc, &child, deadline);
    return .{
        .term = term,
        .stderr = stderr,
    };
}

fn copy_file_to_clipboard(_: ?*anyopaque, alloc: std.mem.Allocator, path: []const u8) host.ClipboardError!bool {
    if (comptime builtin.os.tag == .windows) {
        if (copyFileWindows(alloc, path)) return true;
        return error.CopyFailed;
    }
    if (comptime builtin.os.tag == .linux) {
        const absolute = io_mod.realpathAlloc(alloc, path) catch alloc.dupe(u8, path) catch return error.CopyFailed;
        defer alloc.free(absolute);
        const uri = fileUriAlloc(alloc, absolute) catch return error.CopyFailed;
        defer alloc.free(uri);
        const payload = std.mem.concat(alloc, u8, &.{ uri, "\r\n" }) catch return error.CopyFailed;
        defer alloc.free(payload);
        const commands = [_][]const []const u8{
            &.{ "wl-copy", "--type", "text/uri-list" },
            &.{ "xclip", "-selection", "clipboard", "-t", "text/uri-list" },
            &.{ "xclip", "-selection", "clipboard" },
        };
        for (commands) |argv| {
            if (copyWithCommand(argv, payload)) return true;
        }
        return error.CopyFailed;
    }
    if (comptime builtin.os.tag != .macos) return false;
    const script =
        \\function run(argv) {
        \\  ObjC.import("AppKit");
        \\  var url = $.NSURL.fileURLWithPath(argv[0]).standardizedURL;
        \\  var expected = ObjC.unwrap(url.absoluteString);
        \\  var pb = $.NSPasteboard.generalPasteboard;
        \\  pb.clearContents;
        \\  if (!pb.setStringForType(expected, "public.file-url")) {
        \\    throw new Error("public.file-url materialization failed");
        \\  }
        \\  var files = $.NSArray.arrayWithObject(argv[0]);
        \\  if (!pb.setPropertyListForType(files, "NSFilenamesPboardType")) {
        \\    throw new Error("NSFilenamesPboardType materialization failed");
        \\  }
        \\  var copiedValue = pb.stringForType("public.file-url");
        \\  if (!copiedValue) throw new Error("public.file-url readback missing");
        \\  var copied = ObjC.unwrap(copiedValue);
        \\  if (copied !== expected) throw new Error("public.file-url readback mismatch");
        \\  var copiedFiles = ObjC.deepUnwrap(pb.propertyListForType("NSFilenamesPboardType"));
        \\  if (!copiedFiles || copiedFiles.length !== 1 || copiedFiles[0] !== argv[0]) {
        \\    throw new Error("NSFilenamesPboardType readback mismatch");
        \\  }
        \\}
    ;
    const argv: []const []const u8 = &.{ "osascript", "-l", "JavaScript", "-e", script, path };
    const started_ms = io_mod.milliTimestamp();
    const deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{
        .clock = .awake,
        .raw = .fromSeconds(5),
    });
    const result = run_clipboard_process(alloc, argv, deadline) catch |err| {
        const finished_ms = io_mod.milliTimestamp();
        const elapsed_ms = if (finished_ms >= started_ms) finished_ms - started_ms else 0;
        debug_trace.logf("host", "clipboard file copy process failed err={s} elapsed_ms={d}", .{ @errorName(err), elapsed_ms });
        return error.CopyFailed;
    };
    defer alloc.free(result.stderr);
    const finished_ms = io_mod.milliTimestamp();
    const elapsed_ms = if (finished_ms >= started_ms) finished_ms - started_ms else 0;
    switch (result.term) {
        .exited => |code| {
            if (code == 0) return true;
            debug_trace.logf("host", "clipboard file copy failed exit_code={d} elapsed_ms={d} stderr={s}", .{ code, elapsed_ms, result.stderr });
        },
        .signal => |signal| debug_trace.logf("host", "clipboard file copy failed term=signal signal={d} elapsed_ms={d} stderr={s}", .{ @intFromEnum(signal), elapsed_ms, result.stderr }),
        .stopped => |signal| debug_trace.logf("host", "clipboard file copy failed term=stopped signal={d} elapsed_ms={d} stderr={s}", .{ @intFromEnum(signal), elapsed_ms, result.stderr }),
        .unknown => |status| debug_trace.logf("host", "clipboard file copy failed term=unknown status={d} elapsed_ms={d} stderr={s}", .{ status, elapsed_ms, result.stderr }),
    }
    return error.CopyFailed;
}

fn clipboardCommands(os_tag: std.Target.Os.Tag) []const []const []const u8 {
    return switch (os_tag) {
        .macos => &.{&.{"pbcopy"}},
        .linux => &.{
            &.{"wl-copy"},
            &.{ "xclip", "-selection", "clipboard" },
            &.{ "xsel", "--clipboard", "--input" },
        },
        else => &.{},
    };
}

fn fileUriAlloc(alloc: std.mem.Allocator, path: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("file://");
    if (path.len == 0 or path[0] != '/') try out.writer.writeByte('/');
    for (path) |byte| {
        const allowed = std.ascii.isAlphanumeric(byte) or
            byte == '/' or byte == '-' or byte == '.' or byte == '_' or byte == '~';
        if (allowed) {
            try out.writer.writeByte(byte);
        } else {
            try out.writer.print("%{X:0>2}", .{byte});
        }
    }
    return out.toOwnedSlice();
}

fn copySucceeded(term: std.process.Child.Term) bool {
    return switch (term) {
        .exited => |code| code == 0,
        .signal, .stopped, .unknown => false,
    };
}

fn logUnsuccessfulTerm(term: std.process.Child.Term) void {
    switch (term) {
        .exited => |code| debug_trace.logf("host", "clipboard copy failed exit_code={d}", .{code}),
        .signal => |signal| debug_trace.logf("host", "clipboard copy failed term=signal signal={d}", .{@intFromEnum(signal)}),
        .stopped => |signal| debug_trace.logf("host", "clipboard copy failed term=stopped signal={d}", .{@intFromEnum(signal)}),
        .unknown => |status| debug_trace.logf("host", "clipboard copy failed term=unknown status={d}", .{status}),
    }
}
