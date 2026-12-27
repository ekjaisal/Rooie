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

pub const ConfigureError = std.mem.Allocator.Error || hooks.RegistrationError;

pub const Preferences = struct {
    turn_end: bool = false,
    attention_required: bool = false,
    max: bool = false,
};

pub const Cue = enum {
    success,
    @"error",
    bloom,
    press,
    click,
    release,
    toggle,
};

pub const Kind = enum {
    turn_end,
    attention_required,
};

pub const Notification = struct {
    kind: Kind,
    cue: Cue = .success,
};

pub const Provider = struct {
    configure: *const fn (*anyopaque) ConfigureError!void,
    set_preferences: *const fn (*anyopaque, Preferences) void,
    preferences: *const fn (*const anyopaque) Preferences,
    max_enabled: *const fn (*const anyopaque) bool,
    queue: *const fn (*anyopaque, Notification) void,
    presentation_finished: *const fn (*anyopaque) void,
    flush: *const fn (*anyopaque) void,
    play_cue: *const fn (*anyopaque, Cue) void,
    play_max_cue: *const fn (*anyopaque, Cue) void,
    dispatch_attention_required: *const fn (*anyopaque, u64, hooks.AttentionKind) void,
};
