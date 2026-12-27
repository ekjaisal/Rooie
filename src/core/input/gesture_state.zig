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

pub const ctrl_c_exit_window_ms: i64 = 3000;
pub const escape_clear_window_ms: i64 = 500;
pub const escape_interrupt_window_ms: i64 = 1000;

pub const State = struct {
    ctrl_c_exit_armed_ms: ?i64 = null,
    escape_clear_armed_ms: ?i64 = null,
    escape_interrupt_armed_ms: ?i64 = null,
    pub fn ctrlCExitArmed(self: State) bool {
        return self.ctrl_c_exit_armed_ms != null;
    }
    pub fn ctrlCExitArmedAt(self: State) ?i64 {
        return self.ctrl_c_exit_armed_ms;
    }
    pub fn escapeClearArmed(self: State) bool {
        return self.escape_clear_armed_ms != null;
    }
    pub fn escapeClearArmedAt(self: State) ?i64 {
        return self.escape_clear_armed_ms;
    }
    pub fn escapeInterruptArmed(self: State) bool {
        return self.escape_interrupt_armed_ms != null;
    }
    pub fn escapeInterruptArmedAt(self: State) ?i64 {
        return self.escape_interrupt_armed_ms;
    }
};

pub const PressResult = enum {
    armed,
    activated,
};

pub const PressTransition = struct {
    next: State,
    result: PressResult,
};

pub const ClearTransition = struct {
    next: State,
    cleared: bool,
};

pub const ResetTransition = struct {
    next: State,
    cleared_ctrl_c_exit: bool,
    cleared_escape_clear: bool,
    cleared_escape_interrupt: bool,
    pub fn clearedAny(self: ResetTransition) bool {
        return self.cleared_ctrl_c_exit or
            self.cleared_escape_clear or
            self.cleared_escape_interrupt;
    }
};

pub fn pressCtrlCExit(current: State, now_ms: i64) PressTransition {
    if (current.ctrl_c_exit_armed_ms) |armed_ms| {
        if (now_ms - armed_ms < ctrl_c_exit_window_ms) {
            return .{ .next = current, .result = .activated };
        }
    }
    var next = current;
    next.ctrl_c_exit_armed_ms = now_ms;
    return .{ .next = next, .result = .armed };
}

pub fn pressEscapeClear(current: State, now_ms: i64) PressTransition {
    if (current.escape_clear_armed_ms) |armed_ms| {
        if (now_ms - armed_ms <= escape_clear_window_ms) {
            var next = current;
            next.escape_clear_armed_ms = null;
            return .{ .next = next, .result = .activated };
        }
    }
    var next = current;
    next.escape_clear_armed_ms = now_ms;
    return .{ .next = next, .result = .armed };
}

pub fn pressEscapeInterrupt(current: State, now_ms: i64) PressTransition {
    if (current.escape_interrupt_armed_ms) |armed_ms| {
        if (now_ms - armed_ms <= escape_interrupt_window_ms) {
            var next = current;
            next.escape_interrupt_armed_ms = null;
            return .{ .next = next, .result = .activated };
        }
    }
    var next = current;
    next.escape_interrupt_armed_ms = now_ms;
    return .{ .next = next, .result = .armed };
}

pub fn disarmCtrlCExit(current: State) ClearTransition {
    var next = current;
    next.ctrl_c_exit_armed_ms = null;
    return .{ .next = next, .cleared = current.ctrl_c_exit_armed_ms != null };
}

pub fn disarmEscapeClear(current: State) ClearTransition {
    var next = current;
    next.escape_clear_armed_ms = null;
    return .{ .next = next, .cleared = current.escape_clear_armed_ms != null };
}

pub fn disarmEscapeInterrupt(current: State) ClearTransition {
    var next = current;
    next.escape_interrupt_armed_ms = null;
    return .{ .next = next, .cleared = current.escape_interrupt_armed_ms != null };
}

pub fn expireCtrlCExit(current: State, now_ms: i64) ClearTransition {
    const armed_ms = current.ctrl_c_exit_armed_ms orelse return .{
        .next = current,
        .cleared = false,
    };
    if (now_ms - armed_ms < ctrl_c_exit_window_ms) {
        return .{ .next = current, .cleared = false };
    }
    return disarmCtrlCExit(current);
}

pub fn expireEscapeClear(current: State, now_ms: i64) ClearTransition {
    const armed_ms = current.escape_clear_armed_ms orelse return .{
        .next = current,
        .cleared = false,
    };
    if (now_ms - armed_ms <= escape_clear_window_ms) {
        return .{ .next = current, .cleared = false };
    }
    return disarmEscapeClear(current);
}

pub fn expireEscapeInterrupt(current: State, now_ms: i64) ClearTransition {
    const armed_ms = current.escape_interrupt_armed_ms orelse return .{
        .next = current,
        .cleared = false,
    };
    if (now_ms - armed_ms <= escape_interrupt_window_ms) {
        return .{ .next = current, .cleared = false };
    }
    return disarmEscapeInterrupt(current);
}

pub fn reset(current: State) ResetTransition {
    return .{
        .next = .{},
        .cleared_ctrl_c_exit = current.ctrl_c_exit_armed_ms != null,
        .cleared_escape_clear = current.escape_clear_armed_ms != null,
        .cleared_escape_interrupt = current.escape_interrupt_armed_ms != null,
    };
}
