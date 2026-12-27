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

const std = @import("std");
const builtin = @import("builtin");

pub const is_windows = builtin.os.tag == .windows;

const windows = std.os.windows;

const win = if (is_windows) struct {
    pub const DWORD = windows.DWORD;
    pub const HANDLE = windows.HANDLE;
    pub const BOOL = windows.BOOL;
    pub const WORD = u16;
    pub const SHORT = i16;
    pub const COORD = extern struct {
        X: SHORT,
        Y: SHORT,
    };
    pub const SMALL_RECT = extern struct {
        Left: SHORT,
        Top: SHORT,
        Right: SHORT,
        Bottom: SHORT,
    };
    pub const CONSOLE_SCREEN_BUFFER_INFO = extern struct {
        dwSize: COORD,
        dwCursorPosition: COORD,
        wAttributes: WORD,
        srWindow: SMALL_RECT,
        dwMaximumWindowSize: COORD,
    };
    pub const ENABLE_PROCESSED_INPUT: DWORD = 0x0001;
    pub const ENABLE_LINE_INPUT: DWORD = 0x0002;
    pub const ENABLE_ECHO_INPUT: DWORD = 0x0004;
    pub const ENABLE_PROCESSED_OUTPUT: DWORD = 0x0001;
    pub const ENABLE_VIRTUAL_TERMINAL_PROCESSING: DWORD = 0x0004;
    pub const ENABLE_VIRTUAL_TERMINAL_INPUT: DWORD = 0x0200;
    pub extern "kernel32" fn GetConsoleMode(
        hConsoleHandle: HANDLE,
        lpMode: *DWORD,
    ) callconv(.winapi) BOOL;
    pub extern "kernel32" fn SetConsoleMode(
        hConsoleHandle: HANDLE,
        dwMode: DWORD,
    ) callconv(.winapi) BOOL;
    pub extern "kernel32" fn ReadConsoleA(
        hConsoleInput: HANDLE,
        lpBuffer: [*]u8,
        nNumberOfCharsToRead: DWORD,
        lpNumberOfCharsRead: *DWORD,
        pInputControl: ?*anyopaque,
    ) callconv(.winapi) BOOL;
    pub extern "kernel32" fn ReadFile(
        hFile: HANDLE,
        lpBuffer: [*]u8,
        nNumberOfBytesToRead: DWORD,
        lpNumberOfBytesRead: *DWORD,
        lpOverlapped: ?*anyopaque,
    ) callconv(.winapi) BOOL;
    pub extern "kernel32" fn GetConsoleScreenBufferInfo(
        hConsoleOutput: HANDLE,
        lpConsoleScreenBufferInfo: *CONSOLE_SCREEN_BUFFER_INFO,
    ) callconv(.winapi) BOOL;
    pub extern "kernel32" fn GetNumberOfConsoleInputEvents(
        hConsoleInput: HANDLE,
        lpcNumberOfEvents: *DWORD,
    ) callconv(.winapi) BOOL;
    pub extern "kernel32" fn PeekNamedPipe(
        hNamedPipe: HANDLE,
        lpBuffer: ?[*]u8,
        nBufferSize: DWORD,
        lpBytesRead: ?*DWORD,
        lpTotalBytesAvail: ?*DWORD,
        lpBytesLeftThisMessage: ?*DWORD,
    ) callconv(.winapi) BOOL;
    pub extern "kernel32" fn GetFileType(hFile: HANDLE) callconv(.winapi) DWORD;
    pub extern "kernel32" fn Sleep(dwMilliseconds: DWORD) callconv(.winapi) void;
    pub extern "kernel32" fn SetConsoleCP(wCodePageID: windows.UINT) callconv(.winapi) BOOL;
    pub extern "kernel32" fn SetConsoleOutputCP(wCodePageID: windows.UINT) callconv(.winapi) BOOL;
    pub const FILE_TYPE_CHAR: DWORD = 0x0002;
    pub const FILE_TYPE_PIPE: DWORD = 0x0003;
    pub const FILE_TYPE_DISK: DWORD = 0x0001;
    pub const TerminalMode = struct {
        input_mode: DWORD = 0,
        output_mode: DWORD = 0,
        stderr_mode: DWORD = 0,
        input_handle: HANDLE = undefined,
        output_handle: HANDLE = undefined,
        stderr_handle: HANDLE = undefined,
        input_is_console: bool = false,
        output_is_console: bool = false,
        stderr_is_console: bool = false,
    };
} else struct {};

