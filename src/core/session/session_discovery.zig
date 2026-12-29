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
const mem_utils = @import("../shared/mem_utils.zig");
const session = @import("session.zig");
const session_codec = @import("session_codec.zig");
const session_child_store = @import("session_child_store.zig");
const session_event = @import("session_event.zig");
const session_log = @import("session_log.zig");
const session_display_metadata = @import("session_display_metadata.zig");
const session_replay = @import("session_replay.zig");
const Allocator = std.mem.Allocator;

const authority = @import("session_authority.zig");
const paths = @import("session_store_paths.zig");
const types = @import("session_store_types.zig");

const openSessionFile = authority.openSessionFile;
const sessionDirPath = paths.sessionDirPath;
const CandidateStorage = types.CandidateStorage;
const DiscoveryCause = types.DiscoveryCause;
const DoctorDiagnostic = types.DoctorDiagnostic;
const DoctorInspectionOptions = types.DoctorInspectionOptions;
const DoctorIssueKind = types.DoctorIssueKind;
const ProjectionState = types.ProjectionState;
const SessionSummary = types.SessionSummary;
const StoreContext = types.StoreContext;

pub const DiscoveryMode = enum {
    read_only_list,
    global_read_only_last,
    workspace_writable_last,
};

const DiscoveryOutcome = enum {
    selected,
    retained,
    excluded,
    skipped,
};

pub const DiscoveryCandidateMetadata = struct {
    id: []const u8,
    storage: CandidateStorage,
    projection_state: ProjectionState,
};

pub const ReadOnlyCandidate = struct {
    summary: SessionSummary,
    storage: CandidateStorage,
    projection_state: ProjectionState,
    subagent_child: ?bool = null,
    pub fn deinit(self: *ReadOnlyCandidate, alloc: Allocator) void {
        self.summary.deinit(alloc);
        self.* = undefined;
    }
};

pub fn freeDoctorDiagnostics(
    alloc: Allocator,
    diagnostics: *std.ArrayList(DoctorDiagnostic),
) void {
    for (diagnostics.items) |*diagnostic| diagnostic.deinit(alloc);
    diagnostics.deinit(alloc);
}

pub fn appendDoctorDiagnostic(
    diagnostics: *std.ArrayList(DoctorDiagnostic),
    alloc: Allocator,
    session_id: []const u8,
    kind: DoctorIssueKind,
    bytes: ?u64,
) !void {
    const owned_id = try alloc.dupe(u8, session_id);
    errdefer mem_utils.free(alloc, owned_id);
    try diagnostics.append(alloc, .{
        .session_id = owned_id,
        .kind = kind,
        .bytes = bytes,
    });
}

pub fn inspectDoctorSession(
    ctx: StoreContext,
    alloc: Allocator,
    diagnostics: *std.ArrayList(DoctorDiagnostic),
    session_dir: *io_mod.VerifiedDir,
    session_id: []const u8,
    _: DoctorInspectionOptions,
) !void {
    if (try session_log.hasConversationMetadata(alloc, session_dir)) {
        var root = ctx.canonical_root;
        var state = root.loadReadOnly(alloc, session_id, .{}) catch |err| {
            try appendDoctorDiagnostic(
                diagnostics,
                alloc,
                session_id,
                if (err == error.SessionPathUnsafe)
                    .unsafe_path
                else
                    .canonical_state_invalid,
                null,
            );
            return;
        };
        state.deinit(alloc);
        if (try session_log.has_recoverable_truncated_final_event_frame(alloc, session_dir)) {
            try appendDoctorDiagnostic(
                diagnostics,
                alloc,
                session_id,
                .truncated_final_event_frame,
                null,
            );
        }
        try inspectDoctorManagedChildren(
            ctx,
            alloc,
            diagnostics,
            session_dir,
            session_id,
        );
        return;
    }
    var candidate = classifyReadOnlyCandidate(
        alloc,
        session_dir,
        session_id,
    ) catch |err| {
        try appendDoctorDiagnostic(
            diagnostics,
            alloc,
            session_id,
            if (err == error.SessionPathUnsafe)
                .unsafe_path
            else
                .canonical_state_invalid,
            null,
        );
        return;
    };
    candidate.deinit(alloc);
    try inspectDoctorManagedChildren(
        ctx,
        alloc,
        diagnostics,
        session_dir,
        session_id,
    );
}

