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
const profile_paths = @import("../shared/profile_paths.zig");
const types = @import("../shared/types.zig");
const tool_result_limits = @import("../tooling/tool_result_limits.zig");
const compactor = @import("../compactor/compactor.zig");
const context_limits = @import("context_limits.zig");
const project_config = @import("../mcp/project_config.zig");
const model_provider = @import("model_provider.zig");
const settings_toml = @import("settings_toml.zig");
const workspace_access = @import("../workspace/workspace_access.zig");
const sort_utils = @import("../shared/sort_utils.zig");
const platform = @import("../shared/platform.zig");

const Allocator = std.mem.Allocator;
const max_settings_bytes: usize = 64 * 1024;
pub const max_model_bytes: usize = 1024;
const lock_deadline_ms: u64 = 2000;
const backup_keep_count: usize = 5;
const corrupt_keep_count: usize = 3;

pub const OpenMode = enum {
    read_only,
    writable,
};

pub const Availability = union(enum) {
    read_only_absent,
    writable,
    unavailable,
};

pub const StatuslineItem = enum {
    context,
    session,
    workspace,
};

pub const StatuslineItemPatch = struct {
    item: StatuslineItem,
    enabled: bool,
};

pub const AllowlistResetScope = enum {
    all,
    commands,
    tools,
    urls,
    web_fetch_domains,
};

pub const PermissionPatch = union(enum) {
    add: struct {
        category: []const u8,
        pattern: []const u8,
        action: types.PermissionAction,
    },
    remove: struct {
        category: []const u8,
        pattern: []const u8,
    },
    reset: AllowlistResetScope,
};

pub const PermissionScope = enum {
    user,
    local,
};

pub const PermissionMutation = struct {
    scope: PermissionScope,
    workspace_root: ?[]const u8,
    patch: PermissionPatch,
};

pub const WorkspaceDirectoryPatch = union(enum) {
    add: []const u8,
    remove: []const u8,
    clear,
};

pub const WorkspaceDirectoryMutation = struct {
    workspace_root: []const u8,
    patch: WorkspaceDirectoryPatch,
    observed_sources: []const workspace_access.SavedSource = &.{},
    command_line_directories: []const []const u8 = &.{},
};

pub const ProjectMcpMutation = struct {
    workspace_root: []const u8,
    action: project_config.ProjectMcpAction,
};

pub const UserSettingsPatch = struct {
    model_preference: ?ModelPreferencePatch = null,
    provider: ?model_provider.ProviderId = null,
    permission_mode: ?types.PermissionMode = null,
    credential_source: ?types.CredentialSource = null,
    clear_credential_source: bool = false,
    yolo_acknowledged: ?bool = null,
    effort: ?types.ReasoningEffort = null,
    fast_mode: ?bool = null,
    ultrafast_mode: ?bool = null,
    slash_menu_categories: ?bool = null,
    collapse_tool_calls: ?bool = null,
    startup_scrollback: ?bool = null,
    prompt_history_enabled: ?bool = null,
    statusline_item: ?StatuslineItemPatch = null,
    session_titles: ?bool = null,
    notification_turn_end: ?bool = null,
    notification_attention_required: ?bool = null,
    notification_max: ?bool = null,
    fn isEmpty(self: UserSettingsPatch) bool {
        return self.model_preference == null and
            self.provider == null and
            self.permission_mode == null and
            self.credential_source == null and
            !self.clear_credential_source and
            self.yolo_acknowledged == null and
            self.effort == null and
            self.fast_mode == null and
            self.ultrafast_mode == null and
            self.slash_menu_categories == null and
            self.collapse_tool_calls == null and
            self.startup_scrollback == null and
            self.prompt_history_enabled == null and
            self.statusline_item == null and
            self.session_titles == null and
            self.notification_turn_end == null and
            self.notification_attention_required == null and
            self.notification_max == null;
    }
};

pub const ModelPreferencePatch = struct {
    provider: model_provider.ProviderId,
    model: []const u8,
};

pub const SettingsScope = enum {
    user,
    local,
};

pub const CommittedSettings = struct {
    scope: SettingsScope,
    permission_rules_removed: usize = 0,
    authority_reduced: bool = false,
};

pub const CommitOutcome = union(enum) {
    unchanged,
    committed: CommittedSettings,
    pub fn deinit(self: *CommitOutcome, alloc: Allocator) void {
        _ = alloc;
        self.* = undefined;
    }
};

pub const PrimaryLoad = union(enum) {
    absent,
    valid: []u8,
    invalid,
    oversized,
    pub fn deinit(self: *PrimaryLoad, alloc: Allocator) void {
        if (self.* == .valid) alloc.free(self.valid);
        self.* = undefined;
    }
};

const RawPrimary = union(enum) {
    absent,
    bytes: []u8,
    oversized,
    fn deinit(self: *RawPrimary, alloc: Allocator) void {
        if (self.* == .bytes) alloc.free(self.bytes);
        self.* = undefined;
    }
};

const PatchApplication = struct {
    changed: bool = false,
    authority_reduced: bool = false,
    permission_rules_removed: usize = 0,
};

const SettingsMutation = union(enum) {
    user: UserSettingsPatch,
    workspace_directory: WorkspaceDirectoryMutation,
    permission: PermissionMutation,
    project_mcp: ProjectMcpMutation,
    fn operation(self: SettingsMutation) []const u8 {
        return switch (self) {
            .user => "user_patch",
            .workspace_directory => "workspace_directory_patch",
            .permission => "permission_patch",
            .project_mcp => "project_mcp_patch",
        };
    }
    fn scope(self: SettingsMutation) SettingsScope {
        return switch (self) {
            .user => .user,
            .workspace_directory => .local,
            .permission => |mutation| switch (mutation.scope) {
                .user => .user,
                .local => .local,
            },
            .project_mcp => .local,
        };
    }
    fn mutationMode(self: SettingsMutation) []const u8 {
        return switch (self) {
            .user => |patch| if (patch.prompt_history_enabled != null)
                "commit_first"
            else
                "runtime_first",
            .workspace_directory => "commit_first",
            .permission => "commit_first",
            .project_mcp => "commit_first",
        };
    }
    fn isEmpty(self: SettingsMutation) bool {
        return switch (self) {
            .user => |patch| patch.isEmpty(),
            .workspace_directory => false,
            .permission => false,
            .project_mcp => false,
        };
    }
};

