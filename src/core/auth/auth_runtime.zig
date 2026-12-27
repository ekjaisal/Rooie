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
const api_key_validator = @import("api_key_validator.zig");
const auth_transition = @import("auth_transition.zig");
const credentials = @import("credentials.zig");
const host = @import("../hosts/host.zig");
const io_mod = @import("../shared/io.zig");
const model_provider = @import("../config/model_provider.zig");
const oauth_transport = @import("oauth_transport.zig");
const secret = @import("secret.zig");
const types = @import("../shared/types.zig");

const Allocator = std.mem.Allocator;

pub const SourceSet = std.EnumSet(credentials.Source);

pub const CredentialRefreshMode = enum {
    if_needed,
    force,
};

fn sourceLabelOrMissing(source: ?credentials.Source) []const u8 {
    return credentials.sourceLabel(source orelse return "missing");
}

pub const CredentialFailureReason = enum {
    temporary_unavailable,
    invalid_credential,
    invalid_storage,
    persistence_uncertain,
    authority_changed,
};

pub const CredentialFailure = struct {
    source: credentials.Source,
    reason: CredentialFailureReason,
    pub fn retryable(self: CredentialFailure) bool {
        return self.reason == .temporary_unavailable;
    }
    pub fn requiresSignIn(self: CredentialFailure) bool {
        return self.reason == .invalid_credential or self.reason == .persistence_uncertain;
    }
};

pub fn classifyCredentialFailure(
    source: credentials.Source,
    err: anyerror,
) CredentialFailure {
    return .{
        .source = source,
        .reason = switch (err) {
            error.AccessDenied,
            error.ExpiredToken,
            error.InvalidToken,
            => .invalid_credential,
            error.InvalidAuthSession,
            error.KeychainItemNotFound,
            error.CredentialStorageUnavailable,
            error.DurablePathUnsafe,
            error.StoredKeyUnreadable,
            error.StoredKeyInsecure,
            error.HomeNotSet,
            error.UserNotSet,
            => .invalid_storage,
            error.CredentialRefreshPersistenceUncertain,
            error.CredentialPersistenceFailed,
            error.DurableReplacePreRenameFailed,
            error.DurableReplacePostRenameFailed,
            => .persistence_uncertain,
            error.CredentialAuthorityChanged,
            error.SessionChanged,
            => .authority_changed,
            else => .temporary_unavailable,
        },
    };
}

pub const FailureReason = enum {
    credential_refresh_failed,
    http_unauthorized,
};

pub const FailureSnapshot = struct {
    source: credentials.Source,
    reason: FailureReason,
    http_status: ?std.http.Status = null,
    pub fn fromHttp(status: std.http.Status, source: ?credentials.Source) ?FailureSnapshot {
        if (status != .unauthorized) return null;
        return .{
            .source = source orelse return null,
            .reason = .http_unauthorized,
            .http_status = status,
        };
    }
    pub fn renderText(self: FailureSnapshot, alloc: Allocator) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        try out.writer.print("{s} {s}", .{
            credentials.sourceLabel(self.source),
            switch (self.reason) {
                .credential_refresh_failed => "credential refresh failed",
                .http_unauthorized => "authentication failed",
            },
        });
        if (self.http_status) |status| {
            try out.writer.print(" – HTTP {d}", .{@intFromEnum(status)});
        }
        return try out.toOwnedSlice();
    }
    pub fn renderJson(self: FailureSnapshot, alloc: Allocator) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        try self.writeJson(&out.writer);
        return try out.toOwnedSlice();
    }
    pub fn writeJson(self: FailureSnapshot, writer: *std.Io.Writer) !void {
        try writer.writeAll("{\"source\":");
        try std.json.Stringify.value(credentials.sourceLabel(self.source), .{}, writer);
        try writer.writeAll(",\"reason\":");
        try std.json.Stringify.value(@tagName(self.reason), .{}, writer);
        if (self.http_status) |status| {
            try writer.print(",\"http_status\":{d}", .{@intFromEnum(status)});
        }
        try writer.writeByte('}');
    }
};

