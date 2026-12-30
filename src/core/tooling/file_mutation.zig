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
const diff_mod = @import("../output/diff.zig");
const file_mutation_contract = @import("file_mutation_contract.zig");
const io_mod = @import("../shared/io.zig");
const pathing = @import("../workspace/pathing.zig");
const text_utils = @import("../shared/text_utils.zig");
const types = @import("../shared/types.zig");

const testing_permissions = if (builtin.is_test)
    @import("../permissions/permissions.zig")
else
    struct {};
const testing_builtin_tools = if (builtin.is_test)
    @import("../../builtins/tools.zig")
else
    struct {};
const testing_write_file = if (builtin.is_test)
    @import("../../tools/filesystem/write_file.zig")
else
    struct {};
const testing_edit_file = if (builtin.is_test)
    @import("../../tools/filesystem/edit_file.zig")
else
    struct {};
const platform = @import("../shared/platform.zig");

const Allocator = std.mem.Allocator;
const PreparedFileMutation = file_mutation_contract.PreparedFileMutation;
const PolicyEvaluatedFileTargets = file_mutation_contract.PolicyEvaluatedFileTargets;

const max_content_bytes: usize = 4 * 1024 * 1024;
const max_total_content_bytes: usize = 8 * 1024 * 1024;

pub const ParentCleanupResidueReason = enum {
    not_empty,
    identity_changed,
    remove_failed,
};

pub const CreatedParentResidue = struct {
    component_index: usize,
    path_end: usize,
    permission_target_index: usize,
    observed_identity: ?file_mutation_contract.FileIdentity,
    reason: ParentCleanupResidueReason,
};

pub const ApplyRejectionReason = enum {
    binding_mismatch,
    stale_preimage,
    cancelled,
    traversal_changed,
    staged_source_changed,
    io_failure,
};

pub const ApplyRejection = struct {
    reason: ApplyRejectionReason,
    created_parent_residue: []const CreatedParentResidue,
};

pub const ChangeTrackerHandoff = struct {
    kind: file_mutation_contract.Kind,
    raw_path: []const u8,
    previous_content: ?[]const u8,
    committed_at_ms: i64,
};

pub const FullViewSnapshot = struct {
    after_content: []const u8,
    lifecycle_id: types.ToolLifecycleId,
};

pub const CommittedFileHandoff = struct {
    preview: diff_mod.FileChangePreview,
    tracker: ChangeTrackerHandoff,
    full_view: ?FullViewSnapshot = null,
    pub fn init(
        preview: diff_mod.FileChangePreview,
        tracker: ChangeTrackerHandoff,
    ) CommittedFileHandoff {
        return .{
            .preview = preview,
            .tracker = tracker,
        };
    }
    pub fn deinit(self: CommittedFileHandoff, alloc: Allocator) void {
        alloc.free(@constCast(self.preview.path));
        for (self.preview.lines) |line| alloc.free(@constCast(line.text));
        alloc.free(@constCast(self.preview.lines));
        alloc.free(@constCast(self.tracker.raw_path));
        if (self.tracker.previous_content) |content| {
            alloc.free(@constCast(content));
        }
        if (self.full_view) |full_view| {
            alloc.free(@constCast(full_view.after_content));
            alloc.free(@constCast(full_view.lifecycle_id.call_id));
        }
    }
    pub fn attachFullView(
        self: *CommittedFileHandoff,
        alloc: Allocator,
        after_content: []const u8,
        lifecycle_id: types.ToolLifecycleId,
    ) Allocator.Error!void {
        const owned_after_content = try alloc.dupe(u8, after_content);
        errdefer alloc.free(owned_after_content);
        const owned_call_id = try alloc.dupe(u8, lifecycle_id.call_id);
        errdefer alloc.free(owned_call_id);
        self.full_view = .{
            .after_content = owned_after_content,
            .lifecycle_id = .{
                .turn_id = lifecycle_id.turn_id,
                .call_id = owned_call_id,
            },
        };
    }
};

pub const ApplyResult = union(enum) {
    rejected: ApplyRejection,
    committed: CommittedFileHandoff,
};

const target_mismatch_message =
    "file mutation preparation failed: approved target no longer matches the call";
const identity_changed_message =
    "file mutation preparation failed: approved filesystem identity changed";
const preview_too_large_message =
    "file mutation preparation failed: diff preview exceeds preparation limits";
const total_content_too_large_message =
    "file mutation preparation failed: content proof exceeds the 8 MiB preparation limit";

const FileMutationPrepareError = error{
    OutOfMemory,
    Canceled,
    Unexpected,
    SystemResources,
    ProcessFdQuotaExceeded,
    SystemFdQuotaExceeded,
};

const FileMutationApplyError = error{
    OutOfMemory,
    ResultContractViolation,
};

const PreimageResult = union(enum) {
    preimage: file_mutation_contract.Preimage,
    semantic_failure: []const u8,
};

const PostimageResult = union(enum) {
    content: []const u8,
    semantic_failure: []const u8,
};

const PreviewResult = union(enum) {
    preview: diff_mod.FileChangePreview,
    semantic_failure: []const u8,
};

const CommitClaim = struct {
    claimed: std.atomic.Value(bool) = .init(false),
};

var target_resolution_check_count: usize = 0;

pub fn resetTargetResolutionCheckCountForTest() void {
    if (builtin.is_test) target_resolution_check_count = 0;
}

pub fn targetResolutionCheckCountForTest() usize {
    return if (builtin.is_test) target_resolution_check_count else 0;
}

pub fn prepare(
    call_alloc: std.mem.Allocator,
    call: types.ToolCall,
    input: file_mutation_contract.FileMutationInput,
    policy_targets: file_mutation_contract.PolicyEvaluatedFileTargets,
) FileMutationPrepareError!file_mutation_contract.PrepareResult {
    return prepareInternal(call_alloc, call, input, policy_targets, true);
}

pub fn prepareResolvedTarget(
    call_alloc: std.mem.Allocator,
    call: types.ToolCall,
    input: file_mutation_contract.FileMutationInput,
    policy_targets: file_mutation_contract.PolicyEvaluatedFileTargets,
) FileMutationPrepareError!file_mutation_contract.PrepareResult {
    return prepareInternal(call_alloc, call, input, policy_targets, false);
}

fn prepareInternal(
    call_alloc: std.mem.Allocator,
    call: types.ToolCall,
    input: file_mutation_contract.FileMutationInput,
    policy_targets: file_mutation_contract.PolicyEvaluatedFileTargets,
    verify_target_resolution: bool,
) FileMutationPrepareError!file_mutation_contract.PrepareResult {
    if (policyIdentityBindingMismatch(policy_targets)) {
        return .{ .semantic_failure = identity_changed_message };
    }
    if (!policy_targets.proofValid()) {
        return .{ .semantic_failure = target_mismatch_message };
    }
    if (verify_target_resolution and !try resolvedTargetMatches(input, policy_targets)) {
        return .{ .semantic_failure = target_mismatch_message };
    }
    const preimage_result = try verifyAndReadPreimage(call_alloc, input, policy_targets);
    const preimage = switch (preimage_result) {
        .preimage => |preimage| preimage,
        .semantic_failure => |message| return .{ .semantic_failure = message },
    };
    const postimage_result = try derivePostimage(call_alloc, input, preimage);
    const after_content = switch (postimage_result) {
        .content => |content| content,
        .semantic_failure => |message| return .{ .semantic_failure = message },
    };
    const before_content = switch (preimage) {
        .absent => "",
        .present => |present| present.content,
    };
    const total_content_bytes = std.math.add(
        usize,
        before_content.len,
        after_content.len,
    ) catch return .{ .semantic_failure = total_content_too_large_message };
    if (total_content_bytes > max_total_content_bytes) {
        return .{ .semantic_failure = total_content_too_large_message };
    }
    const approval_path = switch (policy_targets.anchor.scope) {
        .external => policy_targets.canonical_target_path,
        .workspace => input.path(),
    };
    const encoded_path = text_utils.encodeTerminalSafePathTail(
        call_alloc,
        approval_path,
        diff_mod.max_encoded_path_bytes,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.PathBasenameTooLong => return .{
            .semantic_failure = preview_too_large_message,
        },
    };
    const preview_result = try buildPreview(
        call_alloc,
        encoded_path,
        preimage,
        before_content,
        after_content,
    );
    const preview = switch (preview_result) {
        .preview => |preview| preview,
        .semantic_failure => |message| return .{ .semantic_failure = message },
    };
    const review = diff_mod.FileReview.init(
        call_alloc,
        before_content,
        after_content,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ArithmeticOverflow => return .{
            .semantic_failure = preview_too_large_message,
        },
    };
    var arguments_hasher = std.crypto.hash.sha2.Sha256.init(.{});
    arguments_hasher.update(call.arguments_json);
    const commit_claim = try call_alloc.create(CommitClaim);
    commit_claim.* = .{};
    return .{ .prepared = .{
        .call_id = call.id,
        .tool_name = call.name,
        .arguments_hash = arguments_hasher.finalResult(),
        .target_path = policy_targets.canonical_target_path,
        .display_path = encoded_path.bytes,
        .policy_targets = policy_targets,
        .kind = std.meta.activeTag(input),
        .preimage = preimage,
        .after_content = after_content,
        .preview = preview,
        .review = review,
        .commit_token = commit_claim,
    } };
}

const ApplyTestControls = struct {
    ctx: ?*anyopaque = null,
    after_write_chunk: ?*const fn (?*anyopaque, usize) anyerror!void = null,
    after_stage: ?*const fn (?*anyopaque, std.Io.Dir, []const u8) anyerror!void = null,
    after_final_preimage_read: ?*const fn (?*anyopaque, std.Io.Dir, []const u8) anyerror!void = null,
    after_final_validation: ?*const fn (?*anyopaque) anyerror!void = null,
};

const CreatedParentRecord = struct {
    component_index: usize,
    path_end: usize,
    permission_target_index: usize,
    identity: file_mutation_contract.FileIdentity,
};

const PreimageValidation = union(enum) {
    valid: ?std.Io.File.Permissions,
    stale,
    io_failure,
};

const TraversalValidation = union(enum) {
    parent: std.Io.Dir,
    changed,
    io_failure,
};

const StagedSourceValidation = enum {
    valid,
    changed,
    io_failure,
};

