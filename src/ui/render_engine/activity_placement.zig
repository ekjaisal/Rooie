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
const activity_runtime = @import("../../core/output/activity_runtime.zig");
const activity_overlay = @import("activity_overlay.zig");
const frame_layout = @import("frame_layout.zig");

pub fn resolve(
    projection: activity_runtime.ActivityProjection,
    activity: frame_layout.ActivityState,
    layout: frame_layout.FrameLayout,
) activity_overlay.ActivityPlacement {
    return switch (projection) {
        .none => .none,
        .tool_slot => |slot| if (slot.active)
            resolveToolSlot(slot, activity, layout)
        else
            .none,
        .turn_thinking => resolveTransient(activity, layout),
    };
}

fn resolveToolSlot(
    slot: activity_runtime.ActivityProjection.ToolSlot,
    activity: frame_layout.ActivityState,
    layout: frame_layout.FrameLayout,
) activity_overlay.ActivityPlacement {
    const placement = resolveTransient(activity, layout);
    if (slot.thinking_label == null) return placement;
    return switch (placement) {
        .transient_row => |transient| if (layout.tool_activity_row) |tool_row|
            .{ .transient_row = .{
                .row = transient.row,
                .row_count = transient.row_count,
                .gap_above_rows = transient.gap_above_rows,
                .footer_clearance_rows = transient.footer_clearance_rows,
                .tool_row = tool_row,
            } }
        else
            placement,
        .none, .overlay_entry => placement,
    };
}

fn resolveTransient(
    activity: frame_layout.ActivityState,
    layout: frame_layout.FrameLayout,
) activity_overlay.ActivityPlacement {
    return switch (activity) {
        .thinking => |thinking| if (layout.activity_row) |row|
            .{ .transient_row = .{
                .row = row,
                .row_count = @max(layout.activity_rows, 1),
                .gap_above_rows = thinking.gap_above_activity,
                .footer_clearance_rows = thinking.footer_gap_after_activity,
            } }
        else
            .none,
        .overlay_entry => |row| if (layout.transcript_area.containsRow(row))
            .{ .overlay_entry = row }
        else
            .none,
        .none => .none,
    };
}

fn testLayout() frame_layout.FrameLayout {
    return frame_layout.solve(.{
        .terminal = .{
            .rows = 12,
            .cols = 80,
            .content_bottom = 8,
            .divider_top_row = 9,
            .input_row = 10,
            .divider_bottom_row = 11,
            .hint_row = 12,
        },
        .owned_top = 1,
        .footer = .{ .natural_rows = 4, .min_rows = 1, .max_rows = 4 },
        .transcript = .{ .natural_visual_rows = 5 },
        .activity = .{ .thinking = .{ .gap_above_activity = 1 } },
    });
}
