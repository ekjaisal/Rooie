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
const contracts = @import("contracts.zig");

pub const RecordEvidence = enum {
    valid,
    missing,
    partial,
    corrupt,
    unsupported,
};

pub const HostEvidence = enum {
    present_same,
    present_foreign,
    absent,
};

pub const ProcessEvidence = enum {
    matched,
    missing,
    mismatched,
    unavailable,
};

pub const CheckpointEvidence = enum {
    valid_contiguous,
    missing,
    corrupt,
    unsupported,
    disconnected,
    retention_evicted,
    resize_uncheckpointed,
};

pub const Input = struct {
    record: RecordEvidence,
    lifecycle: contracts.Lifecycle,
    termination_present: bool,
    host: HostEvidence,
    process: ProcessEvidence,
    checkpoint: CheckpointEvidence,
};

pub const Disposition = enum {
    retain_live,
    retain_final,
    finalize_exited,
    mark_lost,
    isolate_corrupt,
    unavailable,
};

pub const Decision = struct {
    disposition: Disposition,
    lifecycle: contracts.Lifecycle,
    screen_unavailable: ?contracts.ScreenUnavailableReason,
};

pub fn reconcile(input: Input) Decision {
    if (input.record != .valid) {
        return .{
            .disposition = .isolate_corrupt,
            .lifecycle = .lost,
            .screen_unavailable = record_screen_reason(input.record),
        };
    }
    const screen_unavailable = checkpoint_reason(input.checkpoint);
    if (input.lifecycle == .exited or input.lifecycle == .lost or
        input.lifecycle == .closed)
    {
        return .{
            .disposition = .retain_final,
            .lifecycle = input.lifecycle,
            .screen_unavailable = screen_unavailable,
        };
    }
    if (input.termination_present) {
        return .{
            .disposition = .finalize_exited,
            .lifecycle = .exited,
            .screen_unavailable = screen_unavailable,
        };
    }
    if (input.host == .present_same and input.process == .matched) {
        return .{
            .disposition = .retain_live,
            .lifecycle = input.lifecycle,
            .screen_unavailable = screen_unavailable,
        };
    }
    if (input.host == .present_same and input.process == .unavailable) {
        return .{
            .disposition = .unavailable,
            .lifecycle = input.lifecycle,
            .screen_unavailable = screen_unavailable,
        };
    }
    return .{
        .disposition = .mark_lost,
        .lifecycle = .lost,
        .screen_unavailable = screen_unavailable,
    };
}

fn record_screen_reason(
    evidence: RecordEvidence,
) contracts.ScreenUnavailableReason {
    return switch (evidence) {
        .valid, .missing => .missing,
        .partial, .corrupt => .corrupt,
        .unsupported => .unsupported_schema,
    };
}

fn checkpoint_reason(
    evidence: CheckpointEvidence,
) ?contracts.ScreenUnavailableReason {
    return switch (evidence) {
        .valid_contiguous => null,
        .missing => .missing,
        .corrupt => .corrupt,
        .unsupported => .unsupported_schema,
        .disconnected => .raw_gap,
        .retention_evicted => .retention_evicted,
        .resize_uncheckpointed => .resize_uncheckpointed,
    };
}
