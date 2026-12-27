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
const prompt_history_store = @import("../session/prompt_history_store.zig");

pub fn HistoryRuntime(comptime App: type) type {
    return struct {
        pub fn installPromptHistory(
            app: *App,
            entries: []const prompt_history_store.LoadedPromptHistoryEntry,
        ) !void {
            var texts: std.ArrayList([]const u8) = .empty;
            defer texts.deinit(app.alloc);
            try texts.ensureTotalCapacity(app.alloc, entries.len);
            for (entries) |entry| texts.appendAssumeCapacity(entry.text);
            try app.input_runtime.composer_history.installTextEntries(
                app.alloc,
                texts.items,
            );
        }
        pub fn loadAndInstallPromptHistory(app: *App) !void {
            const entries = try app.prompt_history.loadRecent(
                app.alloc,
                app.workspace_root,
                100,
            );
            defer prompt_history_store.freeLoadedEntries(app.alloc, entries);
            try installPromptHistory(app, entries);
        }
    };
}