pub const TerminalMode = if (is_windows)
    win.TerminalMode
else
    std.posix.termios;

pub const PollResult = struct {
    readable: bool = false,
    hung_up: bool = false,
    has_error: bool = false,
    pub fn closed(self: PollResult) bool {
        return self.hung_up or self.has_error;
    }
};

pub const ConsoleSize = struct {
    rows: u16,
    cols: u16,
};

pub fn getpid() i32 {
    if (comptime is_windows) {
        return @intCast(windows.GetCurrentProcessId());
    } else {
        return @intCast(std.c.getpid());
    }
}

pub fn setDirPermissions(
    dir: std.Io.Dir,
    zio: std.Io,
    permissions: std.Io.File.Permissions,
) !void {
    if (comptime is_windows) return;
    return dir.setPermissions(zio, permissions);
}

pub fn stdinFile() std.Io.File {
    return std.Io.File.stdin();
}

pub fn stdoutFile() std.Io.File {
    return std.Io.File.stdout();
}

pub fn stderrFile() std.Io.File {
    return std.Io.File.stderr();
}

pub fn isTtyFile(file: std.Io.File) bool {
    if (comptime is_windows) {
        return file.isTty(std.Io.Threaded.global_single_threaded.io()) catch false;
    } else {
        return std.c.isatty(file.handle) != 0;
    }
}

pub fn stdinIsTty() bool {
    return isTtyFile(stdinFile());
}

pub fn stdoutIsTty() bool {
    return isTtyFile(stdoutFile());
}

pub fn stderrIsTty() bool {
    return isTtyFile(stderrFile());
}

pub fn initConsole() void {
    if (comptime !is_windows) return;
    _ = win.SetConsoleCP(65001);
    _ = win.SetConsoleOutputCP(65001);
    inline for (.{ stdoutFile(), stderrFile() }) |file| {
        var mode: win.DWORD = 0;
        if (win.GetConsoleMode(file.handle, &mode) != .FALSE) {
            _ = win.SetConsoleMode(
                file.handle,
                mode | win.ENABLE_PROCESSED_OUTPUT | win.ENABLE_VIRTUAL_TERMINAL_PROCESSING,
            );
        }
    }
}

pub fn captureTerminalMode() !TerminalMode {
    if (comptime is_windows) {
        var mode: win.TerminalMode = .{};
        const in_file = stdinFile();
        mode.input_handle = in_file.handle;
        if (win.GetConsoleMode(in_file.handle, &mode.input_mode) != .FALSE) {
            mode.input_is_console = true;
        }
        const out_file = stdoutFile();
        mode.output_handle = out_file.handle;
        if (win.GetConsoleMode(out_file.handle, &mode.output_mode) != .FALSE) {
            mode.output_is_console = true;
        }
        const err_file = stderrFile();
        mode.stderr_handle = err_file.handle;
        if (win.GetConsoleMode(err_file.handle, &mode.stderr_mode) != .FALSE) {
            mode.stderr_is_console = true;
        }
        if (!mode.input_is_console and !mode.output_is_console) return error.NotATerminal;
        return mode;
    } else {
        return std.posix.tcgetattr(std.posix.STDIN_FILENO);
    }
}