pub fn requestPathCredentialVerifiedRecently(source: credentials.Source) bool {
    _ = source;
    return false;
}

pub fn refreshCredentialForAccount(
    transport: oauth_transport.Provider,
    alloc: Allocator,
    source: credentials.Source,
    mode: CredentialRefreshMode,
    expected_account_id: ?[]const u8,
) !?credentials.Credential {
    _ = transport;
    _ = alloc;
    _ = source;
    _ = mode;
    _ = expected_account_id;
    return null;
}

pub const CredentialPreparationError = Allocator.Error || error{
    CredentialStorageUnavailable,
    CredentialTemporarilyUnavailable,
    CredentialRefreshPersistenceUncertain,
    CredentialAuthorityChanged,
};

pub fn prepareCredential(
    alloc: Allocator,
    transport: oauth_transport.Provider,
    secret_store: host.SecretStore,
    provider: model_provider.ProviderId,
    preferred: ?credentials.Source,
) CredentialPreparationError!?credentials.Credential {
    var resolution = credentials.resolveForProvider(
        alloc,
        transport,
        secret_store,
        .refresh_if_needed,
        provider,
        preferred,
    ) catch |err| failure: {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        break :failure credentials.Resolution{ .failure = .{
            .source = requestedSource(provider, preferred) orelse .configured,
            .err = err,
        } };
    };
    return prepareResolvedCredential(alloc, &resolution);
}

fn prepareResolvedCredential(
    alloc: Allocator,
    resolution: *credentials.Resolution,
) CredentialPreparationError!?credentials.Credential {
    var credential = resolution.credential orelse {
        if (resolution.failure) |failure| {
            if (preparationError(classifyCredentialFailure(failure.source, failure.err))) |err| return err;
            return null;
        }
        return null;
    };
    resolution.credential = null;
    const valid_empty_configured = credential.source == .configured and credential.token.len == 0;
    if (!valid_empty_configured and credential.token.len == 0) {
        credential.deinit(alloc);
        return null;
    }
    if (!valid_empty_configured) {
        for (credential.token) |byte| {
            if (byte <= 0x20 or byte >= 0x7f) {
                credential.deinit(alloc);
                return null;
            }
        }
    }
    return credential;
}

pub fn requestedSource(
    provider: model_provider.ProviderId,
    preferred: ?credentials.Source,
) ?credentials.Source {
    _ = preferred;
    return if (provider.isSet()) .configured else null;
}

pub fn preparationError(failure: CredentialFailure) ?CredentialPreparationError {
    return switch (failure.reason) {
        .invalid_credential => null,
        .invalid_storage => error.CredentialStorageUnavailable,
        .temporary_unavailable => error.CredentialTemporarilyUnavailable,
        .persistence_uncertain => error.CredentialRefreshPersistenceUncertain,
        .authority_changed => error.CredentialAuthorityChanged,
    };
}

pub fn preparationFailureNotice(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.CredentialStorageUnavailable => "Saved credential storage is unavailable. Check the saved credential, then retry.",
        error.CredentialTemporarilyUnavailable => "Credential refresh is temporarily unavailable. Retry shortly.",
        error.CredentialRefreshPersistenceUncertain => "Credential could not be saved. Check authentication storage before signing in again.",
        error.CredentialAuthorityChanged => "The credential account changed. Review authentication before retrying.",
        else => null,
    };
}

pub fn preparationFailureText(alloc: Allocator, provider: model_provider.ProviderId, err: anyerror) ![]u8 {
    _ = provider;
    const failure = classifyCredentialFailure(.configured, err);
    const normalized = preparationError(failure) orelse return alloc.dupe(u8, "Configured provider authentication is unavailable.");
    return alloc.dupe(u8, preparationFailureNotice(normalized).?);
}