pub const Store = struct {
    durable_home: ?io_mod.VerifiedDir,
    display_root: []u8,
    availability: Availability,
    mode: OpenMode,
    commit_count: usize = 0,
    forced_fingerprint_conflicts: usize = 0,
    fail_parent_sync_after_rename: bool = false,
    fn initReadOnlyAbsent(alloc: Allocator, home_path: []const u8) !Store {
        return .{
            .durable_home = null,
            .display_root = try profile_paths.rootDir(alloc, home_path),
            .availability = .read_only_absent,
            .mode = .read_only,
        };
    }
    pub fn initFromHome(alloc: Allocator, home_path: []const u8, mode: OpenMode) !Store {
        const zio = io_mod.getIo();
        var home = std.Io.Dir.openDirAbsolute(zio, home_path, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => {
                if (mode == .read_only) return initReadOnlyAbsent(alloc, home_path);
                return err;
            },
            else => return err,
        };
        defer home.close(zio);
        var durable_home = home.openDir(zio, profile_paths.root_dir_name, .{
            .iterate = true,
            .follow_symlinks = false,
        }) catch |err| switch (err) {
            error.FileNotFound => blk: {
                if (mode == .read_only) return initReadOnlyAbsent(alloc, home_path);
                var verified_home = io_mod.VerifiedDir{
                    .dir = try std.Io.Dir.openDirAbsolute(zio, home_path, .{ .iterate = true }),
                };
                defer verified_home.close();
                const created = try io_mod.openOrCreateVerifiedPrivateDir(&verified_home, profile_paths.root_dir_name);
                break :blk created.dir;
            },
            error.NotDir, error.SymLinkLoop => return error.DurablePathUnsafe,
            else => return err,
        };
        errdefer durable_home.close(zio);
        if (mode == .writable) {
            platform.setDirPermissions(durable_home, zio, platform.permissionsFromMode(0o700)) catch {
                return error.PrivateStatePermissionsUnsupported;
            };
        }
        const stat = try durable_home.stat(zio);
        if (stat.kind != .directory) return error.DurablePathUnsafe;
        const durable_mode = platform.modeFromStat(stat) & 0o777;
        if (mode == .writable and durable_mode != 0o700) {
            return error.PrivateStatePermissionsUnsupported;
        }
        if (mode == .read_only and durableModeWritableByGroupOrOther(durable_mode)) {
            return error.PrivateStatePermissionsUnsupported;
        }
        return .{
            .durable_home = .{ .dir = durable_home },
            .display_root = try io_mod.dirRealpathAlloc(alloc, durable_home, "."),
            .availability = .writable,
            .mode = mode,
        };
    }
    pub fn deinit(self: *Store, alloc: Allocator) void {
        if (self.durable_home) |*dir| dir.close();
        alloc.free(self.display_root);
        self.* = undefined;
    }
    pub fn loadPrimary(self: *Store, alloc: Allocator) !PrimaryLoad {
        var raw = try self.loadRawPrimary(alloc);
        switch (raw) {
            .absent => return .absent,
            .oversized => return .oversized,
            .bytes => |bytes| {
                raw = .absent;
                errdefer alloc.free(bytes);
                var arena_state = std.heap.ArenaAllocator.init(alloc);
                defer arena_state.deinit();
                const value = settings_toml.parseInto(arena_state.allocator(), bytes) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => {
                        alloc.free(bytes);
                        return .invalid;
                    },
                };
                if (value != .object) {
                    alloc.free(bytes);
                    return .invalid;
                }
                return .{ .valid = bytes };
            },
        }
    }
    pub fn applyUserPatch(
        self: *Store,
        alloc: Allocator,
        patch: UserSettingsPatch,
    ) !CommitOutcome {
        return self.applyMutation(alloc, .{ .user = patch });
    }
    pub fn applyPermissionPatch(
        self: *Store,
        alloc: Allocator,
        mutation: PermissionMutation,
    ) !CommitOutcome {
        return self.applyMutation(alloc, .{ .permission = mutation });
    }
    pub fn applyWorkspaceDirectoryPatch(
        self: *Store,
        alloc: Allocator,
        mutation: WorkspaceDirectoryMutation,
    ) !CommitOutcome {
        return self.applyMutation(alloc, .{ .workspace_directory = mutation });
    }
    pub fn applyProjectMcpMutation(
        self: *Store,
        alloc: Allocator,
        mutation: ProjectMcpMutation,
    ) !CommitOutcome {
        return self.applyMutation(alloc, .{ .project_mcp = mutation });
    }
    fn applyMutation(
        self: *Store,
        alloc: Allocator,
        mutation: SettingsMutation,
    ) !CommitOutcome {
        const operation = mutation.operation();
        const mutation_mode = mutation.mutationMode();
        return self.applyMutationImpl(alloc, mutation, operation, mutation_mode) catch |err| {
            debug_trace.logf(
                "config",
                "settings operation={s} path_category=user_settings scope={s} mutation_mode={s} outcome=failed error={s}",
                .{ operation, @tagName(mutation.scope()), mutation_mode, @errorName(err) },
            );
            return err;
        };
    }
    fn applyMutationImpl(
        self: *Store,
        alloc: Allocator,
        mutation: SettingsMutation,
        operation: []const u8,
        mutation_mode: []const u8,
    ) !CommitOutcome {
        if (self.mode != .writable or self.durable_home == null) return error.SettingsStoreUnavailable;
        try validateMutation(mutation);
        if (mutation.isEmpty()) {
            debug_trace.logf(
                "config",
                "settings operation={s} path_category=user_settings scope={s} mutation_mode={s} outcome=unchanged error=none",
                .{ operation, @tagName(mutation.scope()), mutation_mode },
            );
            return .unchanged;
        }
        var lock = io_mod.acquireTimedAdvisoryLock(&self.durable_home.?, "settings.lock", lock_deadline_ms) catch |err| switch (err) {
            error.LockBusy => return error.SettingsLockBusy,
            error.LockUnsupported => return error.SettingsLockUnsupported,
            else => return err,
        };
        defer lock.release();
        var attempt: usize = 0;
        while (attempt < 3) : (attempt += 1) {
            var primary = try self.loadRawPrimary(alloc);
            defer primary.deinit(alloc);
            const existing = switch (primary) {
                .absent => null,
                .oversized => return error.SettingsPrimaryTooLarge,
                .bytes => |bytes| bytes,
            };
            const original_fingerprint = fingerprintOptional(existing);
            var arena_state = std.heap.ArenaAllocator.init(alloc);
            defer mem_utils.deinit_arena(arena_state);
            const arena = arena_state.allocator();
            const existing_source = existing orelse "";
            const old_root = settings_toml.parseInto(arena, existing_source) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    if (existing) |bytes| self.copyCorruptBestEffort(alloc, bytes);
                    return error.InvalidSettingsFormat;
                },
            };
            if (old_root != .object) {
                if (existing) |bytes| self.copyCorruptBestEffort(alloc, bytes);
                return error.InvalidSettingsFormat;
            }
            var root = settings_toml.parseInto(arena, existing_source) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    if (existing) |bytes| self.copyCorruptBestEffort(alloc, bytes);
                    return error.InvalidSettingsFormat;
                },
            };
            if (root != .object) {
                if (existing) |bytes| self.copyCorruptBestEffort(alloc, bytes);
                return error.InvalidSettingsFormat;
            }
            const application = try applyMutationToRoot(arena, &root, mutation);
            if (!application.changed) {
                debug_trace.logf(
                    "config",
                    "settings operation={s} path_category=user_settings scope={s} mutation_mode={s} outcome=unchanged error=none",
                    .{ operation, @tagName(mutation.scope()), mutation_mode },
                );
                return .unchanged;
            }
            const candidate = settings_toml.update(alloc, existing_source, old_root, root) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.InvalidSettingsFormat,
            };
            defer alloc.free(candidate);
            if (candidate.len > max_settings_bytes) return error.SettingsTooLarge;
            try validateCandidate(alloc, candidate, mutation, root);
            if (self.forced_fingerprint_conflicts > 0) {
                self.forced_fingerprint_conflicts -= 1;
                continue;
            }
            var latest = try self.loadRawPrimary(alloc);
            defer latest.deinit(alloc);
            const latest_bytes = switch (latest) {
                .absent => null,
                .oversized => return error.SettingsPrimaryTooLarge,
                .bytes => |bytes| bytes,
            };
            const latest_fingerprint = fingerprintOptional(latest_bytes);
            if (!std.mem.eql(u8, &original_fingerprint, &latest_fingerprint)) continue;
            if (existing) |bytes| self.createBackupBestEffort(alloc, bytes);
            var precommit = try self.loadRawPrimary(alloc);
            defer precommit.deinit(alloc);
            const precommit_bytes = switch (precommit) {
                .absent => null,
                .oversized => return error.SettingsPrimaryTooLarge,
                .bytes => |bytes| bytes,
            };
            const precommit_fingerprint = fingerprintOptional(precommit_bytes);
            if (!std.mem.eql(u8, &original_fingerprint, &precommit_fingerprint)) continue;
            const durable_ops = if (self.fail_parent_sync_after_rename)
                io_mod.DurableOps{ .ctx = self, .sync_dir = failStoreParentSync }
            else
                io_mod.DurableOps{};
            io_mod.durableReplaceVerifiedWithOps(
                alloc,
                &self.durable_home.?,
                profile_paths.settings_file_name,
                candidate,
                durable_ops,
            ) catch |err| switch (err) {
                error.DurableReplacePostRenameFailed => return error.SettingsCommitIndeterminate,
                error.DurableReplacePreRenameFailed => return error.SettingsCommitFailed,
                else => return err,
            };
            self.commit_count += 1;
            debug_trace.logf(
                "config",
                "settings operation={s} path_category=user_settings scope={s} mutation_mode={s} outcome=committed permission_rules_removed={d} error=none",
                .{
                    operation,
                    @tagName(mutation.scope()),
                    mutation_mode,
                    application.permission_rules_removed,
                },
            );
            return .{ .committed = .{
                .scope = mutation.scope(),
                .permission_rules_removed = application.permission_rules_removed,
                .authority_reduced = application.authority_reduced,
            } };
        }
        return error.SettingsConcurrentModification;
    }
    pub fn readPrimaryForTest(self: *Store, alloc: Allocator) ![]u8 {
        var raw = try self.loadRawPrimary(alloc);
        defer raw.deinit(alloc);
        return switch (raw) {
            .bytes => |bytes| blk: {
                raw = .absent;
                break :blk bytes;
            },
            .absent => error.FileNotFound,
            .oversized => error.SettingsPrimaryTooLarge,
        };
    }
    pub fn primaryStatForTest(self: *Store) !std.Io.File.Stat {
        const dir = self.durable_home orelse return error.FileNotFound;
        return dir.dir.statFile(io_mod.getIo(), profile_paths.settings_file_name, .{ .follow_symlinks = false });
    }
    pub fn commitCountForTest(self: *const Store) usize {
        return self.commit_count;
    }
    pub fn forceFingerprintConflictsForTest(self: *Store, count: usize) void {
        self.forced_fingerprint_conflicts = count;
    }
    pub fn failParentSyncAfterRenameForTest(self: *Store) void {
        self.fail_parent_sync_after_rename = true;
    }
    pub fn newestValidBackupPath(self: *Store, alloc: Allocator) !?[]u8 {
        if (self.durable_home == null) return null;
        var backups = self.durable_home.?.dir.openDir(io_mod.getIo(), profile_paths.backups_dir_name, .{
            .iterate = true,
            .follow_symlinks = false,
        }) catch |err| switch (err) {
            error.FileNotFound => return null,
            error.NotDir, error.SymLinkLoop => return error.DurablePathUnsafe,
            else => return err,
        };
        defer backups.close(io_mod.getIo());
        var names: std.ArrayList([]u8) = .empty;
        defer {
            for (names.items) |name| alloc.free(name);
            names.deinit(alloc);
        }
        var iterator = backups.iterate();
        while (try iterator.next(io_mod.getIo())) |entry| {
            if (!std.mem.startsWith(u8, entry.name, "settings.toml.backup.")) continue;
            if (parseBackupTimestamp(entry.name) == null) continue;
            try names.append(alloc, try alloc.dupe(u8, entry.name));
        }
        sort_utils.sort([]u8, names.items, {}, struct {
            fn lessThan(_: void, lhs: []u8, rhs: []u8) bool {
                return backupNameNewerThan(lhs, rhs);
            }
        }.lessThan);
        for (names.items) |name| {
            const stat = backups.statFile(io_mod.getIo(), name, .{ .follow_symlinks = false }) catch continue;
            if (stat.kind != .file or stat.nlink != 1 or stat.size > max_settings_bytes) continue;
            var file = backups.openFile(io_mod.getIo(), name, .{
                .allow_directory = false,
                .follow_symlinks = false,
                .resolve_beneath = true,
            }) catch continue;
            defer file.close(io_mod.getIo());
            io_mod.adoptNoFollowOpen(&file);
            const bytes = io_mod.readFileToEnd(alloc, &file, max_settings_bytes + 1) catch continue;
            defer alloc.free(bytes);
            var arena_state = std.heap.ArenaAllocator.init(alloc);
            defer arena_state.deinit();
            const value = settings_toml.parseInto(arena_state.allocator(), bytes) catch continue;
            if (value != .object) continue;
            return try std.fs.path.join(alloc, &.{ self.display_root, profile_paths.backups_dir_name, name });
        }
        return null;
    }
    fn loadRawPrimary(self: *Store, alloc: Allocator) !RawPrimary {
        if (self.durable_home == null) return .absent;
        const zio = io_mod.getIo();
        const open_mode: std.Io.Dir.OpenFileOptions.Mode =
            if (self.mode == .writable) .read_write else .read_only;
        var file = io_mod.openExistingRegularFile(
            self.durable_home.?.dir,
            profile_paths.settings_file_name,
            open_mode,
        ) catch |err| switch (err) {
            error.FileNotFound => return .absent,
            error.SymLinkLoop, error.IsDir, error.NotDir => return error.DurablePathUnsafe,
            else => return err,
        };
        defer file.close(zio);
        const stat = try file.stat(zio);
        try io_mod.verifyOpenedRegularFile(stat, open_mode);
        if (self.mode == .writable) {
            file.setPermissions(zio, platform.permissionsFromMode(0o600)) catch {
                return error.PrivateStatePermissionsUnsupported;
            };
        }
        const verified_stat = if (self.mode == .writable) try file.stat(zio) else stat;
        const primary_mode = platform.modeFromStat(verified_stat) & 0o777;
        if (self.mode == .writable and primary_mode != 0o600) {
            return error.PrivateStatePermissionsUnsupported;
        }
        if (self.mode == .read_only and durableModeWritableByGroupOrOther(primary_mode)) {
            return error.PrivateStatePermissionsUnsupported;
        }
        if (verified_stat.size > max_settings_bytes) return .oversized;
        return .{ .bytes = try io_mod.readFileToEnd(alloc, &file, max_settings_bytes + 1) };
    }
    fn createBackupBestEffort(self: *Store, alloc: Allocator, bytes: []const u8) void {
        self.createSequencedCopy(alloc, "backup", bytes, backup_keep_count) catch |err| {
            debug_trace.logf("config", "settings backup skipped err={s}", .{@errorName(err)});
        };
    }
    fn copyCorruptBestEffort(self: *Store, alloc: Allocator, bytes: []const u8) void {
        self.createSequencedCopy(alloc, "corrupt", bytes, corrupt_keep_count) catch |err| {
            debug_trace.logf("config", "settings corrupt copy skipped err={s}", .{@errorName(err)});
        };
    }
    fn durableModeWritableByGroupOrOther(mode: u32) bool {
        return mode & 0o022 != 0;
    }
    fn createSequencedCopy(
        self: *Store,
        alloc: Allocator,
        kind: []const u8,
        bytes: []const u8,
        keep_count: usize,
    ) !void {
        var backups = try io_mod.openOrCreateVerifiedPrivateDir(&self.durable_home.?, profile_paths.backups_dir_name);
        defer backups.close();
        if (std.mem.eql(u8, kind, "corrupt") and try containsCopyWithFingerprint(alloc, backups.dir, kind, bytes)) return;
        const sequence = try nextBackupSequence(backups.dir);
        var random_bytes: [16]u8 = undefined;
        io_mod.getIo().random(&random_bytes);
        const random_hex = std.fmt.bytesToHex(random_bytes, .lower);
        const name = try std.fmt.allocPrint(
            alloc,
            "settings.toml.{s}.{d}-{x:0>16}-{s}",
            .{ kind, io_mod.milliTimestamp(), sequence, random_hex },
        );
        defer alloc.free(name);
        try io_mod.durableReplaceVerified(alloc, &backups, name, bytes);
        try pruneSequencedCopies(alloc, backups.dir, kind, keep_count);
    }
};

