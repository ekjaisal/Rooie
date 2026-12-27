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
const io_mod = @import("../../core/shared/io.zig");
const shell_runtime = @import("../shell_runtime.zig");
const terminal_sequences = @import("terminal.zig");
const theme_protocol = @import("theme_protocol.zig");

pub const Detection = struct {
    light: bool,
    rgb: ?theme_protocol.Rgb,
};

pub const TerminalBackground = theme_protocol.Background;

pub fn explicitThemeOverride() ?bool {
    const override = io_mod.getenv("ROOIE_THEME") orelse return null;
    if (std.ascii.eqlIgnoreCase(override, "light")) return true;
    if (std.ascii.eqlIgnoreCase(override, "dark")) return false;
    return null;
}

pub fn explicitThemeName() ?[]const u8 {
    const override = io_mod.getenv("ROOIE_THEME") orelse return null;
    if (override.len == 0) return null;
    if (explicitThemeOverride() != null) return null;
    return override;
}

pub fn detectTheme(_: std.mem.Allocator, terminal_state: *const shell_runtime.TerminalState) Detection {
    if (explicitThemeOverride()) |light| return .{ .light = light, .rgb = null };
    if (queryTerminalBackground(terminal_state)) |info| {
        return .{ .light = info.light, .rgb = info.rgb };
    }
    const colorfgbg = io_mod.getenv("COLORFGBG");
    if (colorfgbg) |value| {
        if (theme_protocol.parseColorFgBgLight(value)) return .{ .light = true, .rgb = null };
    }
    return .{ .light = false, .rgb = null };
}

fn queryTerminalBackground(terminal_state: *const shell_runtime.TerminalState) ?TerminalBackground {
    var stdout_file = std.Io.File.stdout();
    stdout_file.writeStreamingAll(io_mod.getIo(), terminal_sequences.theme_background_query_with_fence) catch return null;
    var buf: [192]u8 = undefined;
    var len: usize = 0;
    const deadline_ms = io_mod.milliTimestamp() + 200;
    while (len < buf.len) {
        const now_ms = io_mod.milliTimestamp();
        if (now_ms >= deadline_ms) break;
        const remaining_ms: i32 = @intCast(deadline_ms - now_ms);
        const poll = terminal_state.pollInput(remaining_ms) catch return null;
        if (poll.closed() or !poll.readable) break;
        const n = terminal_state.read(buf[len .. len + 1]) catch return null;
        if (n == 0) break;
        len += n;
        switch (fencedBackgroundReply(buf[0..len])) {
            .pending => {},
            .done => |background| return background,
        }
    }
    return theme_protocol.parseOsc11Response(buf[0..len]);
}

const FencedReply = union(enum) {
    pending,
    done: ?TerminalBackground,
};

fn fencedBackgroundReply(bytes: []const u8) FencedReply {
    if (bytes.len == 0 or bytes[bytes.len - 1] != 'c') return .pending;
    const fence_start = theme_protocol.trailingPrimaryDeviceAttributes(bytes) orelse return .pending;
    return .{ .done = theme_protocol.parseOsc11Response(bytes[0..fence_start]) };
}