fn inspectDoctorManagedChildren(
    ctx: StoreContext,
    alloc: Allocator,
    diagnostics: *std.ArrayList(DoctorDiagnostic),
    session_dir: *io_mod.VerifiedDir,
    session_id: []const u8,
) !void {
    const display_path = try sessionDirPath(alloc, ctx.sessions_dir, session_id);
    defer alloc.free(display_path);
    var capability = session_child_store.SessionChildCapability.init(
        alloc,
        session_dir.dir,
        display_path,
        .read_only,
    ) catch |err| {
        if (err == error.OutOfMemory) return err;
        try appendDoctorDiagnostic(diagnostics, alloc, session_id, .unsafe_path, null);
        return;
    };
    defer capability.deinit();
    const child_kinds = [_]session_child_store.ManagedChildKind{
        .command_artifacts,
        .browser_artifacts,
        .tool_results,
        .subagent_control,
    };
    for (child_kinds) |kind| {
        var entries = capability.iterate(alloc, kind) catch |err| {
            if (err == error.OutOfMemory) return err;
            try appendDoctorDiagnostic(diagnostics, alloc, session_id, .unsafe_path, null);
            return;
        };
        entries.deinit();
    }
}

pub fn classifyReadOnlyCandidate(
    alloc: Allocator,
    session_dir: *io_mod.VerifiedDir,
    session_id: []const u8,
) !ReadOnlyCandidate {
    return classifyReadOnlyCandidateWithCancellation(alloc, session_dir, session_id, null);
}

pub fn classifyReadOnlyCandidateCancellable(
    alloc: Allocator,
    session_dir: *io_mod.VerifiedDir,
    session_id: []const u8,
    cancelled: *const std.atomic.Value(bool),
) !ReadOnlyCandidate {
    return classifyReadOnlyCandidateWithCancellation(alloc, session_dir, session_id, cancelled);
}

fn classifyReadOnlyCandidateWithCancellation(
    alloc: Allocator,
    session_dir: *io_mod.VerifiedDir,
    session_id: []const u8,
    cancelled: ?*const std.atomic.Value(bool),
) !ReadOnlyCandidate {
    if (cancelled) |stop| {
        if (stop.load(.acquire)) return error.Cancelled;
    }
    if (try session_log.readConversationMetadata(alloc, session_dir)) |value| {
        var metadata = value;
        defer metadata.deinit();
        return classifyConversationCandidate(alloc, session_dir, session_id, metadata.value, cancelled);
    }
    if (cancelled) |stop| {
        if (stop.load(.acquire)) return error.Cancelled;
    }
    return error.UnsupportedSessionSchema;
}