pub const AcquisitionAction = enum {
    connections,
    switch_provider,
    automatic,
};

pub const PickerStage = enum {
    root,
    connections,
    provider,
};

pub const Choice = union(enum) {
    provider: model_provider.ProviderId,
    source: credentials.Source,
    action: AcquisitionAction,
    pub fn eql(self: Choice, other: Choice) bool {
        return switch (self) {
            .provider => |provider| switch (other) {
                .provider => |other_provider| provider.eql(other_provider),
                .source, .action => false,
            },
            .source => |source| switch (other) {
                .source => |other_source| source == other_source,
                .provider, .action => false,
            },
            .action => |action| switch (other) {
                .provider, .source => false,
                .action => |other_action| action == other_action,
            },
        };
    }
};

pub const PickerView = struct {
    active: bool = false,
    available_sources: SourceSet = .empty,
    unavailable_sources: SourceSet = .empty,
    selected_choice: ?Choice = null,
    active_source: ?credentials.Source = null,
    active_provider: model_provider.ProviderId = .{},
    include_skip: bool = false,
    stage: PickerStage = .root,
    pub fn activeSourceLabel(self: PickerView) []const u8 {
        return sourceLabelOrMissing(self.active_source);
    }
    pub fn choiceCount(self: PickerView) usize {
        _ = self;
        return 0;
    }
    pub fn choiceAt(self: PickerView, index: usize) ?Choice {
        _ = self;
        _ = index;
        return null;
    }
    pub fn choiceIsSelected(self: PickerView, choice: Choice) bool {
        const selected = self.selected_choice orelse return false;
        return selected.eql(choice);
    }
    pub fn selectedIndex(self: PickerView) usize {
        _ = self;
        return 0;
    }
    pub fn choiceLabel(self: PickerView, choice: Choice) []const u8 {
        _ = self;
        return switch (choice) {
            .provider => |provider| provider.label(),
            .source => |source| credentials.sourceLabel(source),
            .action => |action| switch (action) {
                .connections => "Connections",
                .switch_provider => "Switch provider",
                .automatic => "Automatic",
            },
        };
    }
    pub fn choiceDescription(self: PickerView, choice: Choice) []const u8 {
        _ = self;
        _ = choice;
        return "";
    }
    pub fn choiceEnabled(self: PickerView, choice: Choice) bool {
        _ = self;
        _ = choice;
        return false;
    }
};

pub const MissingHelpSurface = enum {
    cli,
    interactive,
};

pub const StatusSnapshot = struct {
    active_source: ?credentials.Source = null,
    required_source: ?credentials.Source = null,
    failure: ?CredentialFailure = null,
    expired: bool = false,
    pub fn deinit(self: *StatusSnapshot, _: Allocator) void {
        self.* = .{};
    }
    pub fn activeSourceLabel(self: StatusSnapshot) []const u8 {
        return sourceLabelOrMissing(self.active_source);
    }
    pub fn refreshable(self: StatusSnapshot) bool {
        _ = self;
        return false;
    }
    pub fn missingHelp(self: StatusSnapshot, surface: MissingHelpSurface) ?[]const u8 {
        if (self.active_source != null) return null;
        if (self.failure) |failure| {
            if (preparationError(failure)) |err| return preparationFailureNotice(err);
        }
        const automatic_help: []const u8 = switch (surface) {
            .cli => credentials.missing_credential_message,
            .interactive => credentials.missing_interactive_credential_message,
        };
        const required_source = self.required_source orelse return automatic_help;
        return switch (required_source) {
            .host_managed => automatic_help,
            .configured => "The configured provider credential is unavailable. Check its auth environment variable in the settings file; no other provider was selected.",
        };
    }
    pub fn formatDoctorDetail(self: StatusSnapshot, alloc: Allocator) ![]u8 {
        if (self.missingHelp(.cli)) |help| return alloc.dupe(u8, help);
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        try out.writer.print("{s} is configured", .{self.activeSourceLabel()});
        if (self.expired) try out.writer.writeAll("; session expired");
        try out.writer.print("; refreshable={s}", .{if (self.refreshable()) "true" else "false"});
        return try out.toOwnedSlice();
    }
};