pub fn enableRawModeFrom(original: TerminalMode) !void {
    if (comptime is_windows) {
        if (original.input_is_console) {
            const input_mode = (original.input_mode &
                ~(win.ENABLE_PROCESSED_INPUT | win.ENABLE_LINE_INPUT | win.ENABLE_ECHO_INPUT)) |
                win.ENABLE_VIRTUAL_TERMINAL_INPUT;
            if (win.SetConsoleMode(original.input_handle, input_mode) == .FALSE) {
                return error.UnableToSetTerminalMode;
            }
        }
        if (original.output_is_console) {
            const output_mode = original.output_mode |
                win.ENABLE_PROCESSED_OUTPUT | win.ENABLE_VIRTUAL_TERMINAL_PROCESSING;
            if (win.SetConsoleMode(original.output_handle, output_mode) == .FALSE) {
                return error.UnableToSetTerminalMode;
            }
        }
        if (original.stderr_is_console) {
            const stderr_mode = original.stderr_mode |
                win.ENABLE_PROCESSED_OUTPUT | win.ENABLE_VIRTUAL_TERMINAL_PROCESSING;
            _ = win.SetConsoleMode(original.stderr_handle, stderr_mode);
        }
        return;
    } else {
        var raw = original;
        raw.iflag.BRKINT = false;
        raw.iflag.IGNCR = false;
        raw.iflag.ICRNL = false;
        raw.iflag.INLCR = false;
        raw.iflag.INPCK = false;
        raw.iflag.ISTRIP = false;
        raw.iflag.IXON = false;
        raw.iflag.IXOFF = false;
        raw.cflag.CSIZE = .CS8;
        raw.lflag.ECHO = false;
        raw.lflag.ICANON = false;
        raw.lflag.IEXTEN = false;
        raw.lflag.ISIG = false;
        const vmin_idx = vminIndex();
        const vtime_idx = vtimeIndex();
        if (vmin_idx < raw.cc.len and vtime_idx < raw.cc.len) {
            raw.cc[vmin_idx] = 1;
            raw.cc[vtime_idx] = 0;
        }
        try std.posix.tcsetattr(std.posix.STDIN_FILENO, .NOW, raw);
    }
}

pub fn restoreTerminalMode(original: TerminalMode) void {
    if (comptime is_windows) {
        if (original.input_is_console) {
            _ = win.SetConsoleMode(original.input_handle, original.input_mode);
        }
        if (original.output_is_console) {
            _ = win.SetConsoleMode(original.output_handle, original.output_mode);
        }
        if (original.stderr_is_console) {
            _ = win.SetConsoleMode(original.stderr_handle, original.stderr_mode);
        }
    } else {
        std.posix.tcsetattr(std.posix.STDIN_FILENO, .FLUSH, original) catch {};
    }
}

fn vminIndex() usize {
    return switch (builtin.os.tag) {
        .linux => 6,
        else => 16,
    };
}

fn vtimeIndex() usize {
    return switch (builtin.os.tag) {
        .linux => 5,
        else => 17,
    };
}

pub fn readInput(buf: []u8) !usize {
    if (buf.len == 0) return 0;
    if (comptime is_windows) {
        const file = stdinFile();
        var n: win.DWORD = 0;
        const max: win.DWORD = @intCast(@min(buf.len, 0x7fff_ffff));
        var mode: win.DWORD = 0;
        if (win.GetConsoleMode(file.handle, &mode) != .FALSE) {
            if (win.ReadConsoleA(file.handle, buf.ptr, max, &n, null) == .FALSE) {
                return switch (windows.GetLastError()) {
                    .BROKEN_PIPE, .HANDLE_EOF => 0,
                    .INVALID_HANDLE => return error.NotATerminal,
                    else => return error.InputOutput,
                };
            }
            return n;
        }
        if (win.ReadFile(file.handle, buf.ptr, max, &n, null) == .FALSE) {
            return switch (windows.GetLastError()) {
                .BROKEN_PIPE, .HANDLE_EOF => 0,
                else => error.InputOutput,
            };
        }
        return n;
    } else {
        return std.posix.read(std.posix.STDIN_FILENO, buf);
    }
}

pub fn readFile(file: std.Io.File, buf: []u8) !usize {
    if (buf.len == 0) return 0;
    if (comptime is_windows) {
        var n: win.DWORD = 0;
        const max: win.DWORD = @intCast(@min(buf.len, 0x7fff_ffff));
        if (win.ReadConsoleA(file.handle, buf.ptr, max, &n, null) != .FALSE) return n;
        if (win.ReadFile(file.handle, buf.ptr, max, &n, null) == .FALSE) {
            return switch (windows.GetLastError()) {
                .BROKEN_PIPE, .HANDLE_EOF => 0,
                else => error.InputOutput,
            };
        }
        return n;
    } else {
        return std.posix.read(file.handle, buf);
    }
}