const TargetEntryValidation = enum {
    valid,
    changed,
    io_failure,
};

const StagedWriteError = error{
    Canceled,
    IoFailure,
};

const ApplyResources = struct {
    policy: PolicyEvaluatedFileTargets,
    created: *[file_mutation_contract.max_file_target_components]CreatedParentRecord,
    realized: *[file_mutation_contract.max_file_target_components]file_mutation_contract.FileIdentity,
    residue_storage: []CreatedParentResidue,
    created_count: usize = 0,
    parent: ?std.Io.Dir = null,
    temp_name: ?[]const u8 = null,
    temp_identity: ?file_mutation_contract.FileIdentity = null,
    fn closeParent(self: *ApplyResources) void {
        if (self.parent) |parent| parent.close(io_mod.getIo());
        self.parent = null;
    }
    fn reject(
        self: *ApplyResources,
        reason: ApplyRejectionReason,
    ) ApplyResult {
        self.cleanupTemp();
        self.closeParent();
        const residues = self.cleanupCreatedParents();
        return .{ .rejected = .{
            .reason = reason,
            .created_parent_residue = residues,
        } };
    }
    fn cleanupTemp(self: *ApplyResources) void {
        const parent = self.parent orelse return;
        const temp_name = self.temp_name orelse return;
        const expected_identity = self.temp_identity orelse return;
        const actual_identity = observedFileIdentity(parent, temp_name) orelse return;
        if (!identityEql(actual_identity, expected_identity)) return;
        parent.deleteFile(io_mod.getIo(), temp_name) catch return;
        self.temp_name = null;
        self.temp_identity = null;
    }
    fn cleanupCreatedParents(
        self: *ApplyResources,
    ) []const CreatedParentResidue {
        var residue_count: usize = 0;
        var index = self.created_count;
        while (index > 0) {
            index -= 1;
            const created = self.created[index];
            if (cleanupCreatedParent(self.policy, self.realized, created)) |residue| {
                self.residue_storage[residue_count] = residue;
                residue_count += 1;
            }
        }
        return self.residue_storage[0..residue_count];
    }
};

pub fn apply(
    call_alloc: std.mem.Allocator,
    result_alloc: std.mem.Allocator,
    call: types.ToolCall,
    authorization: file_mutation_contract.FileExecutionAuthorization,
    cancel_flag: *std.atomic.Value(bool),
) FileMutationApplyError!ApplyResult {
    return applyWithTestControls(
        call_alloc,
        result_alloc,
        call,
        authorization,
        cancel_flag,
        .{},
    );
}

fn applyWithTestControls(
    call_alloc: std.mem.Allocator,
    result_alloc: std.mem.Allocator,
    call: types.ToolCall,
    authorization: file_mutation_contract.FileExecutionAuthorization,
    cancel_flag: *std.atomic.Value(bool),
    test_controls: ApplyTestControls,
) FileMutationApplyError!ApplyResult {
    const prepared = authorization.prepared orelse {
        return rejectedWithoutResidue(.binding_mismatch);
    };
    if (!applyBindingValid(call, authorization.policy_targets, prepared)) {
        return rejectedWithoutResidue(.binding_mismatch);
    }
    const commit_claim = preparedCommitClaim(prepared);
    if (commit_claim.claimed.load(.seq_cst)) {
        return error.ResultContractViolation;
    }
    if (cancel_flag.load(.seq_cst)) return rejectedWithoutResidue(.cancelled);
    const residue_storage = try call_alloc.alloc(
        CreatedParentResidue,
        prepared.policy_targets.traversal_directories.len,
    );
    const previous_content = switch (prepared.preimage) {
        .absent => null,
        .present => |present| present.content,
    };
    var handoff = try dupeCommittedFileHandoff(
        result_alloc,
        prepared.preview,
        prepared.kind,
        prepared.target_path,
        previous_content,
    );
    var handoff_owned = true;
    defer if (handoff_owned) handoff.deinit(result_alloc);
    var created: [file_mutation_contract.max_file_target_components]CreatedParentRecord =
        undefined;
    var realized: [file_mutation_contract.max_file_target_components]file_mutation_contract.FileIdentity =
        undefined;
    var resources: ApplyResources = .{
        .policy = prepared.policy_targets,
        .created = &created,
        .realized = &realized,
        .residue_storage = residue_storage,
    };
    defer resources.closeParent();
    if (realizeTraversal(&resources)) |reason| return resources.reject(reason);
    const parent = resources.parent.?;
    const target_name = prepared.policy_targets.component(
        prepared.policy_targets.anchor.relative_components[
            prepared.policy_targets.anchor.relative_components.len - 1
        ],
    );
    const initial_preimage = validatePreimage(
        parent,
        target_name,
        prepared,
        null,
        null,
        null,
    );
    const destination_permissions = switch (initial_preimage) {
        .valid => |permissions| permissions,
        .stale => return resources.reject(.stale_preimage),
        .io_failure => return resources.reject(.io_failure),
    };
    var random_bytes: [16]u8 = undefined;
    io_mod.getIo().random(&random_bytes);
    const suffix = std.fmt.bytesToHex(random_bytes, .lower);
    var temp_name_buffer: [".rooie-stage-".len + suffix.len]u8 = undefined;
    @memcpy(temp_name_buffer[0..".rooie-stage-".len], ".rooie-stage-");
    @memcpy(temp_name_buffer[".rooie-stage-".len..], suffix[0..]);
    const temp_name = temp_name_buffer[0..];
    var stage = parent.createFile(io_mod.getIo(), temp_name, .{
        .read = true,
        .truncate = false,
        .exclusive = true,
        .permissions = destination_permissions orelse .default_file,
        .resolve_beneath = true,
    }) catch return resources.reject(.io_failure);
    resources.temp_name = temp_name;
    defer stage.close(io_mod.getIo());
    const initial_stage_stat = stage.stat(io_mod.getIo()) catch
        return resources.reject(.io_failure);
    if (initial_stage_stat.kind != .file or initial_stage_stat.nlink != 1) {
        return resources.reject(.staged_source_changed);
    }
    resources.temp_identity = pathing.fileIdentity(
        pathing.descriptorDevice(stage.handle) catch return resources.reject(.io_failure),
        initial_stage_stat,
    );
    if (destination_permissions) |permissions| {
        stage.setPermissions(io_mod.getIo(), permissions) catch
            return resources.reject(.io_failure);
    }
    writeStagedContent(
        &stage,
        prepared.after_content,
        cancel_flag,
        test_controls,
    ) catch |err| {
        return resources.reject(switch (err) {
            error.Canceled => .cancelled,
            error.IoFailure => .io_failure,
        });
    };
    stage.sync(io_mod.getIo()) catch return resources.reject(.io_failure);
    if (cancel_flag.load(.seq_cst)) return resources.reject(.cancelled);
    if (test_controls.after_stage) |after_stage| {
        after_stage(test_controls.ctx, parent, temp_name) catch
            return resources.reject(.io_failure);
    }
    if (!applyBindingValid(call, authorization.policy_targets, prepared)) {
        return resources.reject(.binding_mismatch);
    }
    if (cancel_flag.load(.seq_cst)) return resources.reject(.cancelled);
    switch (validatePreimage(
        parent,
        target_name,
        prepared,
        destination_permissions,
        test_controls.ctx,
        test_controls.after_final_preimage_read,
    )) {
        .valid => {},
        .stale => return resources.reject(.stale_preimage),
        .io_failure => return resources.reject(.io_failure),
    }
    switch (validateStagedSource(
        parent,
        temp_name,
        &stage,
        resources.temp_identity.?,
        prepared.after_content,
    )) {
        .valid => {},
        .changed => return resources.reject(.staged_source_changed),
        .io_failure => return resources.reject(.io_failure),
    }
    if (cancel_flag.load(.seq_cst)) return resources.reject(.cancelled);
    const revalidated = revalidateTraversal(&resources);
    var commit_parent = switch (revalidated) {
        .parent => |revalidated_parent| revalidated_parent,
        .changed => return resources.reject(.traversal_changed),
        .io_failure => return resources.reject(.io_failure),
    };
    defer commit_parent.close(io_mod.getIo());
    switch (validateTargetEntry(
        commit_parent,
        target_name,
        prepared.policy_targets.items[0].expected_identity,
    )) {
        .valid => {},
        .changed => return resources.reject(.stale_preimage),
        .io_failure => return resources.reject(.io_failure),
    }
    switch (validateStagedSourceIdentity(
        commit_parent,
        temp_name,
        &stage,
        resources.temp_identity.?,
        prepared.after_content.len,
    )) {
        .valid => {},
        .changed => return resources.reject(.staged_source_changed),
        .io_failure => return resources.reject(.io_failure),
    }
    if (cancel_flag.load(.seq_cst)) return resources.reject(.cancelled);
    if (test_controls.after_final_validation) |after_final_validation| {
        after_final_validation(test_controls.ctx) catch
            return resources.reject(.io_failure);
    }
    if (commit_claim.claimed.cmpxchgStrong(
        false,
        true,
        .seq_cst,
        .seq_cst,
    ) != null) {
        resources.cleanupTemp();
        resources.closeParent();
        _ = resources.cleanupCreatedParents();
        return error.ResultContractViolation;
    }
    commit_parent.rename(
        temp_name,
        commit_parent,
        target_name,
        io_mod.getIo(),
    ) catch return resources.reject(.io_failure);
    resources.temp_name = null;
    resources.temp_identity = null;
    resources.closeParent();
    handoff.tracker.committed_at_ms = io_mod.milliTimestamp();
    handoff_owned = false;
    return .{ .committed = handoff };
}

fn preparedCommitClaim(prepared: PreparedFileMutation) *CommitClaim {
    return @ptrCast(@alignCast(prepared.commit_token));
}

