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
const config_runtime = @import("../config/config_runtime.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const io_mod = @import("../shared/io.zig");
const credentials = @import("../auth/credentials.zig");
const auth_runtime = @import("../auth/auth_runtime.zig");
const model_provider = @import("../config/model_provider.zig");
const provider_runtime = @import("provider_runtime.zig");
const types = @import("../shared/types.zig");

const provider_busy_message = "Provider switching is unavailable until active and queued work finishes.";

fn hostManagesAuth(app: anytype) bool {
    if (comptime @hasDecl(@TypeOf(app.auth), "isHostManaged")) {
        return app.auth.isHostManaged();
    }
    return false;
}

fn compactionOwnsCredentialFeedback(comptime App: type, app: *const App) bool {
    return if (comptime @hasField(App, "submission")) app.submission.compaction_pending else false;
}

pub const PendingPromptCredentialReadiness = enum {
    pending,
    current,
    rejected,
};

pub fn Runtime(comptime App: type) type {
    return struct {
        fn writeAuthNotice(app: *App, notice: types.SemanticNotice) !void {
            try app.writeDomainNotice(notice, true);
            app.shell.render_requests.request(.first_frame);
            if (comptime @hasDecl(App, "flushBeforeBlockingExternalWork")) {
                try app.flushBeforeBlockingExternalWork();
            }
        }
        fn missingCredentialMessage(app: *App) !bool {
            if (compactionOwnsCredentialFeedback(App, app)) return false;
            try app.writeDomainNotice(.{
                .topic = "auth",
                .tone = .warning,
                .body = "Configured provider authentication is unavailable. Check the settings file and its environment variable.",
            }, true);
            app.shell.render_requests.request(.footer);
            return false;
        }
        fn applyCredentialChange(app: *App, changed: bool) void {
            if (!changed) return;
            app.model_cache.reset();
            if (comptime @hasDecl(App, "startModelCacheWarmup")) {
                app.startModelCacheWarmup();
            }
            reconcileUsageCredential(app);
        }
        fn reconcileUsageCredential(app: *App) void {
            if (comptime !@hasField(App, "session") or !@hasField(@TypeOf(app.session), "usage")) return;
            if (comptime !@hasDecl(@TypeOf(app.session.usage), "clearReconciliationCredential")) return;
            if (hostManagesAuth(app)) {
                if (comptime @hasDecl(@TypeOf(app.session.usage), "replaceHostManagedReconciliationAuthority")) {
                    app.session.usage.replaceHostManagedReconciliationAuthority(
                        app.alloc,
                        provider_runtime.provider(app),
                    );
                }
                return;
            }
            if (app.auth.gatewayCredential()) |credential| {
                if (credential.api_key) |api_key| {
                    if (api_key.len > 0 and
                        comptime @hasDecl(@TypeOf(app.session.usage), "replaceProviderReconciliationCredential"))
                    {
                        app.session.usage.replaceProviderReconciliationCredential(
                            app.alloc,
                            provider_runtime.provider(app),
                            credential.source,
                            app.auth.accountId(),
                            api_key,
                        );
                        return;
                    }
                }
            }
            app.session.usage.clearReconciliationCredential();
        }
        fn ensureCredentialForProvider(app: *App, provider: model_provider.ProviderId) !bool {
            if (hostManagesAuth(app)) return true;
            if (!provider.isSet()) return app.auth.credentialSource() != null;
            if (comptime !@hasDecl(@TypeOf(app.auth), "selectForProvider")) {
                return app.auth.credentialSource() != null;
            }
            const selection = app.auth.selectForProvider(app.alloc, provider, null) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                debug_trace.logf("auth", "provider credential load failed err={s}", .{@errorName(err)});
                try writeAuthNotice(app, .{
                    .topic = "auth",
                    .tone = .@"error",
                    .body = "Could not load authentication settings. Check user settings, then press enter to retry.",
                });
                return false;
            };
            switch (selection) {
                .selected => {
                    applyCredentialChange(app, true);
                    return true;
                },
                .unchanged => return app.auth.credentialSource() != null,
                .failed => |failure| {
                    const classified = auth_runtime.classifyCredentialFailure(failure.source, failure.err);
                    const message = if (auth_runtime.preparationError(classified)) |err|
                        auth_runtime.preparationFailureNotice(err).?
                    else
                        "Authentication is unavailable. Check the provider settings.";
                    debug_trace.logf("auth", "credential unavailable source={t} err={s}", .{ failure.source, @errorName(failure.err) });
                    const body = try std.fmt.allocPrint(app.alloc, "{s}: {s}", .{ credentials.sourceLabel(failure.source), message });
                    defer app.alloc.free(body);
                    try writeAuthNotice(app, .{ .topic = "auth", .tone = .@"error", .body = body });
                    return false;
                },
                .missing => return missingCredentialMessage(app),
            }
        }
        pub fn admitPromptCredential(app: *App) !bool {
            if (comptime @hasField(App, "provider_selection")) {
                if (app.provider_selection.model_requests_blocked) {
                    try writeAuthNotice(app, .{
                        .topic = "auth",
                        .tone = .@"error",
                        .body = "Repair profile settings and restart rooie before sending a message.",
                    });
                    return false;
                }
            }
            if (hostManagesAuth(app)) return true;
            if (comptime provider_runtime.supported(App)) {
                return ensureCredentialForProvider(app, provider_runtime.provider(app));
            }
            return app.auth.credentialSource() != null;
        }
        pub fn restoreSessionCredential(app: *App, previous_provider: model_provider.ProviderId) !void {
            const provider = provider_runtime.provider(app);
            const provider_changed = !previous_provider.same_authority(provider);
            if (provider_changed) app.model_cache.resetForProviderChange();
            if (hostManagesAuth(app)) return;
            const available = ensureCredentialForProvider(app, provider) catch |err| {
                if (err == error.OutOfMemory) return err;
                debug_trace.logf("auth", "resumed credential load failed err={s}", .{@errorName(err)});
                try app.writeDomainNotice(.{
                    .topic = "auth",
                    .tone = .@"error",
                    .body = "Could not load authentication settings for the resumed session. Check user settings and retry.",
                }, true);
                app.shell.render_requests.request(.footer);
                return;
            };
            if (available and provider_changed) app.model_cache.reset();
            app.shell.render_requests.request(.footer);
        }
        pub fn runProviderCommand(app: *App) !void {
            if (hostManagesAuth(app)) {
                try writeAuthNotice(app, .{ .topic = "auth", .tone = .neutral, .body = credentials.host_managed_auth_message });
                return;
            }
            var body: std.Io.Writer.Allocating = .init(app.alloc);
            defer body.deinit();
            const definitions: []const @import("../config/configured_provider.zig").Definition =
                if (comptime @hasField(App, "provider_selection"))
                    app.provider_selection.definitions.definitions
                else
                    &.{};
            if (definitions.len == 0) {
                try body.writer.writeAll("No providers are configured. Run `rooie setup` and edit ~/.rooie/settings.toml.");
            } else {
                const current = if (comptime provider_runtime.supported(App)) provider_runtime.provider(app) else model_provider.ProviderId{};
                try body.writer.writeAll("Configured providers:");
                for (definitions) |definition| {
                    try body.writer.print("\n  {s}{s}", .{
                        if (current.isSet() and std.mem.eql(u8, current.label(), definition.id)) "* " else "  ",
                        definition.displayName(),
                    });
                }
                try body.writer.writeAll("\n\nSwitch with `rooie provider <name>` or edit ~/.rooie/settings.toml.");
            }
            try app.writeDomainNotice(.{
                .topic = "provider",
                .tone = .neutral,
                .body = body.written(),
            }, true);
            app.shell.render_requests.request(.footer);
        }
        pub fn openSetupHub(app: *App) !void {
            return runProviderCommand(app);
        }
        pub fn reject_provider_picker_if_busy(app: *App) !bool {
            if (!@import("../auth/auth_transition.zig").provider_work_busy(app.stream.active, app.worker.queuedPromptCount())) return false;
            try app.writeDomainNotice(.{
                .topic = "provider",
                .tone = .neutral,
                .body = provider_busy_message,
            }, true);
            app.shell.render_requests.request(.footer);
            return true;
        }
        pub fn writeStartupCredentialFailure(
            app: *App,
            provider: model_provider.ProviderId,
            load_failure: ?credentials.LoadFailure,
        ) !void {
            if (app.auth.view().active_source != null) return;
            const failure = load_failure orelse return;
            const body = try auth_runtime.preparationFailureText(app.alloc, provider, failure.err);
            defer app.alloc.free(body);
            try app.writeDomainNotice(.{
                .topic = "auth",
                .tone = .warning,
                .body = body,
            }, true);
        }
        pub fn startupCredentialPending(app: *const App) bool {
            if (comptime !@hasDecl(@TypeOf(app.auth), "startupCredentialPending")) return false;
            return app.auth.startupCredentialPending();
        }
        pub fn collectDeferredStartupInventory(app: *App) void {
            _ = app;
        }
        pub fn collectStartupCredentialFacts(app: *App) !void {
            _ = app;
        }
        pub fn collectSourceInventoryFacts(app: *App) !void {
            _ = app;
        }
        pub fn collectProviderPreparationFacts(app: *App) !void {
            _ = app;
        }
        pub fn collectSignInFacts(app: *App) !void {
            _ = app;
        }
        pub fn routeAuthPickerByte(app: *App, byte: u8) !bool {
            _ = app;
            _ = byte;
            return false;
        }
        pub fn routeAuthPickerEscapeAction(app: *App, action: anytype) bool {
            _ = app;
            _ = action;
            return false;
        }
        pub fn applyPickerChoice(app: *App, choice: auth_runtime.Choice) !void {
            switch (choice) {
                .provider => |provider| try switchProvider(app, provider),
                .source => |source| _ = try applySourceChoice(app, source),
                .action => {},
            }
        }
        pub fn applySourceChoice(app: *App, source: credentials.Source) !bool {
            if (source != .configured) return false;
            if (comptime !provider_runtime.supported(App)) return false;
            const available = try ensureCredentialForProvider(app, provider_runtime.provider(app));
            if (!available) {
                try app.writeDomainNotice(.{
                    .topic = "auth",
                    .tone = .warning,
                    .body = "That credential is no longer available. The current source is unchanged.",
                }, true);
                return false;
            }
            try app.writeDomainNotice(.{
                .topic = "auth",
                .tone = .neutral,
                .body = "Switched credential to configured provider.",
            }, true);
            return true;
        }
        pub fn selectCredentialSource(app: *App, source: credentials.Source) !bool {
            if (source != .configured) return false;
            if (comptime !provider_runtime.supported(App)) return false;
            return ensureCredentialForProvider(app, provider_runtime.provider(app));
        }
        pub fn switchProvider(app: *App, target: model_provider.ProviderId) !void {
            if (comptime !provider_runtime.supported(App)) {
                try app.writeDomainNotice(.{
                    .topic = "provider",
                    .tone = .warning,
                    .body = "Provider switching is unavailable in this host.",
                }, true);
                return;
            }
            if (try reject_provider_picker_if_busy(app)) return;
            var settings = config_runtime.loadMergedSettings(app.alloc, app.workspace_root) catch |err| {
                debug_trace.logf("provider", "settings load failed err={s}", .{@errorName(err)});
                try app.writeDomainNotice(.{
                    .topic = "provider",
                    .tone = .@"error",
                    .body = "Could not load the saved provider selection. The current provider is unchanged.",
                }, true);
                return;
            };
            defer settings.deinit(app.alloc);
            const bound = target.bind(settings.providers orelse .{}) catch {
                try app.writeDomainNotice(.{
                    .topic = "provider",
                    .tone = .@"error",
                    .body = "The target provider is not configured. The current provider is unchanged.",
                }, true);
                return;
            };
            const selection = config_runtime.selectProviderModel("", &settings, bound, null) catch {
                try app.writeDomainNotice(.{
                    .topic = "provider",
                    .tone = .@"error",
                    .body = "The target provider has no selected model. The current provider is unchanged.",
                }, true);
                return;
            };
            if (provider_runtime.provider(app).eql(bound) and std.mem.eql(u8, provider_runtime.model(app), selection.model)) {
                try app.writeDomainNotice(.{
                    .topic = "provider",
                    .tone = .neutral,
                    .body = "Already using this provider and model.",
                }, true);
                return;
            }
            const available = try ensureCredentialForProvider(app, bound);
            if (!available and !hostManagesAuth(app)) return;
            var owned_model = try app.alloc.dupe(u8, selection.model);
            defer app.alloc.free(owned_model);
            app.provider_selection.adoptOwned(bound, &owned_model);
            app.model_cache.resetForProviderChange();
            if (comptime @hasDecl(App, "startModelCacheWarmup")) app.startModelCacheWarmup();
            const body = try std.fmt.allocPrint(app.alloc, "Switched to {s} with {s}.", .{
                definitionDisplayName(settings.providers orelse .{}, bound),
                provider_runtime.model(app),
            });
            defer app.alloc.free(body);
            if (comptime @hasDecl(App, "persistRuntimePreferences")) {
                var persistence = app.persistRuntimePreferences(.{
                    .provider = bound,
                    .model = provider_runtime.model(app),
                });
                defer persistence.deinit(app.alloc);
                if (persistence.settings_error != null or persistence.session_error != null) {
                    try app.writeDomainNotice(.{
                        .topic = "provider",
                        .tone = .warning,
                        .body = "Provider switched for this run, but the selection could not be saved.",
                    }, true);
                } else {
                    try app.writeDomainNotice(.{ .topic = "provider", .tone = .neutral, .body = body }, true);
                }
            } else {
                var attempt = config_runtime.attemptUserPreferences(app.alloc, .{
                    .provider = bound,
                    .model_preference = .{ .provider = bound, .model = provider_runtime.model(app) },
                });
                defer attempt.deinit(app.alloc);
                switch (attempt) {
                    .outcome => try app.writeDomainNotice(.{ .topic = "provider", .tone = .neutral, .body = body }, true),
                    .failure => try app.writeDomainNotice(.{
                        .topic = "provider",
                        .tone = .warning,
                        .body = "Provider switched for this run, but the selection could not be saved.",
                    }, true),
                }
            }
            app.shell.render_requests.request(.footer);
        }
        fn definitionDisplayName(
            registry: @import("../config/configured_provider.zig").Registry,
            provider: model_provider.ProviderId,
        ) []const u8 {
            if (registry.get(provider.label())) |definition| return definition.displayName();
            return provider.label();
        }
        pub fn startPromptCredentialPrewarm(app: *App) void {
            _ = app;
        }
        pub fn collectPendingPromptCredential(app: *App) !PendingPromptCredentialReadiness {
            if (startupCredentialPending(app)) return .pending;
            if (!try admitPromptCredential(app)) return .rejected;
            return if (app.auth.gatewayCredential() != null or hostManagesAuth(app)) .current else .rejected;
        }
        pub fn retryPendingPromptCredential(app: *App) !PendingPromptCredentialReadiness {
            return collectPendingPromptCredential(app);
        }
    };
}
