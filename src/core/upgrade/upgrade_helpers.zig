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
const update_target = @import("update_target.zig");

const Allocator = std.mem.Allocator;

const recv_timeout_sec: i64 = 30;
const latest_version_max_bytes: usize = 128;
const checksum_max_bytes: usize = 4096;

const Channel = update_target.Channel;
const Target = update_target.Target;

fn setRecvTimeout(conn: *std.http.Client.Connection) void {
    if (comptime builtin.os.tag == .windows) return;
    const sock = conn.stream_writer.stream.socket.handle;
    const timeout = std.posix.timeval{ .sec = recv_timeout_sec, .usec = 0 };
    std.posix.setsockopt(sock, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, std.mem.asBytes(&timeout)) catch {};
}

pub const cdn_base = "";

pub fn resolveCdnBase() []const u8 {
    return cdn_base;
}

pub const platform = platformFromTarget() orelse
    @compileError("unsupported platform for auto-upgrade (requires macOS, Linux or Windows, x86_64 or aarch64)");

pub const archive_extension = if (builtin.os.tag == .windows) ".zip" else ".tar.gz";
pub const extracted_binary_name = if (builtin.os.tag == .windows) "rooie.exe" else "rooie";

pub fn archiveName(alloc: Allocator, platform_label: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc, "rooie-{s}{s}", .{ platform_label, archive_extension });
}

pub fn checksumName(alloc: Allocator, platform_label: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc, "rooie-{s}{s}.sha256", .{ platform_label, archive_extension });
}

fn platformFromTarget() ?[]const u8 {
    const os: ?[]const u8 = switch (builtin.os.tag) {
        .macos => "macos",
        .linux => "linux",
        .windows => "windows",
        else => null,
    };
    const arch: ?[]const u8 = switch (builtin.cpu.arch) {
        .x86_64 => "x86_64",
        .aarch64 => "aarch64",
        else => null,
    };
    if (os) |o| {
        if (arch) |a| {
            return o ++ "-" ++ a;
        }
    }
    return null;
}

pub fn fetchTarget(alloc: Allocator, channel: Channel, base_url: []const u8, control: TransferControl) !Target {
    if (base_url.len == 0) return error.FetchFailed;
    return switch (channel) {
        .stable => blk: {
            const latest = try fetchLatestVersion(alloc, base_url, control);
            defer alloc.free(latest);
            break :blk Target.initStable(alloc, latest) catch return error.FetchFailed;
        },
        .dev => blk: {
            var client: std.http.Client = .{ .allocator = alloc, .io = io_mod.getIo() };
            defer client.deinit();
            const url = try std.fmt.allocPrint(alloc, "{s}/dev.json", .{base_url});
            defer alloc.free(url);
            const manifest = try fetchTextBounded(
                &client,
                alloc,
                url,
                update_target.max_manifest_bytes,
                control,
            );
            defer alloc.free(manifest);
            break :blk Target.parseDevManifest(alloc, manifest) catch return error.FetchFailed;
        },
    };
}

fn fetchLatestVersion(alloc: Allocator, base_url: []const u8, control: TransferControl) ![]u8 {
    var client: std.http.Client = .{ .allocator = alloc, .io = io_mod.getIo() };
    defer client.deinit();
    const url = try std.fmt.allocPrint(alloc, "{s}/latest.txt", .{base_url});
    defer alloc.free(url);
    const raw = try fetchTextBounded(
        &client,
        alloc,
        url,
        latest_version_max_bytes,
        control,
    );
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == raw.len) return raw;
    const duped = try alloc.dupe(u8, trimmed);
    alloc.free(raw);
    return duped;
}

pub fn cancelRequested(cancel: ?*const std.atomic.Value(bool)) bool {
    return if (cancel) |flag| flag.load(.acquire) else false;
}