fn dupeCommittedFileHandoff(
    alloc: Allocator,
    preview: diff_mod.FileChangePreview,
    kind: file_mutation_contract.Kind,
    raw_path: []const u8,
    previous_content: ?[]const u8,
) Allocator.Error!CommittedFileHandoff {
    const owned_path = try alloc.dupe(u8, preview.path);
    errdefer alloc.free(owned_path);
    const owned_lines = try alloc.alloc(
        diff_mod.PreviewLine,
        preview.lines.len,
    );
    errdefer alloc.free(owned_lines);
    var initialized_lines: usize = 0;
    errdefer for (owned_lines[0..initialized_lines]) |line| {
        alloc.free(@constCast(line.text));
    };
    for (preview.lines, owned_lines) |source, *destination| {
        destination.* = source;
        destination.text = try alloc.dupe(u8, source.text);
        initialized_lines += 1;
    }
    const owned_raw_path = try alloc.dupe(u8, raw_path);
    errdefer alloc.free(owned_raw_path);
    const owned_previous_content = if (previous_content) |content|
        try alloc.dupe(u8, content)
    else
        null;
    errdefer if (owned_previous_content) |content| alloc.free(content);
    return CommittedFileHandoff.init(
        .{
            .path = owned_path,
            .lines = owned_lines,
            .additions = preview.additions,
            .deletions = preview.deletions,
            .truncated = preview.truncated,
        },
        .{
            .kind = kind,
            .raw_path = owned_raw_path,
            .previous_content = owned_previous_content,
            .committed_at_ms = 0,
        },
    );
}

fn writeStagedContent(
    stage: *std.Io.File,
    content: []const u8,
    cancel_flag: *std.atomic.Value(bool),
    test_controls: ApplyTestControls,
) StagedWriteError!void {
    const chunk_bytes: usize = 64 * 1024;
    var offset: usize = 0;
    while (offset < content.len) {
        if (cancel_flag.load(.seq_cst)) return error.Canceled;
        const end = @min(offset + chunk_bytes, content.len);
        stage.writeStreamingAll(io_mod.getIo(), content[offset..end]) catch
            return error.IoFailure;
        offset = end;
        if (test_controls.after_write_chunk) |after_write_chunk| {
            after_write_chunk(test_controls.ctx, offset) catch return error.IoFailure;
        }
    }
    if (cancel_flag.load(.seq_cst)) return error.Canceled;
}

fn rejectedWithoutResidue(
    reason: ApplyRejectionReason,
) ApplyResult {
    return .{ .rejected = .{
        .reason = reason,
        .created_parent_residue = &.{},
    } };
}

fn validateStagedSource(
    parent: std.Io.Dir,
    temp_name: []const u8,
    stage: *std.Io.File,
    expected_identity: file_mutation_contract.FileIdentity,
    expected_content: []const u8,
) StagedSourceValidation {
    switch (validateStagedSourceIdentity(
        parent,
        temp_name,
        stage,
        expected_identity,
        expected_content.len,
    )) {
        .valid => {},
        .changed => return .changed,
        .io_failure => return .io_failure,
    }
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var reader_buffer: [8192]u8 = undefined;
    var reader = stage.reader(io_mod.getIo(), &reader_buffer);
    reader.seekTo(0) catch return .io_failure;
    var chunk: [8192]u8 = undefined;
    while (true) {
        const bytes_read = reader.interface.readSliceShort(&chunk) catch
            return .io_failure;
        if (bytes_read == 0) break;
        hasher.update(chunk[0..bytes_read]);
    }
    var expected_hasher = std.crypto.hash.sha2.Sha256.init(.{});
    expected_hasher.update(expected_content);
    if (!std.mem.eql(
        u8,
        &hasher.finalResult(),
        &expected_hasher.finalResult(),
    )) return .changed;
    return .valid;
}

fn validateStagedSourceIdentity(
    parent: std.Io.Dir,
    temp_name: []const u8,
    stage: *std.Io.File,
    expected_identity: file_mutation_contract.FileIdentity,
    expected_size: usize,
) StagedSourceValidation {
    const zio = io_mod.getIo();
    const stat = stage.stat(zio) catch return .io_failure;
    if (stat.kind != .file or
        stat.nlink != 1 or
        stat.size != expected_size)
    {
        return .changed;
    }
    const handle_identity = pathing.fileIdentity(
        pathing.descriptorDevice(stage.handle) catch return .io_failure,
        stat,
    );
    if (!identityEql(handle_identity, expected_identity)) return .changed;
    const named_identity = observedFileIdentity(parent, temp_name) orelse
        return .changed;
    if (!identityEql(named_identity, expected_identity)) return .changed;
    return .valid;
}

fn applyBindingValid(
    call: types.ToolCall,
    policy: PolicyEvaluatedFileTargets,
    prepared: PreparedFileMutation,
) bool {
    if (!std.mem.eql(u8, call.id, prepared.call_id)) return false;
    if (!std.mem.eql(u8, call.name, prepared.tool_name)) return false;
    const expected_kind: file_mutation_contract.Kind =
        if (std.mem.eql(u8, call.name, "write_file"))
            .write
        else if (std.mem.eql(u8, call.name, "edit_file"))
            .edit
        else
            return false;
    if (prepared.kind != expected_kind) return false;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(call.arguments_json);
    if (!std.mem.eql(u8, &hasher.finalResult(), &prepared.arguments_hash)) {
        return false;
    }
    if (!PolicyEvaluatedFileTargets.authorizationEql(policy, prepared.policy_targets)) {
        return false;
    }
    if (!policy.proofValid()) return false;
    if (!std.mem.eql(u8, prepared.target_path, policy.canonical_target_path)) {
        return false;
    }
    if (!std.mem.eql(u8, prepared.display_path, prepared.preview.path)) return false;
    prepared.preview.validate() catch return false;
    if (prepared.after_content.len > max_content_bytes) return false;
    switch (prepared.preimage) {
        .absent => {},
        .present => |present| {
            if (present.content.len > max_content_bytes) return false;
            var content_hasher = std.crypto.hash.sha2.Sha256.init(.{});
            content_hasher.update(present.content);
            if (!std.mem.eql(
                u8,
                &content_hasher.finalResult(),
                &present.content_hash,
            )) return false;
        },
    }
    return true;
}

fn realizeTraversal(
    resources: *ApplyResources,
) ?ApplyRejectionReason {
    const zio = io_mod.getIo();
    var current = std.Io.Dir.openDirAbsolute(
        zio,
        resources.policy.anchorPath(),
        .{ .follow_symlinks = false },
    ) catch |err| return if (pathStateChanged(err)) .traversal_changed else .io_failure;
    const anchor_identity = pathing.directoryIdentity(current) catch {
        current.close(zio);
        return .io_failure;
    };
    if (!identityEql(anchor_identity, resources.policy.anchor.identity)) {
        current.close(zio);
        return .traversal_changed;
    }
    for (resources.policy.traversal_directories, 0..) |entry, index| {
        const component = resources.policy.component(
            resources.policy.anchor.relative_components[entry.component_index],
        );
        switch (entry.state) {
            .existing => |expected_identity| {
                const next = current.openDir(
                    zio,
                    component,
                    .{ .follow_symlinks = false },
                ) catch |err| {
                    current.close(zio);
                    return if (pathStateChanged(err)) .traversal_changed else .io_failure;
                };
                const actual_identity = pathing.directoryIdentity(next) catch {
                    next.close(zio);
                    current.close(zio);
                    return .io_failure;
                };
                if (!identityEql(actual_identity, expected_identity)) {
                    next.close(zio);
                    current.close(zio);
                    return .traversal_changed;
                }
                resources.realized[index] = actual_identity;
                current.close(zio);
                current = next;
            },
            .create => |create| {
                current.createDir(zio, component, .default_dir) catch |err| {
                    current.close(zio);
                    return if (pathStateChanged(err) or err == error.PathAlreadyExists)
                        .traversal_changed
                    else
                        .io_failure;
                };
                const next = current.openDir(
                    zio,
                    component,
                    .{ .follow_symlinks = false },
                ) catch {
                    current.deleteDir(zio, component) catch {};
                    current.close(zio);
                    return .io_failure;
                };
                const actual_identity = pathing.directoryIdentity(next) catch {
                    next.close(zio);
                    current.deleteDir(zio, component) catch {};
                    current.close(zio);
                    return .io_failure;
                };
                resources.realized[index] = actual_identity;
                resources.created[resources.created_count] = .{
                    .component_index = entry.component_index,
                    .path_end = entry.path_end,
                    .permission_target_index = create.permission_target_index,
                    .identity = actual_identity,
                };
                resources.created_count += 1;
                current.close(zio);
                current = next;
            },
        }
    }
    resources.parent = current;
    return null;
}

fn revalidateTraversal(resources: *ApplyResources) TraversalValidation {
    const zio = io_mod.getIo();
    var current = std.Io.Dir.openDirAbsolute(
        zio,
        resources.policy.anchorPath(),
        .{ .follow_symlinks = false },
    ) catch |err| return if (pathStateChanged(err)) .changed else .io_failure;
    const anchor_identity = pathing.directoryIdentity(current) catch {
        current.close(zio);
        return .io_failure;
    };
    if (!identityEql(anchor_identity, resources.policy.anchor.identity)) {
        current.close(zio);
        return .changed;
    }
    for (resources.policy.traversal_directories, 0..) |entry, index| {
        const component = resources.policy.component(
            resources.policy.anchor.relative_components[entry.component_index],
        );
        const next = current.openDir(
            zio,
            component,
            .{ .follow_symlinks = false },
        ) catch |err| {
            current.close(zio);
            return if (pathStateChanged(err)) .changed else .io_failure;
        };
        const actual_identity = pathing.directoryIdentity(next) catch {
            next.close(zio);
            current.close(zio);
            return .io_failure;
        };
        if (!identityEql(actual_identity, resources.realized[index])) {
            next.close(zio);
            current.close(zio);
            return .changed;
        }
        current.close(zio);
        current = next;
    }
    return .{ .parent = current };
}