fn classifyConversationCandidate(
    alloc: Allocator,
    session_dir: *io_mod.VerifiedDir,
    session_id: []const u8,
    metadata: session_codec.SessionMetadata,
    cancelled: ?*const std.atomic.Value(bool),
) !ReadOnlyCandidate {
    if (!std.mem.eql(u8, metadata.id, session_id)) {
        return error.InvalidSessionFormat;
    }
    const event_stat = try session_dir.dir.statFile(
        io_mod.getIo(),
        "events.jsonl",
        .{ .follow_symlinks = false },
    );
    if (event_stat.kind != .file or event_stat.nlink != 1) {
        return error.SessionPathUnsafe;
    }
    var history_len: usize = 0;
    var has_checkpoint = false;
    if (event_stat.size > 0) {
        var event_file = try openSessionFile(session_dir, "events.jsonl", .read_only);
        defer event_file.close(io_mod.getIo());
        var offset: u64 = 0;
        var buffer: [8192]u8 = undefined;
        var reader = event_file.reader(io_mod.getIo(), &buffer);
        while (offset < event_stat.size) {
            const read = session_replay.readBufferedLine(alloc, &reader, event_stat.size, cancelled);
            const line = read catch |err| switch (err) {
                error.TruncatedEventFrame => break,
                else => return err,
            } orelse break;
            defer alloc.free(line.bytes);
            var decoded = try session_event.decodeConversationFrame(alloc, line.bytes);
            defer decoded.deinit();
            switch (decoded.value.event) {
                .context_checkpoint => has_checkpoint = true,
                .turn_completed, .interrupted => history_len = std.math.add(
                    usize,
                    history_len,
                    1,
                ) catch return error.InvalidSessionFormat,
                else => {},
            }
            offset = line.next_offset;
        }
    }
    const id = try alloc.dupe(u8, metadata.id);
    errdefer mem_utils.free(alloc, id);
    const origin = try alloc.dupe(u8, metadata.origin_workspace_root);
    errdefer mem_utils.free(alloc, origin);
    const workspace = try alloc.dupe(u8, metadata.workspace_root);
    errdefer mem_utils.free(alloc, workspace);
    const title = if (metadata.title) |value| try alloc.dupe(u8, value) else null;
    return .{
        .summary = .{
            .id = id,
            .workspace_root = workspace,
            .origin_workspace_root = origin,
            .title = title,
            .created_at_ms = metadata.created_at_ms,
            .updated_at_ms = if (history_len == 0 and !has_checkpoint)
                metadata.updated_at_ms
            else
                @max(
                    metadata.updated_at_ms,
                    std.math.cast(
                        i64,
                        @divFloor(event_stat.mtime.nanoseconds, std.time.ns_per_ms),
                    ) orelse std.math.maxInt(i64),
                ),
            .conversation_language = session.ConversationLanguage.fromSlice(
                metadata.conversation_language,
            ) catch return error.InvalidSessionFormat,
            .history_len = history_len,
            .has_checkpoint = has_checkpoint,
        },
        .storage = .conversation,
        .projection_state = .current,
        .subagent_child = metadata.subagent_child,
    };
}

pub fn summaryFromState(
    alloc: Allocator,
    state: session_codec.DurableSessionState,
) !SessionSummary {
    const id = try alloc.dupe(u8, state.id);
    errdefer mem_utils.free(alloc, id);
    const origin_workspace_root = try alloc.dupe(u8, state.origin_workspace_root);
    errdefer mem_utils.free(alloc, origin_workspace_root);
    const workspace_root = try alloc.dupe(u8, state.workspace_root);
    errdefer mem_utils.free(alloc, workspace_root);
    var display = try session_display_metadata.deriveFromHistory(alloc, state.history);
    errdefer display.deinit(alloc);
    return .{
        .id = id,
        .workspace_root = workspace_root,
        .origin_workspace_root = origin_workspace_root,
        .title = display.title,
        .preview = display.preview,
        .display_metadata_present = display.present,
        .created_at_ms = state.created_at_ms,
        .updated_at_ms = state.updated_at_ms,
        .conversation_language = state.conversation_language,
        .history_len = state.history.len,
    };
}

pub fn logDiscovery(
    mode: DiscoveryMode,
    session_id: []const u8,
    storage: ?CandidateStorage,
    projection: ?ProjectionState,
    cause: DiscoveryCause,
    outcome: DiscoveryOutcome,
    err: ?anyerror,
) void {
    if (err == null and outcome != .selected) return;
    debug_trace.logf(
        "core",
        "session discovery mode={s} cause={s} storage_format={s} projection_state={s} validated_candidate_id={s} outcome={s} error={s}",
        .{
            @tagName(mode),
            @tagName(cause),
            if (storage) |value| @tagName(value) else "unknown",
            if (projection) |value| @tagName(value) else "unknown",
            session_id,
            @tagName(outcome),
            if (err) |value| @errorName(value) else "none",
        },
    );
}

pub fn logDiscoveryError(
    mode: DiscoveryMode,
    session_id: []const u8,
    storage: ?CandidateStorage,
    projection: ?ProjectionState,
    err: anyerror,
) void {
    logDiscovery(
        mode,
        session_id,
        storage,
        projection,
        discoveryCause(err),
        if (err == error.SessionProjectionStale) .retained else .excluded,
        err,
    );
}

fn discoveryCause(err: anyerror) DiscoveryCause {
    return switch (err) {
        error.SessionProjectionStale => .listable,
        error.SessionAuthorityBoundaryUnavailable => .authority_transition,
        error.SessionNotFound => .missing_manifest,
        error.UnsupportedSessionSchema => .unsupported_schema,
        error.SessionPathUnsafe, error.DurablePathUnsafe => .unsafe_path,
        else => .invalid_manifest,
    };
}