pub fn loadStatusSnapshot(
    alloc: Allocator,
    secret_store: host.SecretStore,
    preferred: ?credentials.Source,
) !StatusSnapshot {
    return loadStatusSnapshotForProvider(alloc, secret_store, null, preferred);
}

pub fn loadStatusSnapshotForProvider(
    alloc: Allocator,
    secret_store: host.SecretStore,
    provider: ?model_provider.ProviderId,
    preferred: ?credentials.Source,
) !StatusSnapshot {
    const selected_provider = provider orelse return .{ .required_source = preferred };
    const resolution = credentials.resolveForProvider(
        alloc,
        oauth_transport.unavailable_provider,
        secret_store,
        .stored,
        selected_provider,
        preferred,
    ) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .{ .required_source = requestedSource(selected_provider, preferred) },
    };
    if (resolution.credential) |loaded| {
        var credential = loaded;
        defer credential.deinit(alloc);
        return .{ .active_source = credential.source };
    }
    return .{
        .required_source = requestedSource(selected_provider, preferred),
        .failure = if (resolution.failure) |failure| classifyCredentialFailure(failure.source, failure.err) else null,
    };
}

pub const View = struct {
    active_source: ?credentials.Source,
    available_inactive_sources: SourceSet,
    refreshable: bool,
    onboarding_skipped: bool,
    pub fn activeSourceLabel(self: View) []const u8 {
        return sourceLabelOrMissing(self.active_source);
    }
};

pub const GatewayCredential = struct {
    api_key: ?[]const u8,
    source: credentials.Source,
};

pub const ProviderCredentialSelection = union(enum) {
    unchanged,
    selected,
    missing,
    failed: credentials.LoadFailure,
};

pub const StartupCredentialRequest = struct {
    provider: model_provider.ProviderId,
    preferred: ?credentials.Source,
};

pub const StartupCredentialOutcome = union(enum) {
    resolved: credentials.Resolution,
    failed: anyerror,
    pub fn deinit(self: *StartupCredentialOutcome) void {
        switch (self.*) {
            .resolved => |*resolution| if (resolution.credential) |*credential| {
                credential.deinit(std.heap.c_allocator);
                resolution.credential = null;
            },
            .failed => {},
        }
    }
};