fn validatePreimage(
    parent: std.Io.Dir,
    target_name: []const u8,
    prepared: PreparedFileMutation,
    expected_permissions: ?std.Io.File.Permissions,
    test_control_ctx: ?*anyopaque,
    after_present_read: ?*const fn (?*anyopaque, std.Io.Dir, []const u8) anyerror!void,
) PreimageValidation {
    const zio = io_mod.getIo();
    return switch (prepared.preimage) {
        .absent => blk: {
            _ = parent.statFile(
                zio,
                target_name,
                .{ .follow_symlinks = false },
            ) catch |err| switch (err) {
                error.FileNotFound => break :blk .{ .valid = null },
                else => break :blk if (pathStateChanged(err)) .stale else .io_failure,
            };
            break :blk .stale;
        },
        .present => |expected| blk: {
            var file = parent.openFile(zio, target_name, .{
                .allow_directory = false,
                .follow_symlinks = false,
                .resolve_beneath = true,
            }) catch |err| break :blk if (pathStateChanged(err)) .stale else .io_failure;
            defer file.close(zio);
            io_mod.adoptNoFollowOpen(&file);
            const stat = file.stat(zio) catch break :blk .io_failure;
            if (stat.kind != .file or stat.size != expected.content.len) {
                break :blk .stale;
            }
            const actual_identity = pathing.fileIdentity(
                pathing.descriptorDevice(file.handle) catch break :blk .io_failure,
                stat,
            );
            const expected_identity = prepared.policy_targets.items[0].expected_identity orelse
                break :blk .stale;
            if (!identityEql(actual_identity, expected_identity)) break :blk .stale;
            if (platform.modeFromStat(stat) & 0o222 == 0) break :blk .io_failure;
            if (expected_permissions) |permissions| {
                if (platform.modeFromStat(stat) != platform.modeFromPermissions(permissions)) break :blk .stale;
            }
            var hasher = std.crypto.hash.sha2.Sha256.init(.{});
            var read_buffer: [8192]u8 = undefined;
            var reader = file.reader(zio, &read_buffer);
            var chunk: [8192]u8 = undefined;
            while (true) {
                const bytes_read = reader.interface.readSliceShort(&chunk) catch
                    break :blk .io_failure;
                if (bytes_read == 0) break;
                hasher.update(chunk[0..bytes_read]);
            }
            if (!std.mem.eql(u8, &hasher.finalResult(), &expected.content_hash)) {
                break :blk .stale;
            }
            if (after_present_read) |after_read| {
                after_read(test_control_ctx, parent, target_name) catch
                    break :blk .io_failure;
            }
            switch (validateTargetEntry(parent, target_name, actual_identity)) {
                .valid => {},
                .changed => break :blk .stale,
                .io_failure => break :blk .io_failure,
            }
            break :blk .{ .valid = stat.permissions };
        },
    };
}

fn validateTargetEntry(
    parent: std.Io.Dir,
    name: []const u8,
    expected_identity: ?file_mutation_contract.FileIdentity,
) TargetEntryValidation {
    const zio = io_mod.getIo();
    if (expected_identity == null) {
        _ = parent.statFile(
            zio,
            name,
            .{ .follow_symlinks = false },
        ) catch |err| return switch (err) {
            error.FileNotFound => .valid,
            else => if (pathStateChanged(err)) .changed else .io_failure,
        };
        return .changed;
    }
    var file = parent.openFile(zio, name, .{
        .allow_directory = false,
        .follow_symlinks = false,
        .path_only = true,
        .resolve_beneath = true,
    }) catch |err| return if (pathStateChanged(err)) .changed else .io_failure;
    defer file.close(zio);
    io_mod.adoptNoFollowOpen(&file);
    const stat = file.stat(zio) catch return .io_failure;
    if (stat.kind != .file) return .changed;
    const actual_identity = pathing.fileIdentity(
        pathing.descriptorDevice(file.handle) catch return .io_failure,
        stat,
    );
    return if (identityEql(actual_identity, expected_identity.?))
        .valid
    else
        .changed;
}

fn observedFileIdentity(
    parent: std.Io.Dir,
    name: []const u8,
) ?file_mutation_contract.FileIdentity {
    var file = parent.openFile(io_mod.getIo(), name, .{
        .allow_directory = false,
        .follow_symlinks = false,
        .path_only = true,
        .resolve_beneath = true,
    }) catch return null;
    defer file.close(io_mod.getIo());
    io_mod.adoptNoFollowOpen(&file);
    const stat = file.stat(io_mod.getIo()) catch return null;
    if (stat.kind != .file or stat.nlink != 1) return null;
    return pathing.fileIdentity(
        pathing.descriptorDevice(file.handle) catch return null,
        stat,
    );
}

fn cleanupCreatedParent(
    policy: PolicyEvaluatedFileTargets,
    realized: *const [file_mutation_contract.max_file_target_components]file_mutation_contract.FileIdentity,
    created: CreatedParentRecord,
) ?CreatedParentResidue {
    const zio = io_mod.getIo();
    var current = std.Io.Dir.openDirAbsolute(
        zio,
        policy.anchorPath(),
        .{ .follow_symlinks = false },
    ) catch return createdParentResidue(created, null, .identity_changed);
    const anchor_identity = pathing.directoryIdentity(current) catch {
        current.close(zio);
        return createdParentResidue(created, null, .identity_changed);
    };
    if (!identityEql(anchor_identity, policy.anchor.identity)) {
        current.close(zio);
        return createdParentResidue(created, null, .identity_changed);
    }
    for (policy.traversal_directories[0..created.component_index], 0..) |entry, index| {
        const component = policy.component(
            policy.anchor.relative_components[entry.component_index],
        );
        const next = current.openDir(
            zio,
            component,
            .{ .follow_symlinks = false },
        ) catch {
            current.close(zio);
            return createdParentResidue(created, null, .identity_changed);
        };
        const actual_identity = pathing.directoryIdentity(next) catch {
            next.close(zio);
            current.close(zio);
            return createdParentResidue(created, null, .identity_changed);
        };
        if (!identityEql(actual_identity, realized[index])) {
            next.close(zio);
            current.close(zio);
            return createdParentResidue(created, null, .identity_changed);
        }
        current.close(zio);
        current = next;
    }
    defer current.close(zio);
    const component = policy.component(
        policy.anchor.relative_components[created.component_index],
    );
    const child = current.openDir(
        zio,
        component,
        .{ .follow_symlinks = false },
    ) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return createdParentResidue(created, null, .identity_changed),
    };
    const observed = pathing.directoryIdentity(child) catch {
        child.close(zio);
        return createdParentResidue(created, null, .identity_changed);
    };
    child.close(zio);
    if (!identityEql(observed, created.identity)) {
        return createdParentResidue(created, observed, .identity_changed);
    }
    current.deleteDir(zio, component) catch |err| return createdParentResidue(
        created,
        observed,
        if (err == error.DirNotEmpty) .not_empty else .remove_failed,
    );
    return null;
}

fn createdParentResidue(
    created: CreatedParentRecord,
    observed_identity: ?file_mutation_contract.FileIdentity,
    reason: ParentCleanupResidueReason,
) CreatedParentResidue {
    return .{
        .component_index = created.component_index,
        .path_end = created.path_end,
        .permission_target_index = created.permission_target_index,
        .observed_identity = observed_identity,
        .reason = reason,
    };
}

fn pathStateChanged(err: anyerror) bool {
    return switch (err) {
        error.FileNotFound,
        error.NotDir,
        error.SymLinkLoop,
        error.PathAlreadyExists,
        error.IsDir,
        => true,
        else => false,
    };
}

fn policyIdentityBindingMismatch(policy: PolicyEvaluatedFileTargets) bool {
    if (policy.items.len < 2) return false;
    const parent_item = policy.items[1];
    if (parent_item.kind != .parent) return false;
    if (policy.traversal_directories.len == 0) {
        if (parent_item.disposition != .existing_parent or
            parent_item.path_end != policy.anchor.path_end)
        {
            return false;
        }
        return !optionalIdentityEql(
            parent_item.expected_identity,
            policy.anchor.identity,
        );
    }
    const parent = policy.traversal_directories[
        policy.traversal_directories.len - 1
    ];
    return switch (parent.state) {
        .existing => |identity| parent_item.disposition == .existing_parent and
            parent_item.path_end == parent.path_end and
            !optionalIdentityEql(parent_item.expected_identity, identity),
        .create => parent_item.disposition == .create_parent and
            parent_item.path_end == parent.path_end and
            parent_item.expected_identity != null,
    };
}

fn checkedCharge(base: usize, count: usize, item_size: usize) ?usize {
    const bytes = std.math.mul(usize, count, item_size) catch return null;
    return std.math.add(usize, base, bytes) catch null;
}

fn resolvedTargetMatches(
    input: file_mutation_contract.FileMutationInput,
    policy: PolicyEvaluatedFileTargets,
) FileMutationPrepareError!bool {
    if (builtin.is_test) target_resolution_check_count += 1;
    var primary_path_scratch: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var secondary_path_scratch: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var component_scratch: [file_mutation_contract.max_file_target_components]pathing.BoundedFileTargetComponent =
        undefined;
    const resolved = pathing.resolveFileMutationTargetBounded(
        policy.anchorPath(),
        input.path(),
        switch (input) {
            .write => .create,
            .edit => .existing,
        },
        &primary_path_scratch,
        &secondary_path_scratch,
        &component_scratch,
    ) catch |err| {
        if (operationalError(err)) |operational| return operational;
        return false;
    };
    if (!std.mem.eql(
        u8,
        resolved.canonical_target_path,
        policy.canonical_target_path,
    )) return false;
    if (resolved.anchor_path_end != policy.anchor.path_end) return false;
    if (resolved.relative_components.len != policy.anchor.relative_components.len) {
        return false;
    }
    for (resolved.relative_components, policy.anchor.relative_components) |actual, expected| {
        if (actual.start != expected.start or actual.end != expected.end) return false;
    }
    return true;
}

