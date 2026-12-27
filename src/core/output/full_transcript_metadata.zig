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

pub const Kind = enum {
    prompt,
    response,
    tool,
    task,
    issue,
    notice,
    error_notice,
    usage,
    pub fn label(self: Kind) []const u8 {
        return switch (self) {
            .prompt => "Prompt",
            .response => "Response",
            .tool => "Tool",
            .task => "Task",
            .issue => "Issue",
            .notice => "Notice",
            .error_notice => "Error",
            .usage => "Usage",
        };
    }
};

pub fn formatHeader(
    buf: []u8,
    timestamp_ms: i64,
    kind: Kind,
) ?[]const u8 {
    const max_supported_timestamp_ms: i64 = 253_402_300_799_999;
    if (timestamp_ms <= 0 or timestamp_ms > max_supported_timestamp_ms) {
        return null;
    }
    const epoch_seconds: std.time.epoch.EpochSeconds = .{
        .secs = @intCast(@divTrunc(timestamp_ms, std.time.ms_per_s)),
    };
    const milliseconds: u16 = @intCast(@mod(
        timestamp_ms,
        std.time.ms_per_s,
    ));
    const day = epoch_seconds.getDaySeconds();
    const year_day = epoch_seconds.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    return std.fmt.bufPrint(
        buf,
        "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}.{d:0>3} UTC · {s}",
        .{
            year_day.year,
            @intFromEnum(month_day.month),
            month_day.day_index + 1,
            day.getHoursIntoDay(),
            day.getMinutesIntoHour(),
            day.getSecondsIntoMinute(),
            milliseconds,
            kind.label(),
        },
    ) catch null;
}
