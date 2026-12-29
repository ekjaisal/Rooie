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
const session = @import("session.zig");
const session_codec = @import("session_codec.zig");
const session_log = @import("session_log.zig");

const Allocator = std.mem.Allocator;

pub const CandidateStorage = enum {
    conversation,
};

pub const ProjectionState = enum {
    current,
    stale,
    replayed,
    missing,
    invalid,
};

pub const DiscoveryCause = enum {
    listable,
    workspace_mismatch,
    authority_transition,
    missing_authority,
    invalid_authority,
    missing_manifest,
    invalid_manifest,
    unsupported_schema,
    unsafe_path,
};

pub const SessionSummary = struct {
    id: []u8,
    workspace_root: ?[]u8 = null,
    origin_workspace_root: ?[]u8 = null,
    title: ?[]u8 = null,
    preview: ?[]u8 = null,
    display_metadata_present: bool = false,
    created_at_ms: i64,
    updated_at_ms: i64,
    conversation_language: session.ConversationLanguage,
    history_len: usize,
    has_checkpoint: bool = false,
    has_managed_children: bool = false,
    pub fn hasResumableContent(self: SessionSummary) bool {
        return self.history_len != 0 or self.has_checkpoint or self.has_managed_children;
    }
    pub fn deinit(self: *SessionSummary, alloc: Allocator) void {
        alloc.free(self.id);
        if (self.workspace_root) |wr| alloc.free(wr);
        if (self.origin_workspace_root) |wr| alloc.free(wr);
        if (self.title) |title| alloc.free(title);
        if (self.preview) |preview| alloc.free(preview);
        self.* = undefined;
    }
};

pub const ResumableSessionContinuation = struct {
    updated_at_ms: i64,
    id: []const u8,
};

pub const ResumableSessionPage = struct {
    summaries: std.ArrayList(SessionSummary) = .empty,
    has_more: bool = false,
    pub fn deinit(self: *ResumableSessionPage, alloc: Allocator) void {
        for (self.summaries.items) |*summary| summary.deinit(alloc);
        self.summaries.deinit(alloc);
        self.* = undefined;
    }
};

pub const SessionListScope = enum {
    current_workspace,
    all_workspaces,
};

pub const SessionListPage = struct {
    summaries: std.ArrayList(SessionSummary) = .empty,
    has_more: bool = false,
    skipped_invalid: usize = 0,
    pub fn deinit(self: *SessionListPage, alloc: Allocator) void {
        for (self.summaries.items) |*summary| summary.deinit(alloc);
        self.summaries.deinit(alloc);
        self.* = undefined;
    }
};

pub const LoadedWritableSession = session_log.LoadedWritableSession;

pub const ResumeTarget = union(enum) {
    last,
    id: []const u8,
};

pub const ResumeOptions = struct {
    seed_preferences: ?session_codec.DurableSessionPreferences = null,
    log: session_log.Options = .{},
};

pub const ReadOnlyDetail = struct {
    summary: SessionSummary,
    state: session_codec.DurableSessionState,
    pub fn deinit(self: *ReadOnlyDetail, alloc: Allocator) void {
        self.summary.deinit(alloc);
        self.state.deinit(alloc);
        self.* = undefined;
    }
};

pub const HistoryPage = struct {
    session_id: []u8,
    revision_ms: i64,
    history_len: usize,
    turns: []session.HistoryTurn,
    next_cursor: ?[]u8 = null,
    pub fn deinit(self: *HistoryPage, alloc: Allocator) void {
        alloc.free(self.session_id);
        session.freeHistoryTurnSlice(alloc, self.turns);
        if (self.next_cursor) |cursor| alloc.free(cursor);
        self.* = undefined;
    }
};

pub const SessionRecoveryStatus = enum {
    recovered,
    recovered_with_unverified_artifacts,
    indeterminate,
};

pub const SessionRecoveryResult = struct {
    source_session_id: []u8,
    recovered_session_id: []u8,
    history_len: usize,
    status: SessionRecoveryStatus = .recovered,
    usage_incomplete: bool = false,
    pub fn deinit(self: *SessionRecoveryResult, alloc: Allocator) void {
        alloc.free(self.source_session_id);
        alloc.free(self.recovered_session_id);
        self.* = undefined;
    }
};

pub const DoctorIssueKind = enum {
    authority_less_creation_orphan,
    authority_transition_pending,
    invalid_authority_transition,
    missing_authority,
    invalid_authority,
    commit_intent_pending,
    invalid_commit_intent,
    projection_missing,
    projection_invalid,
    projection_stale,
    commit_watermark_missing,
    commit_watermark_invalid,
    commit_watermark_mismatched,
    canonical_state_invalid,
    truncated_final_event_frame,
    canonical_log_large,
    canonical_log_compaction_overdue,
    canonical_log_compaction_failed,
    cleanup_candidate,
    unsafe_path,
};

pub const DoctorDiagnostic = struct {
    session_id: []u8,
    kind: DoctorIssueKind,
    bytes: ?u64 = null,
    growth_bytes: ?u64 = null,
    growth_frames: ?u64 = null,
    pub fn deinit(self: *DoctorDiagnostic, alloc: Allocator) void {
        alloc.free(self.session_id);
        self.* = undefined;
    }
};

pub const DoctorInspectionResult = struct {
    diagnostics: std.ArrayList(DoctorDiagnostic) = .empty,
    inspected_count: usize = 0,
    truncated: bool = false,
    pub fn deinit(self: *DoctorInspectionResult, alloc: Allocator) void {
        for (self.diagnostics.items) |*diagnostic| diagnostic.deinit(alloc);
        self.diagnostics.deinit(alloc);
        self.* = undefined;
    }
    pub fn takeDiagnostics(self: *DoctorInspectionResult) std.ArrayList(DoctorDiagnostic) {
        const diagnostics = self.diagnostics;
        self.diagnostics = .empty;
        return diagnostics;
    }
};

pub const DoctorInspectionOptions = struct {};

pub const StoreContext = struct {
    sessions_dir: []const u8,
    home_dir: []const u8,
    workspace_root: []const u8,
    canonical_root: session_log.Root,
};