fn verifyAndReadPreimage(
    alloc: Allocator,
    input: file_mutation_contract.FileMutationInput,
    policy: PolicyEvaluatedFileTargets,
) FileMutationPrepareError!PreimageResult {
    const zio = io_mod.getIo();
    var current_dir = std.Io.Dir.openDirAbsolute(
        zio,
        policy.anchorPath(),
        .{ .follow_symlinks = false },
    ) catch |err| {
        if (operationalError(err)) |operational| return operational;
        return .{ .semantic_failure = identity_changed_message };
    };
    defer current_dir.close(zio);
    const anchor_identity = pathing.directoryIdentity(current_dir) catch |err| {
        if (operationalError(err)) |operational| return operational;
        return .{ .semantic_failure = identity_changed_message };
    };
    if (!identityEql(anchor_identity, policy.anchor.identity)) {
        return .{ .semantic_failure = identity_changed_message };
    }
    var missing_parent_seen = false;
    for (policy.traversal_directories) |entry| {
        const component = policy.component(
            policy.anchor.relative_components[entry.component_index],
        );
        switch (entry.state) {
            .existing => |expected_identity| {
                if (missing_parent_seen) {
                    return .{ .semantic_failure = identity_changed_message };
                }
                const next_dir = current_dir.openDir(
                    zio,
                    component,
                    .{ .follow_symlinks = false },
                ) catch |err| {
                    if (operationalError(err)) |operational| return operational;
                    return .{ .semantic_failure = identity_changed_message };
                };
                const actual_identity = pathing.directoryIdentity(next_dir) catch |err| {
                    next_dir.close(zio);
                    if (operationalError(err)) |operational| return operational;
                    return .{ .semantic_failure = identity_changed_message };
                };
                if (!identityEql(actual_identity, expected_identity)) {
                    next_dir.close(zio);
                    return .{ .semantic_failure = identity_changed_message };
                }
                current_dir.close(zio);
                current_dir = next_dir;
            },
            .create => {
                if (missing_parent_seen) continue;
                _ = current_dir.statFile(
                    zio,
                    component,
                    .{ .follow_symlinks = false },
                ) catch |err| switch (err) {
                    error.FileNotFound => {
                        missing_parent_seen = true;
                        continue;
                    },
                    else => {
                        if (operationalError(err)) |operational| return operational;
                        return .{ .semantic_failure = identity_changed_message };
                    },
                };
                return .{ .semantic_failure = identity_changed_message };
            },
        }
    }
    const target_span = policy.anchor.relative_components[
        policy.anchor.relative_components.len - 1
    ];
    const target_name = policy.component(target_span);
    const expected_target_identity = policy.items[0].expected_identity;
    if (missing_parent_seen) {
        if (expected_target_identity != null or input != .write) {
            return .{ .semantic_failure = identity_changed_message };
        }
        return .{ .preimage = .absent };
    }
    const path_stat = current_dir.statFile(
        zio,
        target_name,
        .{ .follow_symlinks = false },
    ) catch |err| switch (err) {
        error.FileNotFound => {
            if (expected_target_identity != null or input != .write) {
                return .{ .semantic_failure = identity_changed_message };
            }
            return .{ .preimage = .absent };
        },
        else => {
            if (operationalError(err)) |operational| return operational;
            return .{ .semantic_failure = identity_changed_message };
        },
    };
    const expected_identity = expected_target_identity orelse {
        return .{ .semantic_failure = identity_changed_message };
    };
    if (path_stat.kind != .file or expected_identity.kind != .file) {
        return .{ .semantic_failure = "file mutation preparation failed: target is not a regular file" };
    }
    var file = current_dir.openFile(zio, target_name, .{
        .allow_directory = false,
        .follow_symlinks = false,
    }) catch |err| {
        if (operationalError(err)) |operational| return operational;
        return .{ .semantic_failure = identity_changed_message };
    };
    defer file.close(zio);
    io_mod.adoptNoFollowOpen(&file);
    const file_stat = file.stat(zio) catch |err| {
        if (operationalError(err)) |operational| return operational;
        return .{ .semantic_failure = identity_changed_message };
    };
    const actual_identity: file_mutation_contract.FileIdentity = .{
        .device = try pathing.descriptorDevice(file.handle),
        .inode = @intCast(file_stat.inode),
        .kind = file_stat.kind,
    };
    if (!identityEql(actual_identity, expected_identity)) {
        return .{ .semantic_failure = identity_changed_message };
    }
    var read_buf: [8192]u8 = undefined;
    var reader = file.reader(zio, &read_buf);
    const content = reader.interface.allocRemaining(
        alloc,
        .limited(max_content_bytes + 1),
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.StreamTooLong => return .{ .semantic_failure = "file mutation preparation failed: preimage exceeds the 4 MiB preparation limit" },
        error.ReadFailed => {
            const root = reader.err orelse return error.Unexpected;
            if (operationalError(root)) |operational| return operational;
            return .{ .semantic_failure = "file mutation preparation failed: unable to read the approved preimage" };
        },
    };
    if (content.len > max_content_bytes) {
        return .{ .semantic_failure = "file mutation preparation failed: preimage exceeds the 4 MiB preparation limit" };
    }
    var content_hasher = std.crypto.hash.sha2.Sha256.init(.{});
    content_hasher.update(content);
    return .{ .preimage = .{ .present = .{
        .content = content,
        .content_hash = content_hasher.finalResult(),
    } } };
}

fn derivePostimage(
    alloc: Allocator,
    input: file_mutation_contract.FileMutationInput,
    preimage: file_mutation_contract.Preimage,
) error{OutOfMemory}!PostimageResult {
    return switch (input) {
        .write => |write| .{
            .content = try alloc.dupe(u8, write.content),
        },
        .edit => |edit| blk: {
            if (std.mem.eql(u8, edit.old_string, edit.new_string)) {
                break :blk .{ .semantic_failure = edit_failed_label ++ identical_words };
            }
            const before = switch (preimage) {
                .absent => break :blk .{ .semantic_failure = identity_changed_message },
                .present => |present| present.content,
            };
            const occurrence_count = countOccurrences(before, edit.old_string);
            if (occurrence_count == 0) {
                break :blk .{ .semantic_failure = try notFoundMessage(alloc, before, edit.old_string) };
            }
            if (occurrence_count > 1) {
                break :blk .{ .semantic_failure = try notUniqueMessage(alloc, before, edit.old_string, occurrence_count) };
            }
            const match_start = std.mem.find(
                u8,
                before,
                edit.old_string,
            ).?;
            const prefix_len = match_start;
            const suffix_start = match_start + edit.old_string.len;
            var after_len = std.math.add(
                usize,
                prefix_len,
                edit.new_string.len,
            ) catch break :blk .{ .semantic_failure = "edit_file failed: postimage exceeds the 4 MiB preparation limit" };
            after_len = std.math.add(
                usize,
                after_len,
                before.len - suffix_start,
            ) catch break :blk .{ .semantic_failure = "edit_file failed: postimage exceeds the 4 MiB preparation limit" };
            if (after_len > max_content_bytes) {
                break :blk .{ .semantic_failure = "edit_file failed: postimage exceeds the 4 MiB preparation limit" };
            }
            const after = try alloc.alloc(u8, after_len);
            @memcpy(after[0..prefix_len], before[0..prefix_len]);
            const replacement_end = prefix_len + edit.new_string.len;
            @memcpy(after[prefix_len..replacement_end], edit.new_string);
            @memcpy(after[replacement_end..], before[suffix_start..]);
            break :blk .{ .content = after };
        },
    };
}

fn countOccurrences(haystack: []const u8, needle: []const u8) usize {
    if (needle.len == 0) return 0;
    var count: usize = 0;
    var index: usize = 0;
    while (std.mem.find(u8, haystack[index..], needle)) |relative| {
        count += 1;
        index += relative + needle.len;
    }
    return count;
}

const edit_failed_label = "edit_file failed: ";
const not_found_words = "old_string not found";
const not_unique_words = "old_string is not unique (found ";
const identical_words = "old_string and new_string are identical";
const not_found_message = edit_failed_label ++ not_found_words ++ " in file. Re-read the file to see its current contents; if the change is already applied, do not retry this edit.";

fn appendFmt(alloc: Allocator, out: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) error{OutOfMemory}!void {
    const text = try std.fmt.allocPrint(alloc, fmt, args);
    try out.appendSlice(alloc, text);
}

const max_hint_lines = 40;
const max_hint_bytes = 4096;
const max_snippet_bytes = max_hint_bytes / 2;
const min_anchor_bytes = 4;
const min_shared_bytes = 8;
const min_shared_divisor = 2;
const max_listed_lines = 5;
const max_shown_occurrences = 3;
const context_lines_before = 2;
const context_lines_after = 2;
const max_noted_codepoints = 4;
const max_compared_lines = 256;
const max_hint_file_lines = 100_000;

const Utf8TokenKind = union(enum) {
    codepoint: u21,
    invalid_byte: u8,
};

const Utf8Token = struct {
    len: u8,
    kind: Utf8TokenKind,
};

const NotedCodepoints = struct {
    items: [max_noted_codepoints]Utf8TokenKind = undefined,
    count: usize = 0,
    more: bool = false,

    fn add(self: *NotedCodepoints, kind: Utf8TokenKind) void {
        for (self.items[0..self.count]) |existing| {
            if (std.meta.eql(existing, kind)) return;
        }
        if (self.count == self.items.len) {
            self.more = true;
            return;
        }
        self.items[self.count] = kind;
        self.count += 1;
    }
};

fn decodeUtf8Sequence(sequence: []const u8) error{InvalidUtf8}!u21 {
    if (sequence.len == 0) return error.InvalidUtf8;
    const len = std.unicode.utf8ByteSequenceLength(sequence[0]) catch return error.InvalidUtf8;
    if (len != sequence.len) return error.InvalidUtf8;
    return switch (len) {
        1 => sequence[0],
        2 => std.unicode.utf8Decode2(sequence[0..2].*) catch error.InvalidUtf8,
        3 => std.unicode.utf8Decode3(sequence[0..3].*) catch error.InvalidUtf8,
        4 => std.unicode.utf8Decode4(sequence[0..4].*) catch error.InvalidUtf8,
        else => unreachable,
    };
}

fn nextUtf8Token(text: []const u8, index: usize) Utf8Token {
    const first = text[index];
    const seq_len = std.unicode.utf8ByteSequenceLength(first) catch return .{ .len = 1, .kind = .{ .invalid_byte = first } };
    if (index + seq_len > text.len) return .{ .len = 1, .kind = .{ .invalid_byte = first } };
    const cp = decodeUtf8Sequence(text[index .. index + seq_len]) catch return .{ .len = 1, .kind = .{ .invalid_byte = first } };
    return .{ .len = @intCast(seq_len), .kind = .{ .codepoint = cp } };
}

fn isFlaggedCodepoint(cp: u21) bool {
    return cp == 0xFFFD or (cp < 0x20 and cp != '\n') or cp == 0x7F or (cp >= 0x80 and cp <= 0x9F);
}

