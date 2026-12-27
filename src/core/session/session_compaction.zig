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
const debug_trace = @import("../shared/debug_trace.zig");
const io_mod = @import("../shared/io.zig");
const result_store = @import("result_store.zig");
const platform = @import("../shared/platform.zig");
const session_event = @import("session_event.zig");
const session_replay = @import("session_replay.zig");
const types = @import("../shared/types.zig");

const Allocator = std.mem.Allocator;

const events_file = "events.jsonl";
const tmp_file = "events.jsonl.compact-tmp";
const pending_file = "events-compaction.pending";
const marker_file = "events-compaction.marker";

const inline_budget_bytes: usize = result_store.preview_bytes;

const min_log_bytes: u64 = inline_budget_bytes + 1;
const marker_max_bytes: usize = 128;
const copy_buffer_bytes: usize = 64 * 1024;

const tail_pin_bytes: u64 = 64 * 1024;

const private_file_permissions = platform.permissionsFromMode(0o600);

pub const Outcome = enum {
    compacted,
    deferred,
    skipped_small_log,
    skipped_fresh,
    no_inline_payloads,
};

pub const Options = struct {
    force: bool = false,
};

const Marker = struct {
    log_len: u64,
    tail_crc: u32,
};

const Stats = struct {
    frames_seen: usize = 0,
    frames_reencoded: usize = 0,
    spill_failures: usize = 0,
    intentionally_inline: usize = 0,
    spilled_bytes: usize = 0,
    input_bytes: u64 = 0,
    output_bytes: u64 = 0,
};

const RewriteResult = struct {
    changed: bool,
    unresolved: bool,
};

const LogLine = struct {
    bytes: []u8,
    start_offset: u64,
    next_offset: u64,
};

const SpillCandidate = struct {
    result: session_event.ConversationToolResult,
    presentation: types.CommittedFilePresentation,
    inline_bytes: usize,
};

pub fn compactIfNeeded(
    alloc: Allocator,
    dir: *io_mod.VerifiedDir,
    session_id: []const u8,
    options: Options,
) !Outcome {
    try cleanupStaleArtifacts(dir, session_id);
    const zio = io_mod.getIo();
    var event_file = openRegularFile(dir, events_file, .read_only) catch |err| switch (err) {
        error.FileNotFound => return .no_inline_payloads,
        else => return err,
    };
    defer event_file.close(zio);
    const log_len = try event_file.length(zio);
    if (log_len < min_log_bytes and !options.force) {
        debug_trace.logf("session", "event=session_log_compaction_skipped id={s} reason=small_log bytes={d}", .{ session_id, log_len });
        return .skipped_small_log;
    }
    const tail_crc = try tailPin(alloc, dir, log_len);
    if (!options.force) {
        if (try readMarker(dir)) |marker| {
            if (marker.log_len == log_len and marker.tail_crc == tail_crc) {
                debug_trace.logf("session", "event=session_log_compaction_skipped id={s} reason=fresh_marker bytes={d}", .{ session_id, log_len });
                return .skipped_fresh;
            }
        }
    }
    var stats: Stats = .{};
    const rewrite = try rewriteLog(
        alloc,
        dir,
        session_id,
        event_file,
        log_len,
        &stats,
    );
    var temp_pending = rewrite.changed;
    defer if (temp_pending) deleteIfPresent(dir, tmp_file);
    if (!rewrite.changed) {
        if (rewrite.unresolved) {
            debug_trace.logf("session", "event=session_log_compaction_deferred id={s} spill_failures={d}; retrying on next resume", .{ session_id, stats.spill_failures });
            return .deferred;
        }
        try writeMarkerBestEffort(alloc, dir, session_id, .{ .log_len = log_len, .tail_crc = tail_crc });
        debug_trace.logf(
            "session",
            "event=session_log_compaction_skipped id={s} reason={s} frames={d} intentionally_inline={d}",
            .{
                session_id,
                if (stats.intentionally_inline > 0) "no_spillable_payloads" else "no_inline_payloads",
                stats.frames_seen,
                stats.intentionally_inline,
            },
        );
        return .no_inline_payloads;
    }
    try validateCompactedLog(alloc, dir, session_id);
    const renamed_len = stats.output_bytes;
    try renameCompactedLog(alloc, dir, session_id);
    temp_pending = false;
    if (!rewrite.unresolved) {
        try writeMarkerBestEffort(
            alloc,
            dir,
            session_id,
            .{ .log_len = renamed_len, .tail_crc = try tailPin(alloc, dir, renamed_len) },
        );
    }
    debug_trace.logf(
        "session",
        "event=session_log_compacted id={s} frames={d} reencoded={d} spill_failures={d} intentionally_inline={d} spilled_bytes={d} before_bytes={d} after_bytes={d}",
        .{ session_id, stats.frames_seen, stats.frames_reencoded, stats.spill_failures, stats.intentionally_inline, stats.spilled_bytes, stats.input_bytes, stats.output_bytes },
    );
    return .compacted;
}