pub const TransferInterrupt = struct {
    mutex: std.Io.Mutex = .init,
    handle: ?std.Io.net.Socket.Handle = null,
    pub fn publish(self: *TransferInterrupt, handle: std.Io.net.Socket.Handle) void {
        const zio = io_mod.getIo();
        self.mutex.lockUncancelable(zio);
        defer self.mutex.unlock(zio);
        self.handle = handle;
    }
    pub fn clear(self: *TransferInterrupt) void {
        const zio = io_mod.getIo();
        self.mutex.lockUncancelable(zio);
        defer self.mutex.unlock(zio);
        self.handle = null;
    }
    pub fn interrupt(self: *TransferInterrupt) void {
        const zio = io_mod.getIo();
        self.mutex.lockUncancelable(zio);
        defer self.mutex.unlock(zio);
        const handle = self.handle orelse return;
        zio.vtable.netShutdown(zio.userdata, handle, .both) catch {};
    }
};

pub const TransferControl = struct {
    cancel: ?*const std.atomic.Value(bool) = null,
    interrupt: ?*TransferInterrupt = null,
};

fn controlCancelled(control: TransferControl) bool {
    return cancelRequested(control.cancel);
}

fn publishConnection(
    control: TransferControl,
    req: *std.http.Client.Request,
) void {
    const slot = control.interrupt orelse return;
    const conn = req.connection orelse return;
    slot.publish(conn.stream_writer.stream.socket.handle);
}

fn clearConnection(control: TransferControl) void {
    const slot = control.interrupt orelse return;
    slot.clear();
}

fn fetchTextBounded(
    client: *std.http.Client,
    alloc: Allocator,
    url: []const u8,
    max_bytes: usize,
    control: TransferControl,
) ![]u8 {
    if (controlCancelled(control)) return error.Cancelled;
    const uri = std.Uri.parse(url) catch return error.FetchFailed;
    var req = client.request(.GET, uri, .{}) catch return error.FetchFailed;
    defer req.deinit();
    if (req.connection) |conn| setRecvTimeout(conn);
    publishConnection(control, &req);
    defer clearConnection(control);
    req.sendBodiless() catch return error.FetchFailed;
    var redirect_buf: [8192]u8 = undefined;
    var response = req.receiveHead(&redirect_buf) catch return error.FetchFailed;
    if (response.head.status != .ok) return error.FetchFailed;
    if (response.head.content_length) |content_length| {
        if (content_length > max_bytes) return error.FetchFailed;
    }
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var transfer_buf: [4096]u8 = undefined;
    const body_reader = response.reader(&transfer_buf);
    var chunk: [1024]u8 = undefined;
    while (true) {
        if (controlCancelled(control)) return error.Cancelled;
        const n = body_reader.readSliceShort(&chunk) catch return error.FetchFailed;
        if (n == 0) break;
        if (n > max_bytes -| out.writer.buffered().len) return error.FetchFailed;
        out.writer.writeAll(chunk[0..n]) catch return error.FetchFailed;
    }
    return out.toOwnedSlice() catch return error.OutOfMemory;
}

pub const DownloadProgress = struct {
    ctx: *anyopaque,
    start: *const fn (*anyopaque, ?u64) void,
    update: *const fn (*anyopaque, u64, ?u64) void,
};

pub fn downloadFileStreaming(client: *std.http.Client, url: []const u8, dest_path: []const u8, control: TransferControl) !void {
    return downloadFileStreamingWithProgress(client, url, dest_path, null, control);
}

pub fn downloadFileStreamingWithProgress(client: *std.http.Client, url: []const u8, dest_path: []const u8, progress: ?DownloadProgress, control: TransferControl) !void {
    if (controlCancelled(control)) return error.Cancelled;
    var file = std.Io.Dir.createFileAbsolute(io_mod.getIo(), dest_path, .{}) catch return error.DownloadFailed;
    defer file.close(io_mod.getIo());
    var write_buf: [64 * 1024]u8 = undefined;
    var file_writer: std.Io.File.Writer = .initStreaming(file, io_mod.getIo(), &write_buf);
    const uri = std.Uri.parse(url) catch return error.DownloadFailed;
    var req = client.request(.GET, uri, .{}) catch return error.DownloadFailed;
    defer req.deinit();
    if (req.connection) |conn| setRecvTimeout(conn);
    publishConnection(control, &req);
    defer clearConnection(control);
    req.sendBodiless() catch return error.DownloadFailed;
    var redirect_buf: [8192]u8 = undefined;
    var response = req.receiveHead(&redirect_buf) catch return error.DownloadFailed;
    if (response.head.status != .ok) return error.DownloadFailed;
    const total = response.head.content_length;
    if (progress) |p| p.start(p.ctx, total);
    var transfer_buf: [4096]u8 = undefined;
    const body_reader = response.reader(&transfer_buf);
    var copy_buf: [64 * 1024]u8 = undefined;
    var downloaded: u64 = 0;
    while (true) {
        if (controlCancelled(control)) return error.Cancelled;
        const n = body_reader.readSliceShort(&copy_buf) catch return error.DownloadFailed;
        if (n == 0) break;
        file_writer.interface.writeAll(copy_buf[0..n]) catch return error.DownloadFailed;
        downloaded += n;
        if (progress) |p| p.update(p.ctx, downloaded, total);
    }
    file_writer.interface.flush() catch return error.DownloadFailed;
}