fn recordFlaggedTokens(noted: *NotedCodepoints, text: []const u8) void {
    var i: usize = 0;
    while (i < text.len and !noted.more) {
        const token = nextUtf8Token(text, i);
        i += token.len;
        switch (token.kind) {
            .codepoint => |cp| if (isFlaggedCodepoint(cp)) noted.add(token.kind),
            .invalid_byte => noted.add(token.kind),
        }
    }
}

fn collectLineHiddenDiffs(noted: *NotedCodepoints, file_line: []const u8, old_line: []const u8) void {
    var fi: usize = 0;
    var oi: usize = 0;
    while (fi < file_line.len and oi < old_line.len) {
        const ft = nextUtf8Token(file_line, fi);
        const ot = nextUtf8Token(old_line, oi);
        if (!std.meta.eql(ft, ot)) break;
        fi += ft.len;
        oi += ot.len;
    }
    var file_end = file_line.len;
    var old_end = old_line.len;
    while (file_end > fi and old_end > oi and file_line[file_end - 1] == old_line[old_end - 1]) {
        file_end -= 1;
        old_end -= 1;
    }
    while (file_end < file_line.len and (file_line[file_end] & 0xc0) == 0x80) {
        file_end += 1;
        old_end += 1;
    }
    recordFlaggedTokens(noted, file_line[fi..file_end]);
    recordFlaggedTokens(noted, old_line[oi..old_end]);
}

fn appendHiddenCodepointNote(
    alloc: Allocator,
    out: *std.ArrayList(u8),
    snippet: []const u8,
    old_string: []const u8,
) error{OutOfMemory}!void {
    var noted: NotedCodepoints = .{};
    var file_iter = std.mem.splitScalar(u8, snippet, '\n');
    var old_iter = std.mem.splitScalar(u8, std.mem.trimEnd(u8, old_string, "\n"), '\n');
    var lines_checked: usize = 0;
    while (lines_checked < max_hint_lines and !noted.more) : (lines_checked += 1) {
        const raw_file = file_iter.next();
        const raw_old = old_iter.next();
        if (raw_file == null and raw_old == null) break;
        const file_raw = raw_file orelse "";
        const old_raw = raw_old orelse "";
        const file_line = file_raw[0..withoutCarriageReturn(file_raw, 0, file_raw.len)];
        const old_line = old_raw[0..withoutCarriageReturn(old_raw, 0, old_raw.len)];
        collectLineHiddenDiffs(&noted, file_line, old_line);
    }
    if (noted.count == 0) return;
    try out.appendSlice(alloc, "\nNote: differing replacement or control codepoints: ");
    for (noted.items[0..noted.count], 0..) |item, i| {
        if (i > 0) try out.appendSlice(alloc, ", ");
        switch (item) {
            .codepoint => |cp| try appendFmt(alloc, out, "U+{X:0>4}", .{cp}),
            .invalid_byte => |byte| try appendFmt(alloc, out, "0x{X:0>2}", .{byte}),
        }
    }
    if (noted.more) try out.appendSlice(alloc, ", ...");
}

fn notFoundMessage(alloc: Allocator, content: []const u8, old_string: []const u8) error{OutOfMemory}![]const u8 {
    const span = (try closestLines(alloc, content, old_string)) orelse return not_found_message;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    if (span.first == span.last) {
        try appendFmt(alloc, &out, edit_failed_label ++ not_found_words ++ " in file; the closest match is line {d}.\nIt currently reads:\n", .{span.first + 1});
    } else {
        try appendFmt(alloc, &out, edit_failed_label ++ not_found_words ++ " in file; the closest match is lines {d}-{d}.\nThey currently read:\n", .{ span.first + 1, span.last + 1 });
    }
    const snippet = content[span.start..span.end];
    try out.appendSlice(alloc, snippet);
    try out.appendSlice(alloc, "\nIf the change is already applied, do not retry this edit.");
    try appendHiddenCodepointNote(alloc, &out, snippet, old_string);
    return out.toOwnedSlice(alloc);
}

fn notUniqueMessage(alloc: Allocator, content: []const u8, old_string: []const u8, occurrence_count: usize) error{OutOfMemory}![]const u8 {
    const found = occurrenceLines(content, old_string);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try appendFmt(alloc, &out, edit_failed_label ++ not_unique_words ++ "{d} occurrences, on line{s} ", .{ occurrence_count, if (found.count == 1) "" else "s" });
    for (found.numbers[0..found.count], 0..) |number, i| {
        try appendFmt(alloc, &out, "{s}{d}", .{ if (i == 0) "" else ", ", number });
    }
    if (found.more) try out.appendSlice(alloc, ", ...");
    try out.appendSlice(alloc, "), provide more context");
    try appendOccurrenceSnippets(alloc, &out, content, old_string);
    return out.toOwnedSlice(alloc);
}

const OccurrenceLines = struct {
    numbers: [max_listed_lines]usize = undefined,
    count: usize = 0,
    more: bool = false,
};

fn occurrenceLines(content: []const u8, old_string: []const u8) OccurrenceLines {
    var found: OccurrenceLines = .{};
    var line: usize = 1;
    var scanned: usize = 0;
    var index: usize = 0;
    while (std.mem.find(u8, content[index..], old_string)) |relative| {
        const position = index + relative;
        line += std.mem.count(u8, content[scanned..position], "\n");
        scanned = position;
        index = position + old_string.len;
        if (found.count > 0 and found.numbers[found.count - 1] == line) continue;
        if (found.count == found.numbers.len) {
            found.more = true;
            break;
        }
        found.numbers[found.count] = line;
        found.count += 1;
    }
    return found;
}

fn appendOccurrenceSnippets(alloc: Allocator, out: *std.ArrayList(u8), content: []const u8, old_string: []const u8) error{OutOfMemory}!void {
    var shown: usize = 0;
    var shown_bytes: usize = 0;
    var previous_end: usize = 0;
    var search: usize = 0;
    while (shown < max_shown_occurrences) {
        const relative = std.mem.find(u8, content[search..], old_string) orelse return;
        const position = search + relative;
        search = position + old_string.len;
        const match_line_end = if (old_string[old_string.len - 1] == '\n')
            search - 1
        else
            std.mem.findScalarPos(u8, content, search, '\n') orelse content.len;
        if (shown > 0 and match_line_end <= previous_end) continue;
        var begin = contextStart(content, position);
        if (shown > 0) begin = @max(begin, previous_end + 1);
        const line_end = contextEnd(content, match_line_end);
        const end = withoutCarriageReturn(content, begin, line_end);
        if (shown_bytes + (end - begin) > max_snippet_bytes) return;
        const first_line = 1 + std.mem.count(u8, content[0..begin], "\n");
        const last_line = first_line + std.mem.count(u8, content[begin..end], "\n");
        if (first_line == last_line) {
            try appendFmt(alloc, out, "\nLine {d} reads:\n", .{first_line});
        } else {
            try appendFmt(alloc, out, "\nLines {d}-{d} read:\n", .{ first_line, last_line });
        }
        try out.appendSlice(alloc, content[begin..end]);
        shown += 1;
        shown_bytes += end - begin;
        previous_end = line_end;
    }
}

fn contextStart(content: []const u8, position: usize) usize {
    var begin = position;
    var lines_back: usize = 0;
    while (begin > 0) : (begin -= 1) {
        if (content[begin - 1] != '\n') continue;
        if (lines_back == context_lines_before) break;
        lines_back += 1;
    }
    return begin;
}

fn contextEnd(content: []const u8, line_end: usize) usize {
    var end = line_end;
    var lines_after: usize = 0;
    while (lines_after < context_lines_after and end < content.len) : (lines_after += 1) {
        const next_start = end + 1;
        if (next_start >= content.len) break;
        end = std.mem.findScalarPos(u8, content, next_start, '\n') orelse content.len;
    }
    return end;
}

fn withoutCarriageReturn(content: []const u8, begin: usize, end: usize) usize {
    return if (end > begin and content[end - 1] == '\r') end - 1 else end;
}

const LineSpan = struct {
    first: usize,
    last: usize,
    start: usize,
    end: usize,
};

fn trimmedLine(line: []const u8) []const u8 {
    return std.mem.trim(u8, line, " \t\r");
}

fn lineAt(content: []const u8, starts: []const usize, index: usize) []const u8 {
    const begin = starts[index];
    const finish = if (index + 1 < starts.len) starts[index + 1] - 1 else content.len;
    const line = std.mem.trimEnd(u8, content[begin..finish], "\n");
    return line[0..withoutCarriageReturn(line, 0, line.len)];
}

fn closestLines(alloc: Allocator, content: []const u8, old_string: []const u8) error{OutOfMemory}!?LineSpan {
    var old_lines: std.ArrayList([]const u8) = .empty;
    defer old_lines.deinit(alloc);
    var old_iter = std.mem.splitScalar(u8, std.mem.trimEnd(u8, old_string, "\n"), '\n');
    while (old_iter.next()) |line| {
        if (old_lines.items.len == max_compared_lines) break;
        try old_lines.append(alloc, trimmedLine(line));
    }
    if (old_lines.items.len == 0) return null;

    const ends_with_newline = content.len > 0 and content[content.len - 1] == '\n';
    const line_count = 1 + std.mem.count(u8, content, "\n") - @as(usize, @intFromBool(ends_with_newline));
    if (line_count > max_hint_file_lines) return null;
    var starts: std.ArrayList(usize) = .empty;
    defer starts.deinit(alloc);
    try starts.ensureTotalCapacityPrecise(alloc, line_count);
    starts.appendAssumeCapacity(0);
    for (content, 0..) |byte, i| {
        if (byte == '\n' and i + 1 < content.len) starts.appendAssumeCapacity(i + 1);
    }
    const first = (try votedWindowStart(alloc, content, starts.items, old_lines.items)) orelse
        loneLineWindowStart(content, starts.items, old_lines.items) orelse
        return null;
    return boundedSpan(content, starts.items, first, old_lines.items.len);
}