fn rewriteLog(
    alloc: Allocator,
    dir: *io_mod.VerifiedDir,
    session_id: []const u8,
    event_file: std.Io.File,
    log_len: u64,
    stats: *Stats,
) !RewriteResult {
    const zio = io_mod.getIo();
    var tmp = try createPrivateTempFile(dir);
    var tmp_open = true;
    var keep_tmp = false;
    defer {
        if (tmp_open) tmp.close(zio);
        if (!keep_tmp) deleteIfPresent(dir, tmp_file);
    }
    var result_dir: ?[]const u8 = null;
    defer if (result_dir) |path| alloc.free(path);
    var spill_path_failed = false;
    var unresolved = false;
    var reader_buffer: [copy_buffer_bytes]u8 = undefined;
    var reader = event_file.reader(zio, &reader_buffer);
    var copy_buffer: [copy_buffer_bytes]u8 = undefined;
    var pending_offset: u64 = 0;
    var complete_end: u64 = 0;
    var tmp_len: u64 = 0;
    var any_spill = false;
    while (true) {
        const line = readLogLine(alloc, &reader, log_len) catch |err| switch (err) {
            error.TruncatedEventFrame => break,
            else => return err,
        } orelse break;
        defer alloc.free(line.bytes);
        stats.frames_seen += 1;
        var parsed = session_event.decodeConversationFrame(alloc, line.bytes) catch |err| {
            debug_trace.logf("session", "event=session_log_compaction_aborted id={s} err={s}; keeping original log", .{ session_id, @errorName(err) });
            return err;
        };
        defer parsed.deinit();
        complete_end = line.next_offset;
        const spill = spillablePresentation(parsed.value.event) orelse continue;
        if (spill_path_failed) {
            unresolved = true;
            stats.spill_failures += 1;
            continue;
        }
        if (result_dir == null) {
            const base = io_mod.dirRealpathAlloc(alloc, dir.dir, ".") catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    debug_trace.logf("session", "event=session_log_compaction_spill_unavailable id={s} err={s}; keeping presentations inline", .{ session_id, @errorName(err) });
                    spill_path_failed = true;
                    unresolved = true;
                    stats.spill_failures += 1;
                    continue;
                },
            };
            defer alloc.free(base);
            result_dir = std.fs.path.join(alloc, &.{ base, "tool-results" }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
            };
        }
        const handle = result_store.storeDiffContent(
            alloc,
            result_dir.?,
            spill.result.call_id,
            spill.presentation.previous_content,
            spill.presentation.after_content,
        ) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.DiffContentTooLarge => {
                debug_trace.logf("session", "event=diff_content_spill_skipped call_id={s} reason=artifact_too_large inline_bytes={d}", .{ spill.result.call_id, spill.inline_bytes });
                stats.intentionally_inline += 1;
                continue;
            },
            else => {
                debug_trace.logf("session", "event=diff_content_spill_failed call_id={s} err={s}; keeping presentation inline", .{ spill.result.call_id, @errorName(err) });
                unresolved = true;
                stats.spill_failures += 1;
                continue;
            },
        };
        defer alloc.free(handle);
        try copyLogRange(event_file, &tmp, &copy_buffer, pending_offset, line.start_offset);
        tmp_len += line.start_offset - pending_offset;
        const frame = try encodeSpilledFrame(alloc, parsed.value, spill, handle);
        defer alloc.free(frame);
        try tmp.writeStreamingAll(zio, frame);
        tmp_len += frame.len;
        stats.frames_reencoded += 1;
        stats.spilled_bytes += spill.inline_bytes;
        pending_offset = line.next_offset;
        any_spill = true;
    }
    if (!any_spill) return .{ .changed = false, .unresolved = unresolved };
    try copyLogRange(event_file, &tmp, &copy_buffer, pending_offset, complete_end);
    tmp_len += complete_end - pending_offset;
    stats.input_bytes = log_len;
    stats.output_bytes = tmp_len;
    try tmp.sync(zio);
    tmp.close(zio);
    tmp_open = false;
    keep_tmp = true;
    return .{ .changed = true, .unresolved = unresolved };
}