fn failStoreParentSync(_: ?*anyopaque, _: std.Io.Dir) anyerror!void {
    return error.InjectedParentSyncFailure;
}

fn validateWorkspaceRoot(workspace_root: []const u8) !void {
    if (workspace_root.len == 0 or workspace_root.len > std.fs.max_path_bytes) return error.InvalidDurableField;
    if (!std.fs.path.isAbsolute(workspace_root) or !std.unicode.utf8ValidateSlice(workspace_root)) {
        return error.InvalidDurableField;
    }
}

fn validateMutation(mutation: SettingsMutation) !void {
    switch (mutation) {
        .user => |patch| try validateUserPatch(patch),
        .workspace_directory => |workspace| {
            try validateWorkspaceRoot(workspace.workspace_root);
            if (workspace.observed_sources.len > workspace_access.max_additional_directories) {
                return error.InvalidDurableField;
            }
            for (workspace.observed_sources, 0..) |source, index| {
                if (!validAdditionalDirectoryPath(source.source) or
                    !validAdditionalDirectoryPath(source.identity))
                {
                    return error.InvalidDurableField;
                }
                for (workspace.observed_sources[0..index]) |previous| {
                    if (std.mem.eql(u8, source.source, previous.source)) {
                        return error.InvalidDurableField;
                    }
                }
            }
            if (workspace.command_line_directories.len > workspace_access.max_additional_directories) {
                return error.InvalidDurableField;
            }
            for (workspace.command_line_directories) |path| {
                if (!validAdditionalDirectoryPath(path)) return error.InvalidDurableField;
            }
            switch (workspace.patch) {
                .add, .remove => |path| if (!validAdditionalDirectoryPath(path)) {
                    return error.InvalidDurableField;
                },
                .clear => {},
            }
        },
        .permission => |permission| switch (permission.scope) {
            .user => if (permission.workspace_root != null) return error.InvalidDurableField,
            .local => {
                const workspace_root = permission.workspace_root orelse return error.InvalidDurableField;
                try validateWorkspaceRoot(workspace_root);
            },
        },
        .project_mcp => |project_mcp| {
            try validateWorkspaceRoot(project_mcp.workspace_root);
            switch (project_mcp.action) {
                .approve, .reject => |name| {
                    if (name.len == 0 or name.len > 1024 or
                        !std.unicode.utf8ValidateSlice(name) or
                        std.mem.findScalar(u8, name, 0) != null)
                    {
                        return error.InvalidDurableField;
                    }
                },
                .approve_all, .reset => {},
            }
        },
    }
}