fn votedWindowStart(
    alloc: Allocator,
    content: []const u8,
    starts: []const usize,
    old_lines: []const []const u8,
) error{OutOfMemory}!?usize {
    const old_count = old_lines.len;
    const votes = try alloc.alloc(u32, starts.len + old_count);
    defer alloc.free(votes);
    @memset(votes, 0);
    var best: ?usize = null;
    for (0..starts.len) |file_index| {
        const file_line = trimmedLine(lineAt(content, starts, file_index));
        if (file_line.len < min_anchor_bytes) continue;
        for (old_lines, 0..) |old_line, old_index| {
            if (!std.mem.eql(u8, file_line, old_line)) continue;
            const slot = file_index + old_count - 1 - old_index;
            votes[slot] += 1;
            if (best == null or votes[slot] > votes[best.?]) best = slot;
        }
    }
    const slot = best orelse return null;
    return (slot + 1) -| old_count;
}

fn loneLineWindowStart(content: []const u8, starts: []const usize, old_lines: []const []const u8) ?usize {
    var anchor_index: usize = 0;
    for (old_lines, 0..) |line, i| {
        if (line.len > old_lines[anchor_index].len) anchor_index = i;
    }
    const anchor = old_lines[anchor_index];
    if (anchor.len < min_shared_bytes) return null;
    var best_shared: usize = 0;
    var best_line: usize = 0;
    for (0..starts.len) |file_index| {
        const shared = sharedEdgeBytes(trimmedLine(lineAt(content, starts, file_index)), anchor);
        if (shared > best_shared) {
            best_shared = shared;
            best_line = file_index;
        }
    }
    if (best_shared < min_shared_bytes or best_shared * min_shared_divisor < anchor.len) return null;
    return best_line -| anchor_index;
}

fn sharedEdgeBytes(file_line: []const u8, anchor: []const u8) usize {
    const limit = @min(file_line.len, anchor.len);
    var prefix: usize = 0;
    while (prefix < limit and file_line[prefix] == anchor[prefix]) prefix += 1;
    var suffix: usize = 0;
    while (suffix < limit and file_line[file_line.len - 1 - suffix] == anchor[anchor.len - 1 - suffix]) suffix += 1;
    return @max(prefix, suffix);
}

fn boundedSpan(content: []const u8, starts: []const usize, first: usize, old_count: usize) ?LineSpan {
    var last = @min(first + old_count - 1, starts.len - 1);
    last = @min(last, first + max_hint_lines - 1);
    const start = starts[first];
    while (true) {
        const end = starts[last] + lineAt(content, starts, last).len;
        if (end - start <= max_hint_bytes) return .{ .first = first, .last = last, .start = start, .end = end };
        if (last == first) return null;
        last -= 1;
    }
}

fn buildPreview(
    alloc: Allocator,
    display_path: text_utils.EncodedPathTail,
    preimage: file_mutation_contract.Preimage,
    before_content: []const u8,
    after_content: []const u8,
) error{OutOfMemory}!PreviewResult {
    var projection = diff_mod.buildBoundedPreview(
        alloc,
        before_content,
        after_content,
        .{},
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidPreviewOptions,
        error.PreviewBudgetExceeded,
        error.ArithmeticOverflow,
        => return .{ .semantic_failure = preview_too_large_message },
    };
    const lines = if (projection.additions == 0 and projection.deletions == 0) blk: {
        projection.deinit(alloc);
        const notice = switch (preimage) {
            .absent => if (after_content.len == 0) "empty file" else "no content changes",
            .present => "no content changes",
        };
        const notice_text = try alloc.dupe(u8, notice);
        errdefer alloc.free(notice_text);
        const notice_lines = try alloc.alloc(diff_mod.PreviewLine, 1);
        notice_lines[0] = .{ .op = .notice, .text = notice_text };
        break :blk notice_lines;
    } else blk: {
        const preview_lines = alloc.alloc(
            diff_mod.PreviewLine,
            projection.lines.len,
        ) catch |err| {
            projection.deinit(alloc);
            return err;
        };
        for (projection.lines, preview_lines) |source, *destination| {
            destination.* = .{
                .op = switch (source.op) {
                    .context => .context,
                    .addition => .addition,
                    .deletion => .deletion,
                    .elision => .elision,
                    .notice => .notice,
                },
                .old_line = source.old_line,
                .new_line = source.new_line,
                .text = source.text,
            };
        }
        alloc.free(projection.lines);
        break :blk preview_lines;
    };
    const preview: diff_mod.FileChangePreview = .{
        .path = display_path.bytes,
        .path_basename_start = display_path.basename_start,
        .path_source_truncated = display_path.source_truncated,
        .lines = lines,
        .additions = projection.additions,
        .deletions = projection.deletions,
        .truncated = projection.truncated,
    };
    preview.validate() catch return .{ .semantic_failure = preview_too_large_message };
    var projection_charge = display_path.bytes.len;
    projection_charge = checkedCharge(
        projection_charge,
        lines.len,
        @sizeOf(diff_mod.PreviewLine),
    ) orelse return .{ .semantic_failure = preview_too_large_message };
    for (lines) |line| {
        projection_charge = std.math.add(
            usize,
            projection_charge,
            line.text.len,
        ) catch return .{ .semantic_failure = preview_too_large_message };
    }
    if (projection_charge > diff_mod.max_request_projection_bytes) {
        return .{ .semantic_failure = preview_too_large_message };
    }
    return .{ .preview = preview };
}

fn identityEql(
    a: file_mutation_contract.FileIdentity,
    b: file_mutation_contract.FileIdentity,
) bool {
    return a.device == b.device and a.inode == b.inode and a.kind == b.kind;
}

fn optionalIdentityEql(
    a: ?file_mutation_contract.FileIdentity,
    b: ?file_mutation_contract.FileIdentity,
) bool {
    if (a) |actual| {
        const expected = b orelse return false;
        return identityEql(actual, expected);
    }
    return b == null;
}

fn operationalError(err: anyerror) ?FileMutationPrepareError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Canceled,
        error.Unexpected => error.Unexpected,
        error.SystemResources => error.SystemResources,
        error.ProcessFdQuotaExceeded => error.ProcessFdQuotaExceeded,
        error.SystemFdQuotaExceeded => error.SystemFdQuotaExceeded,
        else => null,
    };
}

fn writeArgumentsJson(
    alloc: Allocator,
    path: []const u8,
    content: []const u8,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"path\":");
    try std.json.Stringify.value(path, .{}, &out.writer);
    try out.writer.writeAll(",\"content\":");
    try std.json.Stringify.value(content, .{}, &out.writer);
    try out.writer.writeByte('}');
    return out.toOwnedSlice();
}

fn editArgumentsJson(
    alloc: Allocator,
    path: []const u8,
    old_string: []const u8,
    new_string: []const u8,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"path\":");
    try std.json.Stringify.value(path, .{}, &out.writer);
    try out.writer.writeAll(",\"old_string\":");
    try std.json.Stringify.value(old_string, .{}, &out.writer);
    try out.writer.writeAll(",\"new_string\":");
    try std.json.Stringify.value(new_string, .{}, &out.writer);
    try out.writer.writeByte('}');
    return out.toOwnedSlice();
}

fn workspaceRoot(alloc: Allocator, tmp: std.testing.TmpDir) ![]u8 {
    return io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
}

fn createFile(
    tmp: *std.testing.TmpDir,
    sub_path: []const u8,
    content: []const u8,
) !void {
    var file = try tmp.dir.createFile(std.testing.io, sub_path, .{});
    defer file.close(std.testing.io);
    try file.writeStreamingAll(std.testing.io, content);
}

fn evaluatePolicy(
    alloc: Allocator,
    workspace_root: []const u8,
    call: types.ToolCall,
) !PolicyEvaluatedFileTargets {
    const input = try decodeTestMutationInput(alloc, call);
    const result = try testing_permissions.evaluateFileMutationTargets(
        alloc,
        workspace_root,
        input,
        .ask,
        .{},
        &.{},
        &.{},
    );
    return switch (result) {
        .evaluated => |evaluated| evaluated,
        .target_resolution_failure, .policy_denied => error.UnexpectedPolicyFailure,
    };
}

fn expectPrepared(
    alloc: Allocator,
    call: types.ToolCall,
    policy: PolicyEvaluatedFileTargets,
) !PreparedFileMutation {
    const input = try decodeTestMutationInput(alloc, call);
    return switch (try prepare(alloc, call, input, policy)) {
        .prepared => |prepared| prepared,
        .semantic_failure => error.UnexpectedSemanticFailure,
    };
}

fn expectSemanticFailure(
    alloc: Allocator,
    call: types.ToolCall,
    policy: PolicyEvaluatedFileTargets,
) ![]const u8 {
    const input = try decodeTestMutationInput(alloc, call);
    return switch (try prepare(alloc, call, input, policy)) {
        .prepared => error.UnexpectedPreparedMutation,
        .semantic_failure => |message| message,
    };
}

fn decodeTestMutationInput(
    alloc: Allocator,
    call: types.ToolCall,
) !file_mutation_contract.FileMutationInput {
    const kind: file_mutation_contract.Kind =
        if (std.mem.eql(u8, call.name, "write_file"))
            .write
        else if (std.mem.eql(u8, call.name, "edit_file"))
            .edit
        else
            return error.InvalidToolArguments;
    const tool = switch (kind) {
        .write => &testing_builtin_tools.write_file,
        .edit => &testing_builtin_tools.edit_file,
    };
    const decoded = try tool.decode(.{ .allocator = alloc }, call.arguments_json);
    return switch (decoded) {
        .failure => error.InvalidToolArguments,
        .input => |tool_input| blk: {
            break :blk switch (kind) {
                .write => testing_write_file.takeFileMutationInput(
                    tool_input,
                    alloc,
                ),
                .edit => testing_edit_file.takeFileMutationInput(
                    tool_input,
                    alloc,
                ),
            };
        },
    };
}

fn expectTerminalSafe(text: []const u8) !void {
    try std.testing.expect(std.unicode.utf8ValidateSlice(text));
    try std.testing.expect(std.mem.findScalar(u8, text, 0x1b) == null);
    try std.testing.expect(std.mem.findScalar(u8, text, '\n') == null);
    try std.testing.expect(std.mem.findScalar(u8, text, '\r') == null);
}

fn expectNoStageFiles(root: []const u8) !void {
    var dir = try std.Io.Dir.openDirAbsolute(std.testing.io, root, .{ .iterate = true });
    defer dir.close(std.testing.io);
    var walker = try dir.walk(std.testing.allocator);
    defer walker.deinit();
    while (try walker.next(std.testing.io)) |entry| {
        try std.testing.expect(std.mem.find(u8, entry.path, ".rooie-stage-") == null);
    }
}