fn spillablePresentation(event: session_event.ConversationEvent) ?SpillCandidate {
    const result = switch (event) {
        .tool_result => |value| value,
        else => return null,
    };
    const presentation = result.committed_file_presentation orelse return null;
    if (presentation.content_handle != null) return null;
    const previous_bytes = if (presentation.previous_content) |content| content.len else 0;
    const after_bytes = if (presentation.after_content) |content| content.len else 0;
    const inline_bytes = previous_bytes +| after_bytes;
    if (inline_bytes <= inline_budget_bytes) return null;
    return .{
        .result = result,
        .presentation = presentation,
        .inline_bytes = inline_bytes,
    };
}

fn encodeSpilledFrame(
    alloc: Allocator,
    envelope: session_event.ConversationEnvelope,
    spill: SpillCandidate,
    handle: []const u8,
) ![]u8 {
    var projected_presentation = spill.presentation;
    projected_presentation.previous_content = null;
    projected_presentation.after_content = null;
    projected_presentation.content_handle = handle;
    var projected_result = spill.result;
    projected_result.committed_file_presentation = projected_presentation;
    return session_event.encodeConversationFrame(alloc, .{
        .seq = envelope.seq,
        .timestamp_ms = envelope.timestamp_ms,
        .event = .{ .tool_result = projected_result },
    });
}

fn readLogLine(alloc: Allocator, reader: *std.Io.File.Reader, max_end: u64) !?LogLine {
    const start_offset = reader.logicalPos();
    const read = (try session_replay.readBufferedLine(alloc, reader, max_end, null)) orelse
        return null;
    return .{
        .bytes = read.bytes,
        .start_offset = start_offset,
        .next_offset = read.next_offset,
    };
}

fn copyLogRange(
    source: std.Io.File,
    dest: *std.Io.File,
    buffer: *[copy_buffer_bytes]u8,
    start: u64,
    end: u64,
) !void {
    const zio = io_mod.getIo();
    var offset = start;
    while (offset < end) {
        const want: usize = @intCast(@min(buffer.len, end - offset));
        const n = try source.readPositional(zio, &.{buffer[0..want]}, offset);
        if (n == 0) return error.UnexpectedEndOfFile;
        try dest.writeStreamingAll(zio, buffer[0..n]);
        offset += n;
    }
}

fn validateCompactedLog(alloc: Allocator, dir: *io_mod.VerifiedDir, session_id: []const u8) !void {
    const zio = io_mod.getIo();
    var file = try openRegularFile(dir, tmp_file, .read_only);
    defer file.close(zio);
    const len = try file.length(zio);
    var reader_buffer: [copy_buffer_bytes]u8 = undefined;
    var reader = file.reader(zio, &reader_buffer);
    var last_seq: u64 = 0;
    var latest_checkpoint_coverage: u64 = 0;
    var turn_open = false;
    var pending_tool_calls: std.ArrayList(session_event.PendingToolCall) = .empty;
    defer {
        for (pending_tool_calls.items) |pending| {
            alloc.free(@constCast(pending.call_id));
            alloc.free(@constCast(pending.tool_name));
        }
        pending_tool_calls.deinit(alloc);
    }
    var frames: usize = 0;
    while (true) {
        const line = (try readLogLine(alloc, &reader, len)) orelse break;
        defer alloc.free(line.bytes);
        var parsed = try session_event.decodeConversationFrame(alloc, line.bytes);
        defer parsed.deinit();
        const envelope = parsed.value;
        try session_event.validateConversationTransition(.{
            .last_seq = last_seq,
            .latest_checkpoint_coverage = latest_checkpoint_coverage,
            .pending_tool_calls = pending_tool_calls.items,
        }, envelope);
        switch (envelope.event) {
            .user => {
                if (turn_open) return error.InvalidConversationFrame;
                turn_open = true;
            },
            .turn_completed, .interrupted => {
                if (!turn_open) return error.InvalidConversationFrame;
                turn_open = false;
            },
            .assistant, .tool_call, .tool_result, .steering => {
                if (!turn_open) return error.InvalidConversationFrame;
            },
            .context_checkpoint => {
                latest_checkpoint_coverage = envelope.event.context_checkpoint.covers_through_seq;
            },
        }
        try trackPendingToolCall(alloc, &pending_tool_calls, envelope);
        last_seq = envelope.seq;
        frames += 1;
    }
    debug_trace.logf("session", "event=session_log_compaction_verified id={s} frames={d} bytes={d}", .{ session_id, frames, len });
}

