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
const auth_runtime = @import("../auth/auth_runtime.zig");
const credentials = @import("../auth/credentials.zig");
const configured_provider = @import("../config/configured_provider.zig");
const model_provider = @import("../config/model_provider.zig");
const picker_state = @import("../input/picker_state.zig");
const list_window = @import("../shared/list_window.zig");
const app_auth_runtime = @import("app_auth_runtime.zig");
const provider_runtime = @import("provider_runtime.zig");

const ProviderPickerStage = picker_state.ProviderPickerStage;
const max_options = 128;

pub const ColumnBuffer = struct {
    labels: [max_options][]const u8 = undefined,
    annotations: [max_options][]const u8 = undefined,
    count: usize = 0,
};

pub fn supported(comptime App: type) bool {
    return @hasField(App, "input_runtime") and
        @hasField(App, "auth") and
        provider_runtime.supported(App);
}

fn providerDefinitions(comptime App: type, app: *const App) []const configured_provider.Definition {
    if (comptime @hasField(App, "provider_selection")) {
        return app.provider_selection.definitions.definitions;
    }
    return &.{};
}

pub fn Runtime(comptime App: type) type {
    return struct {
        pub fn columnOptions(
            app: *App,
            query: picker_state.ProviderPickerQuery,
            column: *ColumnBuffer,
        ) usize {
            column.count = 0;
            if (comptime !supported(App)) return 0;
            switch (query.stage) {
                .provider => {},
                .method, .key_source, .api_key => return 0,
            }
            const active_provider = provider_runtime.provider(app);
            var count: usize = 0;
            for (providerDefinitions(App, app)) |definition| {
                if (count >= max_options) break;
                column.labels[count] = definition.id;
                column.annotations[count] = if (active_provider.isSet() and
                    std.mem.eql(u8, active_provider.label(), definition.id)) "current" else definition.displayName();
                count += 1;
            }
            column.count = picker_state.filterAnnotatedLabels(
                query.query,
                &column.labels,
                &column.annotations,
                count,
            );
            return column.count;
        }
        pub fn hasQuery(app: *App) bool {
            if (comptime !supported(App)) return false;
            return app.input_runtime.picker.activeProviderPickerQuery(&app.input_runtime.edit_state) != null;
        }
        pub fn navigate(app: *App, delta: i32) void {
            if (comptime !supported(App)) return;
            if (!hasQuery(app)) return;
            const query = app.input_runtime.picker.activeProviderPickerQuery(&app.input_runtime.edit_state) orelse return;
            if (query.stage != .provider) return;
            var column: ColumnBuffer = .{};
            const count = columnOptions(app, query, &column);
            const picker = &app.input_runtime.picker;
            list_window.advanceSelection(&picker.provider_column_index, &picker.provider_column_window_start, count, delta);
        }
        pub fn autocomplete(app: *App) !void {
            if (comptime !supported(App)) return;
            if (!hasQuery(app)) return;
            const query = app.input_runtime.picker.activeProviderPickerQuery(&app.input_runtime.edit_state) orelse return;
            if (query.stage != .provider) return;
            var column: ColumnBuffer = .{};
            const count = columnOptions(app, query, &column);
            if (count == 0) return;
            const selected = exactLabel(app, query.query, &column) orelse blk: {
                const index = app.input_runtime.picker.provider_column_index % count;
                break :blk column.labels[index];
            };
            try setComposerText(app, "{s}{s}", .{ query.prefix, selected });
            app.shell.render_requests.request(.footer);
        }
        pub fn advanceOnSpace(app: *App) !bool {
            _ = app;
            return false;
        }
        pub fn submit(app: *App) !bool {
            if (comptime !supported(App)) return false;
            if (!hasQuery(app)) return false;
            const query = app.input_runtime.picker.activeProviderPickerQuery(&app.input_runtime.edit_state) orelse return false;
            if (query.stage != .provider) return false;
            var column: ColumnBuffer = .{};
            const count = columnOptions(app, query, &column);
            if (count == 0) return false;
            const selected = exactLabel(app, query.query, &column) orelse blk: {
                const index = app.input_runtime.picker.provider_column_index % count;
                break :blk column.labels[index];
            };
            const provider = model_provider.parse(selected) orelse return false;
            try commit(app, .{ .provider = provider });
            return true;
        }
        pub fn stepBack(app: *App) !bool {
            _ = app;
            return false;
        }
        pub fn abandon(app: *App) void {
            if (comptime !supported(App)) return;
            app.input_runtime.picker.clearProviderPickerFlow();
        }
        pub fn closeKeyColumn(_: *App) void {}
        fn commit(app: *App, choice: auth_runtime.Choice) !void {
            app.input_runtime.picker.clearProviderPickerFlow();
            app.input_runtime.inputResetState().clearCurrent(app.alloc);
            const provider = switch (choice) {
                .provider => |value| value,
                else => return,
            };
            try app_auth_runtime.Runtime(App).switchProvider(app, provider);
            app.shell.render_requests.request(.footer);
        }
        fn exactLabel(app: *App, raw_query: []const u8, column: *const ColumnBuffer) ?[]const u8 {
            const query = std.mem.trim(u8, raw_query, " \t");
            if (query.len == 0) return null;
            for (column.labels[0..column.count], 0..) |candidate, index| {
                if (std.ascii.eqlIgnoreCase(candidate, query)) {
                    app.input_runtime.picker.provider_column_index = index;
                    return candidate;
                }
            }
            return null;
        }
        fn setComposerText(app: *App, comptime fmt: []const u8, args: anytype) !void {
            const text = try std.fmt.allocPrint(app.alloc, fmt, args);
            defer app.alloc.free(text);
            try app.input_runtime.textReplacementState().replace(app.alloc, text);
        }
    };
}
