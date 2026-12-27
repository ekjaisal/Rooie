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
const hooks = @import("../hooks/hooks.zig");
const notification_contract = @import("../notifications/notification_contract.zig");

pub const Preferences = notification_contract.Preferences;
pub const Notification = notification_contract.Notification;
const Kind = notification_contract.Kind;
const Cue = notification_contract.Cue;
const Provider = notification_contract.Provider;

pub fn Runtime(
    comptime App: type,
    comptime provider: Provider,
) type {
    return struct {
        pub fn configure(app: *App) notification_contract.ConfigureError!void {
            try provider.configure(app);
        }
        pub fn setPreferences(app: *App, next: Preferences) void {
            provider.set_preferences(app, next);
        }
        pub fn preferences(app: *const App) Preferences {
            return provider.preferences(app);
        }
        pub fn maxEnabled(app: *const App) bool {
            return provider.max_enabled(app);
        }
        pub fn queue(app: *App, notification: Notification) void {
            provider.queue(app, notification);
        }
        pub fn presentationFinished(app: *App) void {
            provider.presentation_finished(app);
        }
        pub fn flush(app: *App) void {
            provider.flush(app);
        }
        pub fn playCue(app: *App, cue: Cue) void {
            provider.play_cue(app, cue);
        }
        pub fn playMaxCue(app: *App, cue: Cue) void {
            provider.play_max_cue(app, cue);
        }
        pub fn dispatchAttentionRequired(
            app: *App,
            turn_id: u64,
            kind: hooks.AttentionKind,
        ) void {
            provider.dispatch_attention_required(app, turn_id, kind);
        }
    };
}