pub const Runtime = struct {
    const Self = @This();
    api_key_validator: api_key_validator.Provider = api_key_validator.unavailable_provider,
    oauth_transport: oauth_transport.Provider = oauth_transport.unavailable_provider,
    secret_store: host.SecretStore = host.unavailable_secret_store,
    auth_mode: credentials.AuthMode = .local,
    selected_credential: ?credentials.Credential = null,
    credential_failure: ?struct {
        failure: CredentialFailure,
        notice_claimed: bool,
    } = null,
    source_inventory: SourceSet = .empty,
    unavailable_sources: SourceSet = .empty,
    onboarding_skipped: bool = false,
    pub fn init(
        validator: api_key_validator.Provider,
        transport: oauth_transport.Provider,
        secret_store: host.SecretStore,
    ) Self {
        return initWithMode(validator, transport, secret_store, .local);
    }
    pub fn initWithMode(
        validator: api_key_validator.Provider,
        transport: oauth_transport.Provider,
        secret_store: host.SecretStore,
        auth_mode: credentials.AuthMode,
    ) Self {
        return .{
            .api_key_validator = validator,
            .oauth_transport = transport,
            .secret_store = secret_store,
            .auth_mode = auth_mode,
        };
    }
    pub fn initInto(
        storage: *Self,
        validator: api_key_validator.Provider,
        transport: oauth_transport.Provider,
        secret_store: host.SecretStore,
    ) void {
        initIntoWithMode(storage, validator, transport, secret_store, .local);
    }
    pub fn initIntoWithMode(
        storage: *Self,
        validator: api_key_validator.Provider,
        transport: oauth_transport.Provider,
        secret_store: host.SecretStore,
        auth_mode: credentials.AuthMode,
    ) void {
        storage.* = .{
            .api_key_validator = validator,
            .oauth_transport = transport,
            .secret_store = secret_store,
            .auth_mode = auth_mode,
        };
    }
    pub fn deinit(self: *Self, alloc: Allocator) void {
        if (self.selected_credential) |*credential| credential.deinit(alloc);
        self.* = .{};
    }
    pub fn gatewayCredential(self: *const Self) ?GatewayCredential {
        if (self.auth_mode == .host_managed) return .{ .api_key = null, .source = .host_managed };
        const credential = self.selected_credential orelse return null;
        return .{ .api_key = credential.token, .source = credential.source };
    }
    pub fn apiKey(self: *const Self) ?[]const u8 {
        const credential = self.gatewayCredential() orelse return null;
        return credential.api_key;
    }
    pub fn isHostManaged(self: *const Self) bool {
        return self.auth_mode == .host_managed;
    }
    pub fn authMode(self: *const Self) credentials.AuthMode {
        return self.auth_mode;
    }
    pub fn oauthTransport(self: *const Self) oauth_transport.Provider {
        return self.oauth_transport;
    }
    pub fn secretStore(self: *const Self) host.SecretStore {
        return self.secret_store;
    }
    pub fn modelCatalogAccess(self: *const Self) credentials.CatalogAccess {
        if (self.auth_mode == .host_managed) return .host_managed;
        if (self.credentialFailure()) |failure| {
            return credentials.catalogAccessAfterRefreshFailure(failure.source);
        }
        return credentials.catalogAccessAt(self.selected_credential, io_mod.milliTimestamp());
    }
    pub fn recordCredentialFailure(
        self: *Self,
        failure: CredentialFailure,
        options: struct { notify: bool = true },
    ) bool {
        const same_failure = if (self.credential_failure) |current|
            current.failure.source == failure.source and current.failure.reason == failure.reason
        else
            false;
        if (!same_failure) self.credential_failure = .{ .failure = failure, .notice_claimed = false };
        if (!options.notify or self.credential_failure.?.notice_claimed) return false;
        self.credential_failure.?.notice_claimed = true;
        return true;
    }
    pub fn credentialFailure(self: *const Self) ?CredentialFailure {
        const episode = self.credential_failure orelse return null;
        return if (self.credentialSource() == episode.failure.source) episode.failure else null;
    }
    pub fn credentialSource(self: *const Self) ?credentials.Source {
        if (self.auth_mode == .host_managed) return .host_managed;
        const credential = self.selected_credential orelse return null;
        return credential.source;
    }
    pub fn accountId(self: *const Self) ?[]const u8 {
        if (self.auth_mode == .host_managed) return null;
        const credential = self.selected_credential orelse return null;
        return credential.accountId();
    }
    pub fn credentialNeedsRefresh(self: *const Self) bool {
        _ = self;
        return false;
    }
    pub fn statusSnapshot(self: *const Self, provider: model_provider.ProviderId, preferred: ?credentials.Source) StatusSnapshot {
        if (self.auth_mode == .host_managed) return .{ .active_source = .host_managed };
        const credential = self.selected_credential orelse return .{
            .required_source = requestedSource(provider, preferred),
            .failure = self.credential_failure.?.failure,
        };
        return .{ .active_source = credential.source };
    }
    pub fn view(self: *const Self) View {
        const active_source = self.credentialSource();
        var available_inactive_sources = self.source_inventory;
        if (active_source) |source| available_inactive_sources.remove(source);
        return .{
            .active_source = active_source,
            .available_inactive_sources = available_inactive_sources,
            .refreshable = false,
            .onboarding_skipped = self.onboarding_skipped,
        };
    }
    pub fn recordStartupStatus(
        self: *Self,
        load_failure: ?credentials.LoadFailure,
        onboarding_skipped: bool,
    ) void {
        self.onboarding_skipped = onboarding_skipped;
        if (self.auth_mode == .local and self.selected_credential == null) {
            self.credential_failure = if (load_failure) |failure| .{
                .failure = classifyCredentialFailure(failure.source, failure.err),
                .notice_claimed = true,
            } else null;
        }
    }
    pub fn skipOnboarding(self: *Self) void {
        self.onboarding_skipped = true;
    }
    pub fn sourceInventoryRefreshActive(self: *const Self) bool {
        _ = self;
        return false;
    }
    pub fn refreshSourceInventory(self: *Self, alloc: Allocator) !void {
        _ = alloc;
        if (self.auth_mode == .host_managed) {
            self.source_inventory = .empty;
            self.unavailable_sources = .empty;
            return;
        }
        self.source_inventory = .empty;
        if (self.credentialSource()) |source| self.source_inventory.insert(source);
        self.unavailable_sources = .empty;
    }
    pub fn pickerView(self: *const Self) PickerView {
        return .{
            .active = false,
            .available_sources = self.source_inventory,
            .unavailable_sources = self.unavailable_sources,
            .selected_choice = null,
            .active_source = self.credentialSource(),
            .include_skip = self.onboarding_skipped,
        };
    }
    pub fn openPicker(self: *Self, alloc: Allocator) void {
        _ = self;
        _ = alloc;
    }
    pub fn openPickerForProvider(self: *Self, alloc: Allocator, active_provider: model_provider.ProviderId) void {
        _ = self;
        _ = alloc;
        _ = active_provider;
    }
    pub fn openOnboardingPicker(self: *Self, alloc: Allocator) void {
        _ = self;
        _ = alloc;
    }
    pub fn openProviderPicker(self: *Self, alloc: Allocator, active_provider: model_provider.ProviderId) void {
        _ = self;
        _ = alloc;
        _ = active_provider;
    }
    pub fn closePicker(self: *Self, alloc: Allocator) void {
        _ = self;
        _ = alloc;
    }
    pub fn popPickerStage(self: *Self, alloc: Allocator) bool {
        _ = self;
        _ = alloc;
        return false;
    }
    pub fn movePicker(self: *Self, delta: i32) bool {
        _ = self;
        _ = delta;
        return false;
    }
    pub fn takePickerChoice(self: *Self, alloc: Allocator) ?Choice {
        _ = self;
        _ = alloc;
        return null;
    }
    pub fn signInEntryActive(self: *const Self) bool {
        _ = self;
        return false;
    }
    pub fn signInCodeEntryActive(self: *const Self) bool {
        _ = self;
        return false;
    }
    pub fn replaceSignInCodeInput(self: *Self, alloc: Allocator, input: []const u8) !bool {
        _ = self;
        _ = alloc;
        _ = input;
        return false;
    }
    pub fn adoptCredential(self: *Self, alloc: Allocator, credential: *credentials.Credential) bool {
        return self.adoptPreparedCredential(alloc, credential) != .none;
    }
    pub fn adoptPreparedCredential(
        self: *Self,
        alloc: Allocator,
        credential: *credentials.Credential,
    ) auth_transition.CredentialChange {
        const change = self.preparedCredentialChange(credential.*);
        const source = credential.source;
        if (self.selected_credential) |*selected| selected.deinit(alloc);
        self.selected_credential = credential.*;
        self.credential_failure = null;
        credential.token = &.{};
        credential.account_id = null;
        self.source_inventory.insert(source);
        self.unavailable_sources.remove(source);
        return change;
    }
    pub fn preparedCredentialChange(
        self: *const Self,
        credential: credentials.Credential,
    ) auth_transition.CredentialChange {
        return if (self.selected_credential) |selected|
            auth_transition.decideCredentialChange(
                credentialAuthorityFacts(selected),
                credentialAuthorityFacts(credential),
                !std.mem.eql(u8, selected.token, credential.token) or
                    selected.refresh_after_ms != credential.refresh_after_ms,
            )
        else
            .authority;
    }
    pub fn selectSource(self: *Self, alloc: Allocator, source: credentials.Source) !?bool {
        _ = self;
        _ = alloc;
        _ = source;
        return null;
    }
    pub fn selectForProvider(
        self: *Self,
        alloc: Allocator,
        provider: model_provider.ProviderId,
        preferred: ?credentials.Source,
    ) Allocator.Error!ProviderCredentialSelection {
        if (self.auth_mode == .host_managed) return .unchanged;
        var resolution = credentials.resolveForProvider(
            alloc,
            self.oauth_transport,
            self.secret_store,
            .stored,
            provider,
            preferred,
        ) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return .{ .failed = .{
                .source = requestedSource(provider, preferred) orelse .configured,
                .err = err,
            } };
        };
        defer if (resolution.credential) |*credential| credential.deinit(alloc);
        if (resolution.credential) |*credential| {
            return if (self.adoptCredential(alloc, credential)) .selected else .unchanged;
        }
        if (resolution.failure) |failure| return .{ .failed = failure };
        return .missing;
    }
    pub fn beginPromptCredentialRefresh(self: *Self) PromptCredentialRefreshStart {
        _ = self;
        return .not_needed;
    }
    pub fn pollPromptCredentialRefresh(self: *Self) PromptCredentialRefreshPoll {
        _ = self;
        return .idle;
    }
    pub fn cancelPromptCredentialRefresh(self: *Self) void {
        _ = self;
    }
    pub fn beginStartupCredentialLoad(self: *Self, request: StartupCredentialRequest) bool {
        _ = self;
        _ = request;
        return false;
    }
    pub fn deferStartupSourceInventory(self: *Self) void {
        _ = self;
    }
    pub fn takeDeferredStartupSourceInventory(self: *Self) bool {
        _ = self;
        return false;
    }
    pub fn startupCredentialPending(self: *const Self) bool {
        _ = self;
        return false;
    }
    pub fn takeStartupCredentialLoad(self: *Self) ?StartupCredentialOutcome {
        _ = self;
        return null;
    }
    pub fn stopProviderPreparation(self: *Self) void {
        _ = self;
    }
    pub fn cancelProviderPreparation(self: *Self) bool {
        _ = self;
        return false;
    }
    pub fn providerPreparationPending(self: *const Self) bool {
        _ = self;
        return false;
    }
    pub fn refreshSelectedCredentialIfNeeded(
        self: *Self,
        alloc: Allocator,
    ) !auth_transition.CredentialChange {
        _ = self;
        _ = alloc;
        return .none;
    }
    pub fn reselectByPrecedence(self: *Self, alloc: Allocator) !bool {
        _ = self;
        _ = alloc;
        return false;
    }
};

pub const PromptCredentialRefreshStart = enum {
    not_needed,
    started,
    pending,
    failed,
};

pub const PromptCredentialRefreshPoll = union(enum) {
    idle,
    pending,
    ready: credentials.Credential,
    failed: struct {
        source: credentials.Source,
        err: anyerror,
    },
    pub fn deinit(self: *PromptCredentialRefreshPoll) void {
        switch (self.*) {
            .ready => |*credential| credential.deinit(std.heap.c_allocator),
            .idle, .pending, .failed => {},
        }
        self.* = .idle;
    }
};

fn credentialAuthorityFacts(credential: credentials.Credential) auth_transition.CredentialAuthorityFacts {
    return .{
        .provider = .{},
        .source = credential.source,
        .account_id = credential.accountId(),
    };
}