pub fn validateModel(model: []const u8) !void {
    if (model.len == 0 or model.len > max_model_bytes or !std.unicode.utf8ValidateSlice(model)) {
        return error.InvalidDurableField;
    }
    if (!std.mem.eql(u8, model, std.mem.trim(u8, model, " \t\r\n"))) return error.InvalidDurableField;
    for (model) |byte| {
        if (std.ascii.isControl(byte)) return error.InvalidDurableField;
    }
}

fn validateUserPatch(patch: UserSettingsPatch) !void {
    if (patch.model_preference) |preference| try validateModel(preference.model);
}

fn validAdditionalDirectoryPath(path: []const u8) bool {
    return path.len > 0 and path.len <= std.fs.max_path_bytes and
        std.fs.path.isAbsolute(path) and std.unicode.utf8ValidateSlice(path) and
        std.mem.findScalar(u8, path, 0) == null;
}

fn applyMutationToRoot(
    arena: Allocator,
    root: *std.json.Value,
    mutation: SettingsMutation,
) !PatchApplication {
    return switch (mutation) {
        .user => |patch| applyUserPatchToRoot(arena, root, patch),
        .workspace_directory => |workspace| applyWorkspaceDirectoryMutationToRoot(
            arena,
            root,
            workspace,
        ),
        .permission => |permission| applyPermissionMutationToRoot(arena, root, permission),
        .project_mcp => |project_mcp| applyProjectMcpMutationToRoot(arena, root, project_mcp),
    };
}

fn applyUserPatchToRoot(
    arena: Allocator,
    root: *std.json.Value,
    patch: UserSettingsPatch,
) !PatchApplication {
    var application = PatchApplication{};
    if (patch.model_preference) |preference| {
        application.changed = try putModelPreference(arena, &root.object, preference) or application.changed;
    }
    if (patch.provider) |value| application.changed = try putString(arena, &root.object, "provider", value.label()) or application.changed;
    if (patch.permission_mode) |value| application.changed = try putString(arena, &root.object, "permission_mode", @tagName(value)) or application.changed;
    if (patch.credential_source) |value| application.changed = try putString(arena, &root.object, "credential_source", @tagName(value)) or application.changed;
    if (patch.clear_credential_source and root.object.contains("credential_source")) {
        _ = root.object.orderedRemove("credential_source");
        application.changed = true;
    }
    if (patch.yolo_acknowledged) |value| application.changed = try putBool(arena, &root.object, "yolo_acknowledged", value) or application.changed;
    if (patch.effort) |value| application.changed = try putString(arena, &root.object, "effort", value.label()) or application.changed;
    if (patch.fast_mode) |value| application.changed = try putBool(arena, &root.object, "fast_mode", value) or application.changed;
    if (patch.ultrafast_mode) |value| application.changed = try putBool(arena, &root.object, "ultrafast_mode", value) or application.changed;
    if (patch.model_preference != null and patch.fast_mode != null) {
        application.changed = try putBool(arena, &root.object, "fast_mode_model_bound", true) or application.changed;
    } else if ((patch.model_preference != null or patch.fast_mode != null) and root.object.contains("fast_mode_model_bound")) {
        _ = root.object.orderedRemove("fast_mode_model_bound");
        application.changed = true;
    }
    if (patch.slash_menu_categories) |value| application.changed = try putBool(arena, &root.object, "slash_menu_categories", value) or application.changed;
    if (patch.collapse_tool_calls) |value| application.changed = try putBool(arena, &root.object, "collapse_tool_calls", value) or application.changed;
    if (patch.startup_scrollback) |value| application.changed = try putBool(arena, &root.object, "startup_scrollback", value) or application.changed;
    if (patch.session_titles) |value| application.changed = try putBool(arena, &root.object, "session_titles", value) or application.changed;
    if (patch.prompt_history_enabled) |enabled| {
        var prompt_history = if (root.object.getPtr("prompt_history")) |value| blk: {
            if (value.* != .object) return error.InvalidSettingsFormat;
            break :blk value;
        } else blk: {
            try root.object.put(arena, "prompt_history", .{ .object = .empty });
            break :blk root.object.getPtr("prompt_history").?;
        };
        application.changed = try putBool(arena, &prompt_history.object, "enabled", enabled) or application.changed;
    }
    if (patch.statusline_item) |item_patch| {
        var statusline = if (root.object.getPtr("statusLine")) |value| blk: {
            if (value.* != .object) return error.InvalidSettingsFormat;
            break :blk value;
        } else blk: {
            try root.object.put(arena, "statusLine", .{ .object = .empty });
            break :blk root.object.getPtr("statusLine").?;
        };
        application.changed = try putBool(arena, &statusline.object, @tagName(item_patch.item), item_patch.enabled) or application.changed;
    }
    if (patch.notification_turn_end != null or
        patch.notification_attention_required != null or
        patch.notification_max != null)
    {
        var notifications = if (root.object.getPtr("notifications")) |value| blk: {
            if (value.* != .object) return error.InvalidSettingsFormat;
            break :blk value;
        } else blk: {
            try root.object.put(arena, "notifications", .{ .object = .empty });
            break :blk root.object.getPtr("notifications").?;
        };
        if (patch.notification_turn_end) |enabled| {
            application.changed = try putBool(arena, &notifications.object, "turn_end", enabled) or application.changed;
        }
        if (patch.notification_attention_required) |enabled| {
            application.changed = try putBool(arena, &notifications.object, "attention_required", enabled) or application.changed;
        }
        if (patch.notification_max) |enabled| {
            application.changed = try putBool(arena, &notifications.object, "max", enabled) or application.changed;
        }
    }
    return application;
}