fn trackPendingToolCall(
    alloc: Allocator,
    pending: *std.ArrayList(session_event.PendingToolCall),
    envelope: session_event.ConversationEnvelope,
) !void {
    switch (envelope.event) {
        .tool_call => |call| {
            const call_id = try alloc.dupe(u8, call.call_id);
            errdefer alloc.free(call_id);
            const tool_name = try alloc.dupe(u8, call.tool_name);
            errdefer alloc.free(tool_name);
            try pending.append(alloc, .{ .call_id = call_id, .tool_name = tool_name, .seq = envelope.seq });
        },
        .tool_result => |result| {
            for (pending.items, 0..) |item, index| {
                if (std.mem.eql(u8, item.call_id, result.call_id)) {
                    const removed = pending.orderedRemove(index);
                    alloc.free(@constCast(removed.call_id));
                    alloc.free(@constCast(removed.tool_name));
                    break;
                }
            }
        },
        .interrupted => {
            for (pending.items) |item| {
                alloc.free(@constCast(item.call_id));
                alloc.free(@constCast(item.tool_name));
            }
            pending.clearRetainingCapacity();
        },
        else => {},
    }
}

fn openRegularFile(
    dir: *io_mod.VerifiedDir,
    name: []const u8,
    mode: std.Io.Dir.OpenFileOptions.Mode,
) !std.Io.File {
    return io_mod.openExistingRegularFile(dir.dir, name, mode);
}

fn createPrivateTempFile(dir: *io_mod.VerifiedDir) !std.Io.File {
    const zio = io_mod.getIo();
    var file = dir.dir.createFile(zio, tmp_file, .{
        .read = true,
        .truncate = false,
        .exclusive = true,
        .permissions = private_file_permissions,
        .resolve_beneath = true,
    }) catch |err| switch (err) {
        error.IsDir, error.NotDir, error.SymLinkLoop, error.PathAlreadyExists => return error.DurablePathUnsafe,
        else => return err,
    };
    errdefer file.close(zio);
    file.setPermissions(zio, private_file_permissions) catch
        return error.PrivateStatePermissionsUnsupported;
    try io_mod.verifyOpenedRegularFile(try file.stat(zio), .read_write);
    return file;
}

fn renameCompactedLog(
    alloc: Allocator,
    dir: *io_mod.VerifiedDir,
    session_id: []const u8,
) !void {
    const zio = io_mod.getIo();
    var temp = try openRegularFile(dir, tmp_file, .read_only);
    temp.close(zio);
    var current = try openRegularFile(dir, events_file, .read_only);
    current.close(zio);
    try io_mod.durableReplaceVerified(alloc, dir, pending_file, "1\n");
    try dir.dir.rename(tmp_file, dir.dir, events_file, zio);
    io_mod.syncVerifiedDir(dir.dir) catch |err| {
        debug_trace.logf("session", "event=session_log_compaction_durability_uncertain id={s} err={s}", .{ session_id, @errorName(err) });
        return error.SessionCompactionPersistenceUncertain;
    };
    clearPendingFenceBestEffort(dir, session_id);
}

fn tailPin(alloc: Allocator, dir: *io_mod.VerifiedDir, log_len: u64) !u32 {
    if (log_len == 0) return 0;
    const zio = io_mod.getIo();
    var file = try openRegularFile(dir, events_file, .read_only);
    defer file.close(zio);
    const tail_bytes: u64 = @min(log_len, tail_pin_bytes);
    const start = log_len - tail_bytes;
    const buffer = try alloc.alloc(u8, @intCast(tail_bytes));
    defer alloc.free(buffer);
    var offset: u64 = start;
    while (offset < log_len) {
        const n = try file.readPositional(zio, &.{buffer[@intCast(offset - start)..]}, offset);
        if (n == 0) return error.UnexpectedEndOfFile;
        offset += n;
    }
    return std.hash.Crc32.hash(buffer);
}