const TestPreparedMutation = struct {
    input: file_mutation_contract.FileMutationInput,
    policy: PolicyEvaluatedFileTargets,
    prepared: PreparedFileMutation,
};

fn prepareForApply(
    alloc: Allocator,
    workspace_root: []const u8,
    call: types.ToolCall,
) !TestPreparedMutation {
    const input = try decodeTestMutationInput(alloc, call);
    const result = try testing_permissions.evaluateFileMutationTargets(
        alloc,
        workspace_root,
        input,
        .ask,
        .{},
        &.{},
        &.{},
    );
    const policy = switch (result) {
        .evaluated => |evaluated| evaluated,
        .target_resolution_failure, .policy_denied => return error.UnexpectedPolicyFailure,
    };
    return .{
        .input = input,
        .policy = policy,
        .prepared = switch (try prepare(alloc, call, input, policy)) {
            .prepared => |prepared| prepared,
            .semantic_failure => return error.UnexpectedSemanticFailure,
        },
    };
}

fn executionAuthorization(
    prepared: TestPreparedMutation,
) file_mutation_contract.FileExecutionAuthorization {
    return .{
        .input = prepared.input,
        .policy_targets = prepared.policy,
        .prepared = prepared.prepared,
    };
}

fn expectApplyRejected(
    result: ApplyResult,
    reason: ApplyRejectionReason,
) !ApplyRejection {
    return switch (result) {
        .rejected => |rejected| blk: {
            try std.testing.expectEqual(reason, rejected.reason);
            break :blk rejected;
        },
        .committed => error.UnexpectedCommittedMutation,
    };
}

fn readTestFile(
    alloc: Allocator,
    tmp: *std.testing.TmpDir,
    sub_path: []const u8,
) ![]u8 {
    var file = try tmp.dir.openFile(std.testing.io, sub_path, .{});
    defer file.close(std.testing.io);
    return io_mod.readFileToEnd(alloc, &file, max_content_bytes + 1);
}

const CreatedParentReplacement = enum {
    none,
    shallow,
    deep,
};

const StageTestState = struct {
    reached: bool = false,
    cancel_flag: ?*std.atomic.Value(bool) = null,
    workspace_root: ?[]const u8 = null,
    replace_created_parent: CreatedParentReplacement = .none,
    replace_temp: bool = false,
    mutate_temp: bool = false,
    add_blocker: bool = false,
};

fn mutateAfterStage(
    ctx: ?*anyopaque,
    parent: std.Io.Dir,
    temp_name: []const u8,
) anyerror!void {
    const state: *StageTestState = @ptrCast(@alignCast(ctx.?));
    state.reached = true;
    if (state.replace_created_parent != .none) {
        var root = std.Io.Dir.openDirAbsolute(
            std.testing.io,
            state.workspace_root.?,
            .{},
        ) catch return error.TestControlFailed;
        defer root.close(std.testing.io);
        switch (state.replace_created_parent) {
            .none => unreachable,
            .shallow => {
                root.rename("one", root, "one-original", std.testing.io) catch
                    return error.TestControlFailed;
                root.createDir(std.testing.io, "one", .default_dir) catch
                    return error.TestControlFailed;
            },
            .deep => {
                root.rename("one/two", root, "one/two-original", std.testing.io) catch
                    return error.TestControlFailed;
                root.createDir(std.testing.io, "one/two", .default_dir) catch
                    return error.TestControlFailed;
            },
        }
    }
    if (state.replace_temp) {
        parent.rename(temp_name, parent, ".removed-stage", std.testing.io) catch return error.TestControlFailed;
        parent.deleteFile(std.testing.io, ".removed-stage") catch return error.TestControlFailed;
        var replacement = parent.createFile(std.testing.io, temp_name, .{
            .truncate = false,
            .exclusive = true,
        }) catch return error.TestControlFailed;
        defer replacement.close(std.testing.io);
        replacement.writeStreamingAll(std.testing.io, "foreign") catch return error.TestControlFailed;
    }
    if (state.mutate_temp) {
        var staged = parent.openFile(std.testing.io, temp_name, .{
            .mode = .write_only,
            .follow_symlinks = false,
            .resolve_beneath = true,
        }) catch return error.TestControlFailed;
        defer staged.close(std.testing.io);
        if (comptime @import("builtin").os.tag == .windows) staged.flags.nonblocking = true;
        staged.writeStreamingAll(std.testing.io, "tampered") catch return error.TestControlFailed;
        staged.sync(std.testing.io) catch return error.TestControlFailed;
    }
    if (state.add_blocker) {
        var blocker = parent.createFile(std.testing.io, "blocker", .{
            .truncate = false,
            .exclusive = true,
        }) catch return error.TestControlFailed;
        blocker.close(std.testing.io);
    }
    if (state.cancel_flag) |cancel_flag| cancel_flag.store(true, .seq_cst);
}

const StageChunkTestState = struct {
    cancel_flag: *std.atomic.Value(bool),
    chunk_count: usize = 0,
};

fn cancelAfterFirstStageChunk(
    ctx: ?*anyopaque,
    _: usize,
) anyerror!void {
    const state: *StageChunkTestState = @ptrCast(@alignCast(ctx.?));
    state.chunk_count += 1;
    if (state.chunk_count == 1) state.cancel_flag.store(true, .seq_cst);
}

fn replaceTargetAfterFinalPreimageRead(
    _: ?*anyopaque,
    parent: std.Io.Dir,
    target_name: []const u8,
) anyerror!void {
    parent.rename(
        target_name,
        parent,
        "reviewed-target",
        std.testing.io,
    ) catch return error.TestControlFailed;
    var replacement = parent.createFile(std.testing.io, target_name, .{
        .truncate = false,
        .exclusive = true,
    }) catch return error.TestControlFailed;
    defer replacement.close(std.testing.io);
    replacement.writeStreamingAll(std.testing.io, "old") catch
        return error.TestControlFailed;
}

const MoveParentTestState = struct {
    tmp: *std.testing.TmpDir,
    reached: bool = false,
};

fn moveParentForTest(state: *MoveParentTestState) !void {
    state.reached = true;
    state.tmp.dir.rename(
        "parent",
        state.tmp.dir,
        "moved-parent",
        std.testing.io,
    ) catch return error.TestControlFailed;
    state.tmp.dir.createDir(std.testing.io, "parent", .default_dir) catch
        return error.TestControlFailed;
    createFile(state.tmp, "parent/existing.txt", "replacement") catch
        return error.TestControlFailed;
}

fn moveParentAfterFinalPreimageRead(
    ctx: ?*anyopaque,
    _: std.Io.Dir,
    _: []const u8,
) anyerror!void {
    const state: *MoveParentTestState = @ptrCast(@alignCast(ctx.?));
    try moveParentForTest(state);
}

fn moveParentAfterFinalValidation(ctx: ?*anyopaque) anyerror!void {
    const state: *MoveParentTestState = @ptrCast(@alignCast(ctx.?));
    try moveParentForTest(state);
}

test "a failed edit notes differing replacement and control codepoints after the advice" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const replacement_file = "header line\nconst label_text = \"alpha_\xef\xbf\xbd_beta\";\nfooter line\n";
    const replacement_msg = try notFoundMessage(arena, replacement_file, "const label_text = \"alpha_?_beta\";");
    try std.testing.expect(std.mem.find(u8, replacement_msg, "const label_text = \"alpha_\xef\xbf\xbd_beta\";\nIf the change is already applied, do not retry this edit.") != null);
    try std.testing.expect(std.mem.find(u8, replacement_msg, "U+FFFD") != null);

    const control_file = "header line\nconst label_text = \"alpha_\x0b_beta\";\nfooter line\n";
    const control_msg = try notFoundMessage(arena, control_file, "const label_text = \"alpha_ _beta\";");
    try std.testing.expect(std.mem.find(u8, control_msg, "U+000B") != null);

    const many_file = "const sample_prefix = \"\x01\x02\x03\x04\x05\x7f\xc2\x85\";\n";
    const many_msg = try notFoundMessage(arena, many_file, "const sample_prefix = \"_______\";");
    try std.testing.expect(std.mem.find(u8, many_msg, "U+0001") != null);
    try std.testing.expect(std.mem.find(u8, many_msg, "U+0004") != null);
    try std.testing.expect(std.mem.find(u8, many_msg, "U+0005") == null);

    const plain_file = "header line\nconst label_text = \"alpha_one_beta\";\nfooter line\n";
    const plain_msg = try notFoundMessage(arena, plain_file, "const label_text = \"alpha_two_beta\";");
    try std.testing.expect(std.mem.find(u8, plain_msg, "U+") == null);

    const shared_file = "header line\nconst label_text = \"\xef\xbf\xbd_alpha_one\";\nfooter line\n";
    const shared_msg = try notFoundMessage(arena, shared_file, "const label_text = \"\xef\xbf\xbd_alpha_two\";");
    try std.testing.expect(std.mem.find(u8, shared_msg, "U+FFFD") == null);

    const extra_file = "const sample_prefix = \"\x7f\xc2\x85_\xff\";\n";
    const extra_msg = try notFoundMessage(arena, extra_file, "const sample_prefix = \"__\x07_\";");
    try std.testing.expect(std.mem.find(u8, extra_msg, "U+007F") != null);
    try std.testing.expect(std.mem.find(u8, extra_msg, "U+0085") != null);
    try std.testing.expect(std.mem.find(u8, extra_msg, "0xFF") != null);
    try std.testing.expect(std.mem.find(u8, extra_msg, "U+0007") != null);
}

test "a not-unique edit includes two lines after each occurrence" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const content =
        "b3\nb2\nb1\ntarget_line\na1\na2\na3\n" ++
        "mid\n" ++
        "d3\nd2\nd1\ntarget_line\nc1\nc2\nc3\n";
    const msg = try notUniqueMessage(arena, content, "target_line", 2);
    try std.testing.expectEqualStrings(
        "edit_file failed: old_string is not unique (found 2 occurrences, on lines 4, 12), provide more context\n" ++
            "Lines 2-6 read:\nb2\nb1\ntarget_line\na1\na2\n" ++
            "Lines 10-14 read:\nd2\nd1\ntarget_line\nc1\nc2",
        msg,
    );
}