fn applyWorkspaceDirectoryMutationToRoot(
    arena: Allocator,
    root: *std.json.Value,
    mutation: WorkspaceDirectoryMutation,
) !PatchApplication {
    const workspace = try workspaceObject(arena, root, mutation.workspace_root);
    const existing = workspace.getPtr("additional_directories");
    var changed = false;
    var unseen_sources = switch (mutation.patch) {
        .add, .remove => try unseenWorkspaceSourceStrings(
            arena,
            existing,
            mutation.observed_sources,
        ),
        .clear => std.ArrayList([]const u8).empty,
    };
    defer unseen_sources.deinit(arena);
    switch (mutation.patch) {
        .add => |path| {
            var identities: std.ArrayList([]const u8) = .empty;
            defer identities.deinit(arena);
            var saved_contains_path = containsWorkspaceIdentity(unseen_sources.items, path);
            if (existing) |directories| {
                var index: usize = 0;
                while (index < directories.array.items.len) {
                    const entry = directories.array.items[index];
                    const observed = observedWorkspaceSource(mutation.observed_sources, entry.string) orelse {
                        index += 1;
                        continue;
                    };
                    saved_contains_path = saved_contains_path or std.mem.eql(u8, observed.identity, path);
                    if (containsWorkspaceIdentity(unseen_sources.items, observed.identity)) {
                        _ = directories.array.orderedRemove(index);
                        changed = true;
                        continue;
                    }
                    if (!try appendUniqueWorkspaceIdentity(arena, &identities, observed.identity)) {
                        _ = directories.array.orderedRemove(index);
                        changed = true;
                        continue;
                    }
                    if (!std.mem.eql(u8, entry.string, observed.identity)) {
                        directories.array.items[index] = .{
                            .string = try arena.dupe(u8, observed.identity),
                        };
                        changed = true;
                    }
                    index += 1;
                }
            }
            for (mutation.command_line_directories) |command_line_path| {
                if (containsWorkspaceIdentity(unseen_sources.items, command_line_path)) continue;
                _ = try appendUniqueWorkspaceIdentity(arena, &identities, command_line_path);
            }
            if (!saved_contains_path) {
                _ = try appendUniqueWorkspaceIdentity(arena, &identities, path);
            }
            const effective_count = std.math.add(usize, identities.items.len, unseen_sources.items.len) catch {
                return error.TooManyDirectories;
            };
            if (effective_count > workspace_access.max_additional_directories) {
                return error.TooManyDirectories;
            }
            if (saved_contains_path) {
                removeWorkspaceIfEmpty(root, mutation.workspace_root);
                return .{ .changed = changed };
            }
            if (existing) |directories| {
                try directories.array.append(.{ .string = try arena.dupe(u8, path) });
            } else {
                var directories = std.json.Array.init(arena);
                try directories.append(.{ .string = try arena.dupe(u8, path) });
                try workspace.put(arena, "additional_directories", .{ .array = directories });
            }
            changed = true;
        },
        .remove => |path| {
            var target_was_saved = false;
            for (mutation.observed_sources) |source| {
                if (std.mem.eql(u8, source.identity, path)) {
                    target_was_saved = true;
                    break;
                }
            }
            if (!target_was_saved) {
                removeWorkspaceIfEmpty(root, mutation.workspace_root);
                return .{};
            }
            const directories = existing orelse {
                removeWorkspaceIfEmpty(root, mutation.workspace_root);
                return .{};
            };
            if (directories.* != .array) return error.InvalidSettingsFormat;
            var survivor_identities: std.ArrayList([]const u8) = .empty;
            defer survivor_identities.deinit(arena);
            var index: usize = 0;
            while (index < directories.array.items.len) {
                const entry = directories.array.items[index];
                if (entry != .string) return error.InvalidSettingsFormat;
                const observed = observedWorkspaceSource(mutation.observed_sources, entry.string) orelse {
                    if (std.mem.eql(u8, entry.string, path)) {
                        _ = directories.array.orderedRemove(index);
                        changed = true;
                        continue;
                    }
                    index += 1;
                    continue;
                };
                if (std.mem.eql(u8, observed.identity, path)) {
                    _ = directories.array.orderedRemove(index);
                    changed = true;
                    continue;
                }
                if (containsWorkspaceIdentity(unseen_sources.items, observed.identity)) {
                    _ = directories.array.orderedRemove(index);
                    changed = true;
                    continue;
                }
                if (!try appendUniqueWorkspaceIdentity(arena, &survivor_identities, observed.identity)) {
                    _ = directories.array.orderedRemove(index);
                    changed = true;
                    continue;
                }
                if (!std.mem.eql(u8, entry.string, observed.identity)) {
                    directories.array.items[index] = .{
                        .string = try arena.dupe(u8, observed.identity),
                    };
                    changed = true;
                }
                index += 1;
            }
            if (directories.array.items.len == 0) _ = workspace.orderedRemove("additional_directories");
        },
        .clear => {
            changed = workspace.orderedRemove("additional_directories");
        },
    }
    removeWorkspaceIfEmpty(root, mutation.workspace_root);
    return .{ .changed = changed };
}

fn unseenWorkspaceSourceStrings(
    arena: Allocator,
    existing: ?*std.json.Value,
    observed_sources: []const workspace_access.SavedSource,
) !std.ArrayList([]const u8) {
    var unseen_sources: std.ArrayList([]const u8) = .empty;
    errdefer unseen_sources.deinit(arena);
    const directories = existing orelse return unseen_sources;
    if (directories.* != .array) return error.InvalidSettingsFormat;
    for (directories.array.items) |entry| {
        if (entry != .string) return error.InvalidSettingsFormat;
        if (observedWorkspaceSource(observed_sources, entry.string) == null) {
            try unseen_sources.append(arena, entry.string);
        }
    }
    return unseen_sources;
}

fn observedWorkspaceSource(
    observed_sources: []const workspace_access.SavedSource,
    source_path: []const u8,
) ?workspace_access.SavedSource {
    for (observed_sources) |source| {
        if (std.mem.eql(u8, source.source, source_path)) return source;
    }
    return null;
}

fn containsWorkspaceIdentity(identities: []const []const u8, identity: []const u8) bool {
    for (identities) |existing| {
        if (std.mem.eql(u8, existing, identity)) return true;
    }
    return false;
}

fn appendUniqueWorkspaceIdentity(
    arena: Allocator,
    identities: *std.ArrayList([]const u8),
    identity: []const u8,
) !bool {
    if (containsWorkspaceIdentity(identities.items, identity)) return false;
    try identities.append(arena, identity);
    return true;
}

fn removeWorkspaceIfEmpty(root: *std.json.Value, workspace_root: []const u8) void {
    const workspaces = root.object.getPtr("workspaces") orelse return;
    if (workspaces.* != .object) return;
    const workspace = workspaces.object.get(workspace_root) orelse return;
    if (workspace != .object or workspace.object.count() != 0) return;
    _ = workspaces.object.orderedRemove(workspace_root);
    if (workspaces.object.count() == 0) _ = root.object.orderedRemove("workspaces");
}

fn applyPermissionMutationToRoot(
    arena: Allocator,
    root: *std.json.Value,
    mutation: PermissionMutation,
) !PatchApplication {
    const target = switch (mutation.scope) {
        .user => &root.object,
        .local => try workspaceObject(arena, root, mutation.workspace_root.?),
    };
    return applyPermissionPatch(arena, target, mutation.patch);
}

fn applyProjectMcpMutationToRoot(
    arena: Allocator,
    root: *std.json.Value,
    mutation: ProjectMcpMutation,
) !PatchApplication {
    const existing_workspace = if (root.object.get("workspaces")) |workspaces|
        if (workspaces == .object) workspaces.object.get(mutation.workspace_root) else null
    else
        null;
    var diagnostics: std.ArrayList(project_config.WorkspaceDiagnostic) = .empty;
    defer {
        for (diagnostics.items) |*diagnostic| diagnostic.deinit(arena);
        diagnostics.deinit(arena);
    }
    var current = try project_config.parseChoices(arena, existing_workspace, &diagnostics);
    defer current.deinit(arena);
    var transition = try project_config.applyAction(arena, current, mutation.action);
    defer transition.choices.deinit(arena);
    const workspace = try workspaceObject(arena, root, mutation.workspace_root);
    var changed = false;
    if (transition.choices.approved.len == 0) {
        changed = workspace.orderedRemove(project_config.enabled_servers_key) or changed;
    } else {
        changed = try putStringArray(
            arena,
            workspace,
            project_config.enabled_servers_key,
            transition.choices.approved,
        ) or changed;
    }
    if (transition.choices.rejected.len == 0) {
        changed = workspace.orderedRemove(project_config.disabled_servers_key) or changed;
    } else {
        changed = try putStringArray(
            arena,
            workspace,
            project_config.disabled_servers_key,
            transition.choices.rejected,
        ) or changed;
    }
    if (transition.choices.enable_all) {
        changed = try putBool(arena, workspace, project_config.enable_all_key, true) or changed;
    } else {
        changed = workspace.orderedRemove(project_config.enable_all_key) or changed;
    }
    removeWorkspaceIfEmpty(root, mutation.workspace_root);
    return .{
        .changed = changed,
        .authority_reduced = transition.authority_reduced,
    };
}