fn readMarker(dir: *io_mod.VerifiedDir) !?Marker {
    const zio = io_mod.getIo();
    var file = openRegularFile(dir, marker_file, .read_only) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer file.close(zio);
    var buffer: [marker_max_bytes]u8 = undefined;
    const n = try file.readPositional(zio, &.{&buffer}, 0);
    var iterator = std.mem.tokenizeScalar(u8, buffer[0..n], '\n');
    const len_line = iterator.next() orelse return null;
    const crc_line = iterator.next() orelse return null;
    const log_len = std.fmt.parseInt(u64, std.mem.trim(u8, len_line, " \r"), 10) catch return null;
    const tail_crc = std.fmt.parseInt(u32, std.mem.trim(u8, crc_line, " \r"), 10) catch return null;
    return .{ .log_len = log_len, .tail_crc = tail_crc };
}

fn writeMarkerBestEffort(
    alloc: Allocator,
    dir: *io_mod.VerifiedDir,
    session_id: []const u8,
    marker: Marker,
) !void {
    const text = try std.fmt.allocPrint(alloc, "{d}\n{d}\n", .{ marker.log_len, marker.tail_crc });
    defer alloc.free(text);
    io_mod.durableReplaceVerified(alloc, dir, marker_file, text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => debug_trace.logf("session", "event=session_log_compaction_marker_unavailable id={s} err={s}; future resume will rescan", .{ session_id, @errorName(err) }),
    };
}

fn deleteRegularIfPresent(dir: *io_mod.VerifiedDir, name: []const u8) !bool {
    const stat = dir.dir.statFile(io_mod.getIo(), name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return false,
        error.NotDir, error.SymLinkLoop => return error.DurablePathUnsafe,
        else => return err,
    };
    if (stat.kind != .file or stat.nlink != 1) return error.DurablePathUnsafe;
    try dir.dir.deleteFile(io_mod.getIo(), name);
    return true;
}

fn deleteIfPresent(dir: *io_mod.VerifiedDir, name: []const u8) void {
    _ = deleteRegularIfPresent(dir, name) catch |err| {
        debug_trace.logf("session", "session compaction cleanup failed name={s} err={s}", .{ name, @errorName(err) });
    };
}

fn clearPendingFenceBestEffort(dir: *io_mod.VerifiedDir, session_id: []const u8) void {
    const removed = deleteRegularIfPresent(dir, pending_file) catch |err| {
        debug_trace.logf("session", "event=session_log_compaction_fence_retained id={s} err={s}", .{ session_id, @errorName(err) });
        return;
    };
    if (!removed) return;
    io_mod.syncVerifiedDir(dir.dir) catch |err| {
        debug_trace.logf("session", "event=session_log_compaction_fence_cleanup_uncertain id={s} err={s}", .{ session_id, @errorName(err) });
    };
}

fn recoverPendingReplacement(dir: *io_mod.VerifiedDir, session_id: []const u8) !void {
    const stat = dir.dir.statFile(io_mod.getIo(), pending_file, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => {
            debug_trace.logf("session", "event=session_log_compaction_recovery_uncertain id={s} err={s}", .{ session_id, @errorName(err) });
            return error.SessionCompactionPersistenceUncertain;
        },
    };
    if (stat.kind != .file or stat.nlink != 1) {
        debug_trace.logf("session", "event=session_log_compaction_recovery_uncertain id={s} err=unsafe_pending_fence", .{session_id});
        return error.SessionCompactionPersistenceUncertain;
    }
    io_mod.syncVerifiedDir(dir.dir) catch |err| {
        debug_trace.logf("session", "event=session_log_compaction_recovery_uncertain id={s} err={s}", .{ session_id, @errorName(err) });
        return error.SessionCompactionPersistenceUncertain;
    };
    _ = deleteRegularIfPresent(dir, tmp_file) catch
        return error.SessionCompactionPersistenceUncertain;
    _ = deleteRegularIfPresent(dir, pending_file) catch
        return error.SessionCompactionPersistenceUncertain;
    io_mod.syncVerifiedDir(dir.dir) catch |err| {
        debug_trace.logf("session", "event=session_log_compaction_recovery_uncertain id={s} err={s}", .{ session_id, @errorName(err) });
        return error.SessionCompactionPersistenceUncertain;
    };
    debug_trace.logf("session", "event=session_log_compaction_recovered id={s}", .{session_id});
}

fn cleanupStaleArtifacts(dir: *io_mod.VerifiedDir, session_id: []const u8) !void {
    try recoverPendingReplacement(dir, session_id);
    var removed: usize = 0;
    if (try deleteRegularIfPresent(dir, tmp_file)) removed += 1;
    if (removed > 0) {
        debug_trace.logf("session", "event=session_log_compaction_cleanup id={s} stale_tmp_files={d}", .{ session_id, removed });
    }
}