pub fn pollInput(timeout_ms: i32) !PollResult {
    if (comptime is_windows) {
        const file = stdinFile();
        var mode: win.DWORD = 0;
        if (win.GetConsoleMode(file.handle, &mode) != .FALSE) {
            return pollConsole(file.handle, timeout_ms);
        }
        const file_type = win.GetFileType(file.handle);
        if (file_type == win.FILE_TYPE_PIPE) {
            return pollPipe(file.handle, timeout_ms);
        }
        if (file_type == win.FILE_TYPE_DISK or file_type == win.FILE_TYPE_CHAR) {
            return .{ .readable = true };
        }
        return .{};
    } else {
        var fds = [_]std.posix.pollfd{.{
            .fd = std.posix.STDIN_FILENO,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        _ = try std.posix.poll(&fds, timeout_ms);
        const revents = fds[0].revents;
        return .{
            .readable = (revents & std.posix.POLL.IN) != 0,
            .hung_up = (revents & std.posix.POLL.HUP) != 0,
            .has_error = (revents & std.posix.POLL.ERR) != 0,
        };
    }
}

fn pollConsole(handle: win.HANDLE, timeout_ms: i32) !PollResult {
    var remaining: i32 = timeout_ms;
    while (true) {
        var count: win.DWORD = 0;
        if (win.GetNumberOfConsoleInputEvents(handle, &count) == .FALSE) {
            return error.InputOutput;
        }
        if (count > 0) return .{ .readable = true };
        if (remaining <= 0) return .{};
        const step: win.DWORD = @intCast(@min(remaining, 5));
        win.Sleep(step);
        remaining -= @intCast(step);
    }
}

fn pollPipe(handle: win.HANDLE, timeout_ms: i32) !PollResult {
    var remaining: i32 = timeout_ms;
    while (true) {
        var available: win.DWORD = 0;
        if (win.PeekNamedPipe(handle, null, 0, null, &available, null) != .FALSE) {
            if (available > 0) return .{ .readable = true };
        } else switch (windows.GetLastError()) {
            .BROKEN_PIPE => return .{ .hung_up = true },
            .INVALID_HANDLE => return .{ .readable = true },
            else => return .{ .has_error = true },
        }
        if (remaining <= 0) return .{};
        const step: win.DWORD = @intCast(@min(remaining, 5));
        win.Sleep(step);
        remaining -= @intCast(step);
    }
}

pub fn sleepMs(ms: i32) void {
    if (comptime is_windows) {
        if (ms > 0) win.Sleep(@intCast(ms));
    } else {
        std.posix.nanosleep(@as(u64, @intCast(ms)) / 1000, @as(u64, @intCast(ms)) % 1000 * 1_000_000);
    }
}

pub fn consoleSize() ?ConsoleSize {
    if (comptime !is_windows) {
        @compileError("consoleSize is Windows-only");
    }
    inline for (.{ stdoutFile(), stderrFile() }) |file| {
        var info: win.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (win.GetConsoleScreenBufferInfo(file.handle, &info) != .FALSE) {
            const cols = @as(i32, info.srWindow.Right) - @as(i32, info.srWindow.Left) + 1;
            const rows = @as(i32, info.srWindow.Bottom) - @as(i32, info.srWindow.Top) + 1;
            if (cols > 0 and rows > 0) {
                return .{
                    .rows = @intCast(@min(rows, std.math.maxInt(u16))),
                    .cols = @intCast(@min(cols, std.math.maxInt(u16))),
                };
            }
        }
    }
    return null;
}

pub fn permissionsFromMode(mode: u32) std.Io.File.Permissions {
    if (comptime is_windows) return .default_file;
    return std.Io.File.Permissions.fromMode(@intCast(mode));
}

pub fn modeFromStat(stat: std.Io.File.Stat) u32 {
    if (comptime is_windows) {
        if (permissionsReadOnly(stat.permissions)) return 0o400;
        return if (stat.kind == .directory) 0o700 else 0o600;
    }
    return @intCast(stat.permissions.toMode());
}

pub fn modeFromPermissions(permissions: std.Io.File.Permissions) u32 {
    if (comptime is_windows) {
        return if (permissionsReadOnly(permissions)) 0o400 else 0o600;
    }
    return @intCast(permissions.toMode());
}

pub fn permissionsReadOnly(permissions: std.Io.File.Permissions) bool {
    if (comptime is_windows) return (@intFromEnum(permissions) & 0x1) != 0;
    return permissions.readOnly();
}