fn workspaceObject(
    arena: Allocator,
    root: *std.json.Value,
    workspace_root: []const u8,
) !*std.json.ObjectMap {
    var workspaces = if (root.object.getPtr("workspaces")) |value| blk: {
        if (value.* != .object) return error.InvalidSettingsFormat;
        break :blk value;
    } else blk: {
        try root.object.put(arena, "workspaces", .{ .object = .empty });
        break :blk root.object.getPtr("workspaces").?;
    };
    const workspace = if (workspaces.object.getPtr(workspace_root)) |value| blk: {
        if (value.* != .object) return error.InvalidSettingsFormat;
        break :blk value;
    } else blk: {
        const owned_root = try arena.dupe(u8, workspace_root);
        try workspaces.object.put(arena, owned_root, .{ .object = .empty });
        break :blk workspaces.object.getPtr(owned_root).?;
    };
    return &workspace.object;
}

fn putString(arena: Allocator, object: *std.json.ObjectMap, key: []const u8, value: []const u8) !bool {
    if (object.get(key)) |existing| {
        if (existing == .string and std.mem.eql(u8, existing.string, value)) return false;
    }
    try object.put(arena, key, .{ .string = try arena.dupe(u8, value) });
    return true;
}

fn putStringArray(
    arena: Allocator,
    object: *std.json.ObjectMap,
    key: []const u8,
    values: []const []const u8,
) !bool {
    if (object.get(key)) |existing| {
        if (existing == .array and existing.array.items.len == values.len) {
            var equal = true;
            for (existing.array.items, values) |field, value| {
                if (field != .string or !std.mem.eql(u8, field.string, value)) {
                    equal = false;
                    break;
                }
            }
            if (equal) return false;
        }
    }
    var array = std.json.Array.init(arena);
    try array.ensureTotalCapacity(values.len);
    for (values) |value| array.appendAssumeCapacity(.{ .string = try arena.dupe(u8, value) });
    try object.put(arena, key, .{ .array = array });
    return true;
}

fn putModelPreference(
    arena: Allocator,
    root: *std.json.ObjectMap,
    preference: ModelPreferencePatch,
) !bool {
    try validateModel(preference.model);
    var changed = false;
    const models = if (root.getPtr("models")) |value| blk: {
        if (value.* != .object) return error.InvalidSettingsFormat;
        break :blk &value.object;
    } else blk: {
        try root.put(arena, "models", .{ .object = .empty });
        changed = true;
        break :blk &root.getPtr("models").?.object;
    };
    const provider_key = try arena.dupe(u8, preference.provider.label());
    changed = try putString(arena, models, provider_key, preference.model) or changed;
    return changed;
}

fn putBool(arena: Allocator, object: *std.json.ObjectMap, key: []const u8, value: bool) !bool {
    if (object.get(key)) |existing| {
        if (existing == .bool and existing.bool == value) return false;
    }
    try object.put(arena, key, .{ .bool = value });
    return true;
}

fn applyPermissionPatch(
    arena: Allocator,
    workspace: *std.json.ObjectMap,
    patch: PermissionPatch,
) !PatchApplication {
    return switch (patch) {
        .add => |add| blk: {
            var permission = try permissionObject(arena, workspace, true) orelse {
                return error.InvalidSettingsFormat;
            };
            if (add.action == .allow and hasNonAllowRule(&permission.object, add.category, add.pattern)) {
                return error.PermissionRuleNotAllow;
            }
            var category = if (permission.object.getPtr(add.category)) |value| category_blk: {
                if (value.* == .object) break :category_blk value;
                if (add.action == .allow and samePermissionKey(add.pattern, "*")) break :blk .{};
                var replacement = std.json.Value{ .object = .empty };
                try replacement.object.put(arena, "*", value.*);
                value.* = replacement;
                break :category_blk value;
            } else category_blk: {
                try permission.object.put(arena, try arena.dupe(u8, add.category), .{ .object = .empty });
                break :category_blk permission.object.getPtr(add.category).?;
            };
            const action = @tagName(add.action);
            const existing_val = if (add.action == .allow) blk_ex: {
                const existing_key = canonicalPermissionKey(&category.object, add.pattern, false) orelse break :blk_ex null;
                break :blk_ex category.object.get(existing_key);
            } else category.object.get(add.pattern);
            if (existing_val) |existing| {
                if (existing == .string and std.ascii.eqlIgnoreCase(existing.string, action)) break :blk .{};
            }
            try category.object.put(arena, try arena.dupe(u8, add.pattern), .{ .string = action });
            break :blk .{ .changed = true };
        },
        .remove => |remove| blk: {
            const permission = try permissionObject(arena, workspace, false) orelse break :blk .{};
            var removed: usize = 0;
            while (removeOneAllowRule(&permission.object, remove.category, remove.pattern)) removed += 1;
            break :blk .{ .changed = removed > 0, .permission_rules_removed = removed };
        },
        .reset => |scope| blk: {
            const permission = try permissionObject(arena, workspace, false) orelse break :blk .{};
            var removed: usize = 0;
            while (removeOneAllowlistRule(&permission.object, scope)) removed += 1;
            if (permission.object.count() == 0) _ = workspace.orderedRemove("permission");
            break :blk .{
                .changed = removed > 0,
                .permission_rules_removed = removed,
            };
        },
    };
}

fn permissionObject(
    arena: Allocator,
    workspace: *std.json.ObjectMap,
    create: bool,
) !?*std.json.Value {
    if (workspace.getPtr("permission")) |value| {
        if (value.* != .object) return error.InvalidSettingsFormat;
        return value;
    }
    if (!create) return null;
    try workspace.put(arena, "permission", .{ .object = .empty });
    return workspace.getPtr("permission").?;
}

fn removeOneAllowlistRule(permission: *std.json.ObjectMap, scope: AllowlistResetScope) bool {
    var it = permission.iterator();
    while (it.next()) |entry| {
        if (!scopeMatchesCategory(scope, entry.key_ptr.*)) continue;
        switch (entry.value_ptr.*) {
            .string => {
                if (!isAllowActionValue(entry.value_ptr.*)) continue;
                _ = permission.orderedRemove(entry.key_ptr.*);
                return true;
            },
            .object => |*category| {
                var category_it = category.iterator();
                while (category_it.next()) |rule| {
                    if (!isAllowActionValue(rule.value_ptr.*)) continue;
                    _ = category.orderedRemove(rule.key_ptr.*);
                    if (category.count() == 0) _ = permission.orderedRemove(entry.key_ptr.*);
                    return true;
                }
            },
            else => {},
        }
    }
    return false;
}

fn scopeMatchesCategory(scope: AllowlistResetScope, category: []const u8) bool {
    const canonical = std.mem.trim(u8, category, " \t\r\n");
    const is_url = std.mem.eql(u8, canonical, "url") or
        std.mem.eql(u8, canonical, "open_url") or
        std.mem.eql(u8, canonical, "browser_navigate");
    const is_fetch = std.mem.eql(u8, canonical, "web_fetch");
    return switch (scope) {
        .all => true,
        .commands => std.mem.eql(u8, canonical, "bash"),
        .urls => is_url,
        .web_fetch_domains => is_fetch,
        .tools => !std.mem.eql(u8, canonical, "bash") and !is_url and !is_fetch and
            !std.mem.eql(u8, canonical, "*"),
    };
}

fn isAllowActionValue(value: std.json.Value) bool {
    return value == .string and std.ascii.eqlIgnoreCase(value.string, "allow");
}

fn samePermissionKey(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, std.mem.trim(u8, a, " \t\r\n"), std.mem.trim(u8, b, " \t\r\n"));
}

fn hasNonAllowRule(permission: *const std.json.ObjectMap, category: []const u8, pattern: []const u8) bool {
    var it = permission.iterator();
    while (it.next()) |entry| {
        if (!samePermissionKey(entry.key_ptr.*, category)) continue;
        switch (entry.value_ptr.*) {
            .object => |rules| {
                var rule_it = rules.iterator();
                while (rule_it.next()) |rule| {
                    if (samePermissionKey(rule.key_ptr.*, pattern) and !isAllowActionValue(rule.value_ptr.*)) return true;
                }
            },
            else => |value| if (samePermissionKey(pattern, "*") and !isAllowActionValue(value)) return true,
        }
    }
    return false;
}