pub fn verifyChecksum(client: *std.http.Client, file_path: []const u8, checksum_url: []const u8, control: TransferControl) !void {
    const raw = fetchTextBounded(
        client,
        client.allocator,
        checksum_url,
        checksum_max_bytes,
        control,
    ) catch |err| return switch (err) {
        error.Cancelled => error.Cancelled,
        else => error.ChecksumFetchFailed,
    };
    defer client.allocator.free(raw);
    const expected_hex = extractChecksumHex(raw) orelse return error.ChecksumMismatch;
    if (expected_hex.len != 64) return error.ChecksumMismatch;
    var file = std.Io.Dir.openFileAbsolute(io_mod.getIo(), file_path, .{}) catch return error.ChecksumMismatch;
    defer file.close(io_mod.getIo());
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var rbuf: [8192]u8 = undefined;
    var r = file.readerStreaming(io_mod.getIo(), &rbuf);
    var buf: [64 * 1024]u8 = undefined;
    while (true) {
        const n = r.interface.readSliceShort(&buf) catch return error.ChecksumMismatch;
        if (n == 0) break;
        hasher.update(buf[0..n]);
    }
    const digest = hasher.finalResult();
    const actual_hex = bytesToHex(&digest);
    if (!std.mem.eql(u8, &actual_hex, expected_hex)) return error.ChecksumMismatch;
}

fn bytesToHex(bytes: *const [32]u8) [64]u8 {
    const charset = "0123456789abcdef";
    var out: [64]u8 = undefined;
    for (bytes, 0..) |b, i| {
        out[i * 2] = charset[b >> 4];
        out[i * 2 + 1] = charset[b & 0x0f];
    }
    return out;
}

fn extractChecksumHex(raw: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.findScalar(u8, trimmed, ' ')) |space_idx| {
        return trimmed[0..space_idx];
    }
    return if (trimmed.len >= 64) trimmed[0..64] else null;
}

pub fn extractTarGz(alloc: Allocator, archive_path: []const u8, dest_dir: []const u8) !void {
    const result = std.process.run(alloc, io_mod.getIo(), .{
        .argv = &.{ "tar", "-xzf", archive_path, "-C", dest_dir },
    }) catch return error.ExtractionFailed;
    defer alloc.free(result.stdout);
    defer alloc.free(result.stderr);
    switch (result.term) {
        .exited => |code| if (code != 0) return error.ExtractionFailed,
        else => return error.ExtractionFailed,
    }
}

pub fn extractReleaseArchive(alloc: Allocator, archive_path: []const u8, dest_dir: []const u8) !void {
    if (comptime builtin.os.tag == .windows) {
        return extractZip(archive_path, dest_dir);
    }
    return extractTarGz(alloc, archive_path, dest_dir);
}

fn extractZip(archive_path: []const u8, dest_dir: []const u8) !void {
    const zio = io_mod.getIo();
    var file = std.Io.Dir.openFileAbsolute(zio, archive_path, .{}) catch return error.ExtractionFailed;
    defer file.close(zio);
    var read_buffer: [8192]u8 = undefined;
    var reader = file.reader(zio, &read_buffer);
    var dest = std.Io.Dir.openDirAbsolute(zio, dest_dir, .{ .iterate = true }) catch return error.ExtractionFailed;
    defer dest.close(zio);
    std.zip.extract(dest, &reader, .{ .allow_backslashes = true }) catch return error.ExtractionFailed;
}