fn removeOneAllowRule(permission: *std.json.ObjectMap, category: []const u8, pattern: []const u8) bool {
    var it = permission.iterator();
    while (it.next()) |entry| {
        if (!samePermissionKey(entry.key_ptr.*, category)) continue;
        switch (entry.value_ptr.*) {
            .string => {
                if (!samePermissionKey(pattern, "*") or !isAllowActionValue(entry.value_ptr.*)) continue;
                _ = permission.orderedRemove(entry.key_ptr.*);
                return true;
            },
            .object => |*rules| {
                const pattern_key = canonicalPermissionKey(rules, pattern, true) orelse continue;
                _ = rules.orderedRemove(pattern_key);
                if (rules.count() == 0) _ = permission.orderedRemove(entry.key_ptr.*);
                return true;
            },
            else => {},
        }
    }
    return false;
}

fn canonicalPermissionKey(object: *const std.json.ObjectMap, expected: []const u8, allow_only: bool) ?[]const u8 {
    var iterator = object.iterator();
    while (iterator.next()) |entry| {
        if (!samePermissionKey(entry.key_ptr.*, expected)) continue;
        if (allow_only and !isAllowActionValue(entry.value_ptr.*)) continue;
        return entry.key_ptr.*;
    }
    return null;
}

fn validateCandidate(
    alloc: Allocator,
    bytes: []const u8,
    mutation: SettingsMutation,
    expected_root: std.json.Value,
) !void {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const parsed_value = settings_toml.parseInto(arena_state.allocator(), bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidSettingsFormat,
    };
    if (parsed_value != .object) return error.InvalidSettingsFormat;
    if (!settings_toml.equalValues(parsed_value, expected_root)) return error.InvalidSettingsFormat;
    try validateKnownSettingsObject(parsed_value.object, false);
    const workspace_root = switch (mutation) {
        .user => return,
        .workspace_directory => |workspace| workspace.workspace_root,
        .permission => |permission| switch (permission.scope) {
            .user => return,
            .local => permission.workspace_root.?,
        },
        .project_mcp => |project_mcp| project_mcp.workspace_root,
    };
    const workspace_may_be_absent = switch (mutation) {
        .workspace_directory => |workspace| workspace.patch != .add,
        .project_mcp => |project_mcp| project_mcp.action == .reset,
        else => false,
    };
    const workspaces = parsed_value.object.get("workspaces") orelse {
        if (workspace_may_be_absent) return;
        return error.InvalidSettingsFormat;
    };
    if (workspaces != .object) return error.InvalidSettingsFormat;
    const workspace = workspaces.object.get(workspace_root) orelse {
        if (workspace_may_be_absent) return;
        return error.InvalidSettingsFormat;
    };
    if (workspace != .object) return error.InvalidSettingsFormat;
    try validateKnownSettingsObject(workspace.object, true);
    if (mutation == .project_mcp) {
        var diagnostics: std.ArrayList(project_config.WorkspaceDiagnostic) = .empty;
        defer {
            for (diagnostics.items) |*diagnostic| diagnostic.deinit(alloc);
            diagnostics.deinit(alloc);
        }
        var choices = project_config.parseChoices(alloc, workspace, &diagnostics) catch
            return error.InvalidSettingsFormat;
        choices.deinit(alloc);
    }
}

fn validateKnownSettingsObject(
    object: std.json.ObjectMap,
    tolerate_non_object_user_containers: bool,
) !void {
    if (object.get("provider")) |value| {
        if (value != .string or model_provider.parse(value.string) == null) {
            return error.InvalidSettingsFormat;
        }
    }
    if (object.get("models")) |value| {
        if (value != .object) return error.InvalidSettingsFormat;
        var iterator = value.object.iterator();
        while (iterator.next()) |entry| {
            const provider = model_provider.parse(entry.key_ptr.*) orelse
                return error.InvalidSettingsFormat;
            if (!std.mem.eql(u8, entry.key_ptr.*, provider.label()) or
                entry.value_ptr.* != .string)
            {
                return error.InvalidSettingsFormat;
            }
            try validateModel(entry.value_ptr.string);
        }
    }
    if (object.get("permission_mode")) |value| {
        if (value != .string or types.PermissionMode.parse(value.string) == null) {
            return error.InvalidSettingsFormat;
        }
    }
    if (object.get("theme")) |value| {
        if (value != .string) return error.InvalidSettingsFormat;
    }
    if (object.get("credential_source")) |value| {
        if (value != .string or types.parseCredentialSource(value.string) == null) {
            return error.InvalidSettingsFormat;
        }
    }
    if (object.get("max_agent_steps")) |value| {
        if (value != .integer or value.integer < 0) return error.InvalidSettingsFormat;
    }
    if (object.get("max_tool_result_bytes")) |value| {
        if (value != .integer or value.integer < tool_result_limits.min_configured_tool_result_bytes) {
            return error.InvalidSettingsFormat;
        }
    }
    if (object.get("auto_compact_percent")) |value| {
        if (value != .integer or value.integer < 0 or !compactor.isValidPercent(@intCast(value.integer))) {
            return error.InvalidSettingsFormat;
        }
    }
    if (object.get("context_limits")) |value| {
        _ = context_limits.parseJsonObject(value) catch return error.InvalidSettingsFormat;
    }
    inline for (&.{ "context", "fast_mode", "ultrafast_mode", "auto_upgrade", "slash_menu_categories", "startup_scrollback", "yolo_acknowledged" }) |key| {
        if (object.get(key)) |value| {
            if (value != .bool) return error.InvalidSettingsFormat;
        }
    }
    if (object.get("effort")) |value| {
        switch (value) {
            .null => {},
            .string => |raw| if (types.ReasoningEffort.parse(raw) == null) return error.InvalidSettingsFormat,
            else => return error.InvalidSettingsFormat,
        }
    }
    if (object.get("additional_directories")) |value| {
        if (value != .array or value.array.items.len > workspace_access.max_additional_directories) {
            return error.InvalidSettingsFormat;
        }
        for (value.array.items, 0..) |item, index| {
            if (item != .string) return error.InvalidSettingsFormat;
            const path = item.string;
            if (!validAdditionalDirectoryPath(path)) return error.InvalidSettingsFormat;
            for (value.array.items[0..index]) |previous| {
                if (previous == .string and std.mem.eql(u8, path, previous.string)) {
                    return error.InvalidSettingsFormat;
                }
            }
        }
    }
    if (object.get("prompt_history")) |value| {
        if (value == .object) {
            if (value.object.get("enabled")) |enabled| {
                if (enabled != .bool) return error.InvalidSettingsFormat;
            }
        } else if (!tolerate_non_object_user_containers) {
            return error.InvalidSettingsFormat;
        }
    }
    if (object.get("statusLine")) |value| {
        if (value == .object) {
            inline for (&.{"context"}) |key| {
                if (value.object.get(key)) |enabled| {
                    if (enabled != .bool) return error.InvalidSettingsFormat;
                }
            }
            if (!tolerate_non_object_user_containers) {
                if (value.object.get("workspace")) |enabled| {
                    if (enabled != .bool) return error.InvalidSettingsFormat;
                }
            }
        } else if (!tolerate_non_object_user_containers) {
            return error.InvalidSettingsFormat;
        }
    }
}

fn fingerprintOptional(bytes: ?[]const u8) [std.crypto.hash.sha2.Sha256.digest_length]u8 {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    if (bytes) |value| {
        std.crypto.hash.sha2.Sha256.hash(value, &digest, .{});
    } else {
        std.crypto.hash.sha2.Sha256.hash("absent settings primary", &digest, .{});
    }
    return digest;
}

fn parseSequence(name: []const u8) ?u64 {
    if (!std.mem.startsWith(u8, name, "settings.toml.backup.") and
        !std.mem.startsWith(u8, name, "settings.toml.corrupt."))
    {
        return null;
    }
    const first_dash = std.mem.indexOfScalar(u8, name, '-') orelse return null;
    const sequence_start = first_dash + 1;
    if (sequence_start + 16 >= name.len or name[sequence_start + 16] != '-') return null;
    return std.fmt.parseInt(u64, name[sequence_start .. sequence_start + 16], 16) catch null;
}

fn parseBackupTimestamp(name: []const u8) ?i64 {
    const prefixes = [_][]const u8{
        "settings.toml.backup.",
        "settings.toml.corrupt.",
    };
    var suffix: ?[]const u8 = null;
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) {
            suffix = name[prefix.len..];
            break;
        }
    }
    const text = suffix orelse return null;
    const end = std.mem.indexOfScalar(u8, text, '-') orelse text.len;
    if (end == 0) return null;
    return std.fmt.parseInt(i64, text[0..end], 10) catch null;
}

pub fn backupNameNewerThan(lhs: []const u8, rhs: []const u8) bool {
    const lhs_sequence = parseSequence(lhs);
    const rhs_sequence = parseSequence(rhs);
    if (lhs_sequence != null and rhs_sequence != null and lhs_sequence.? != rhs_sequence.?) {
        return lhs_sequence.? > rhs_sequence.?;
    }
    if (lhs_sequence != null and rhs_sequence == null) return true;
    if (lhs_sequence == null and rhs_sequence != null) return false;
    const lhs_timestamp = parseBackupTimestamp(lhs);
    const rhs_timestamp = parseBackupTimestamp(rhs);
    if (lhs_timestamp != null and rhs_timestamp != null and lhs_timestamp.? != rhs_timestamp.?) {
        return lhs_timestamp.? > rhs_timestamp.?;
    }
    return std.mem.order(u8, lhs, rhs) == .gt;
}

fn nextBackupSequence(dir: std.Io.Dir) !u64 {
    var iterator = dir.iterate();
    var maximum: u64 = 0;
    while (try iterator.next(io_mod.getIo())) |entry| {
        const sequence = parseSequence(entry.name) orelse continue;
        maximum = @max(maximum, sequence);
    }
    return std.math.add(u64, maximum, 1) catch error.BackupSequenceExhausted;
}

fn containsCopyWithFingerprint(
    alloc: Allocator,
    dir: std.Io.Dir,
    kind: []const u8,
    bytes: []const u8,
) !bool {
    const expected = fingerprintOptional(bytes);
    const prefix = try std.fmt.allocPrint(alloc, "settings.toml.{s}.", .{kind});
    defer alloc.free(prefix);
    var iterator = dir.iterate();
    while (try iterator.next(io_mod.getIo())) |entry| {
        if (!std.mem.startsWith(u8, entry.name, prefix)) continue;
        const stat = dir.statFile(io_mod.getIo(), entry.name, .{ .follow_symlinks = false }) catch continue;
        if (stat.kind != .file or stat.nlink != 1 or stat.size > max_settings_bytes) continue;
        var file = dir.openFile(io_mod.getIo(), entry.name, .{
            .allow_directory = false,
            .follow_symlinks = false,
            .resolve_beneath = true,
        }) catch continue;
        defer file.close(io_mod.getIo());
        io_mod.adoptNoFollowOpen(&file);
        const copy = io_mod.readFileToEnd(alloc, &file, max_settings_bytes + 1) catch continue;
        defer alloc.free(copy);
        const copy_fingerprint = fingerprintOptional(copy);
        if (std.mem.eql(u8, &expected, &copy_fingerprint)) return true;
    }
    return false;
}

fn pruneSequencedCopies(
    alloc: Allocator,
    dir: std.Io.Dir,
    kind: []const u8,
    keep_count: usize,
) !void {
    const prefix = try std.fmt.allocPrint(alloc, "settings.toml.{s}.", .{kind});
    defer alloc.free(prefix);
    var names: std.ArrayList([]u8) = .empty;
    defer {
        for (names.items) |name| alloc.free(name);
        names.deinit(alloc);
    }
    var iterator = dir.iterate();
    while (try iterator.next(io_mod.getIo())) |entry| {
        if (!std.mem.startsWith(u8, entry.name, prefix) or parseBackupTimestamp(entry.name) == null) continue;
        try names.append(alloc, try alloc.dupe(u8, entry.name));
    }
    sort_utils.sort([]u8, names.items, {}, struct {
        fn lessThan(_: void, lhs: []u8, rhs: []u8) bool {
            return backupNameNewerThan(lhs, rhs);
        }
    }.lessThan);
    if (names.items.len <= keep_count) return;
    var deleted = false;
    for (names.items[keep_count..]) |name| {
        const stat = dir.statFile(io_mod.getIo(), name, .{ .follow_symlinks = false }) catch continue;
        if (stat.kind != .file or stat.nlink != 1) continue;
        dir.deleteFile(io_mod.getIo(), name) catch |err| {
            debug_trace.logf("config", "settings backup prune skipped err={s}", .{@errorName(err)});
            continue;
        };
        deleted = true;
    }
    if (deleted) try io_mod.syncVerifiedDir(dir);
}

fn writeStoreFixture(dir: std.Io.Dir, sub_path: []const u8, text: []const u8) !void {
    var file = try dir.createFile(io_mod.getIo(), sub_path, .{ .truncate = true });
    defer file.close(io_mod.getIo());
    try file.writeStreamingAll(io_mod.getIo(), text);
}

test "allowlist mutations only touch allow rules and keep the permission block" {
    const alloc = std.testing.allocator;
    const io = io_mod.getIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "home/.rooie");
    try tmp.dir.createDirPath(io, "workspace");
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
    defer alloc.free(workspace);
    const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "home");
    defer alloc.free(home);
    const fixture = try std.fmt.allocPrint(
        alloc,
        "permission.edit = \"deny\"\n[permission.bash]\n\"rm *\" = \"deny\"\n\"curl *\" = \"ask\"\n\"git *\" = \"allow\"\n\"rm2 *\" = \"DENY\"\n[permission.read]\n\"*\" = \"allow\"\n[workspaces.\"{s}\".permission.bash]\n\"echo ok\" = \"allow\"\n\" echo ok \" = \"allow\"\n",
        .{workspace},
    );
    defer alloc.free(fixture);
    try writeStoreFixture(tmp.dir, "home/.rooie/settings.toml", fixture);
    var store = try Store.initFromHome(alloc, home, .writable);
    defer store.deinit(alloc);

    for ([_][]const u8{ "rm *", "curl *", "rm2 *" }) |pat| {
        var out = try store.applyPermissionPatch(alloc, .{
            .scope = .user,
            .workspace_root = null,
            .patch = .{ .remove = .{ .category = "bash", .pattern = pat } },
        });
        defer out.deinit(alloc);
        try std.testing.expect(out == .unchanged);
    }
    for ([_]struct { []const u8, []const u8 }{
        .{ "bash", "rm *" },
        .{ "bash", "curl *" },
        .{ "bash", "rm2 *" },
        .{ "edit", "*" },
    }) |pair| {
        try std.testing.expectError(error.PermissionRuleNotAllow, store.applyPermissionPatch(alloc, .{
            .scope = .user,
            .workspace_root = null,
            .patch = .{ .add = .{ .category = pair[0], .pattern = pair[1], .action = .allow } },
        }));
    }
    for ([_]struct { []const u8, []const u8 }{ .{ "bash", "git *" }, .{ "read", "*" } }) |pair| {
        var out = try store.applyPermissionPatch(alloc, .{
            .scope = .user,
            .workspace_root = null,
            .patch = .{ .add = .{ .category = pair[0], .pattern = pair[1], .action = .allow } },
        });
        defer out.deinit(alloc);
        try std.testing.expect(out == .unchanged);
    }
    var rem = try store.applyPermissionPatch(alloc, .{
        .scope = .local,
        .workspace_root = workspace,
        .patch = .{ .remove = .{ .category = "bash", .pattern = "echo ok" } },
    });
    defer rem.deinit(alloc);
    try std.testing.expect(rem == .committed);
    try std.testing.expectEqual(@as(usize, 2), rem.committed.permission_rules_removed);
    const after = try store.readPrimaryForTest(alloc);
    defer alloc.free(after);
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const root = try settings_toml.parseInto(arena_state.allocator(), after);
    const ws_obj = root.object.get("workspaces").?.object.get(workspace).?.object;
    const permission = ws_obj.get("permission") orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 0), permission.object.count());
}