pub fn replaceBinary(new_path: []const u8, target_path: []const u8) !void {
    if (comptime builtin.os.tag == .windows) {
        return replaceBinaryWindows(new_path, target_path);
    }
    std.Io.Dir.renameAbsolute(new_path, target_path, io_mod.getIo()) catch {
        copyBinary(new_path, target_path) catch return error.ReplaceFailed;
        return;
    };
}

fn replaceBinaryWindows(new_path: []const u8, target_path: []const u8) !void {
    const zio = io_mod.getIo();
    var backup_buf: [std.fs.max_path_bytes]u8 = undefined;
    var backup_path = std.fmt.bufPrint(&backup_buf, "{s}.old", .{target_path}) catch return error.ReplaceFailed;
    std.Io.Dir.deleteFileAbsolute(zio, backup_path) catch {};
    if (std.Io.Dir.renameAbsolute(target_path, backup_path, zio)) |_| {} else |_| {
        backup_path = std.fmt.bufPrint(&backup_buf, "{s}.old-{d}", .{ target_path, io_mod.milliTimestamp() }) catch return error.ReplaceFailed;
        std.Io.Dir.renameAbsolute(target_path, backup_path, zio) catch {
            std.Io.Dir.renameAbsolute(new_path, target_path, zio) catch return error.ReplaceFailed;
            return;
        };
    }
    std.Io.Dir.renameAbsolute(new_path, target_path, zio) catch {
        std.Io.Dir.renameAbsolute(backup_path, target_path, zio) catch {};
        return error.ReplaceFailed;
    };
    std.Io.Dir.deleteFileAbsolute(zio, backup_path) catch {};
}

pub const ExecutablePathError = error{
    SelfExeNotFound,
    PathTooLong,
};

pub fn currentExecutablePath(out: []u8) ExecutablePathError![]const u8 {
    const n = std.process.executablePath(io_mod.getIo(), out) catch |err| switch (err) {
        error.NameTooLong => return error.PathTooLong,
        else => return error.SelfExeNotFound,
    };
    const path = out[0..n];
    const linux_deleted_suffix = " (deleted)";
    if (builtin.os.tag == .linux and std.mem.endsWith(u8, path, linux_deleted_suffix)) {
        return path[0 .. path.len - linux_deleted_suffix.len];
    }
    return path;
}

fn copyBinary(src_path: []const u8, dest_path: []const u8) !void {
    const zio = io_mod.getIo();
    var src = std.Io.Dir.openFileAbsolute(zio, src_path, .{}) catch return error.ReplaceFailed;
    defer src.close(zio);
    const stat = src.stat(zio) catch return error.ReplaceFailed;
    std.Io.Dir.deleteFileAbsolute(zio, dest_path) catch {};
    var dest = std.Io.Dir.createFileAbsolute(zio, dest_path, .{}) catch return error.ReplaceFailed;
    defer dest.close(zio);
    var rbuf: [8192]u8 = undefined;
    var r = src.readerStreaming(zio, &rbuf);
    var transfer_buf: [64 * 1024]u8 = undefined;
    while (true) {
        const n = r.interface.readSliceShort(&transfer_buf) catch return error.ReplaceFailed;
        if (n == 0) break;
        dest.writeStreamingAll(zio, transfer_buf[0..n]) catch return error.ReplaceFailed;
    }
    dest.setPermissions(zio, stat.permissions) catch {};
}

fn writeTempFile(dir: std.Io.Dir, name: []const u8, content: []const u8) !void {
    var file = try dir.createFile(io_mod.getIo(), name, .{ .truncate = true });
    defer file.close(io_mod.getIo());
    try file.writeStreamingAll(io_mod.getIo(), content);
}

fn readAbsoluteFile(alloc: Allocator, path: []const u8) ![]u8 {
    var file = try std.Io.Dir.openFileAbsolute(io_mod.getIo(), path, .{});
    defer file.close(io_mod.getIo());
    return io_mod.readFileToEnd(alloc, &file, 1024 * 1024);
}
