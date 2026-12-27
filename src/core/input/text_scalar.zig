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

pub const Owner = enum {
    composer,
    question_freeform,
    approval_amendment,
};

pub const Scalar = struct {
    owner: Owner,
    bytes: [4]u8,
    len: usize,
    pub fn slice(self: *const Scalar) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const DropReason = enum {
    invalid_utf8,
    owner_changed,
};

pub const Drop = struct {
    reason: DropReason,
    owner: Owner,
    bytes: usize,
};

pub const Step = struct {
    scalar: ?Scalar = null,
    dropped: ?Drop = null,
};

pub const State = struct {
    owner: ?Owner = null,
    bytes: [4]u8 = .{ 0, 0, 0, 0 },
    len: usize = 0,
    expected_len: usize = 0,
};

pub const Transition = struct {
    next: State,
    step: Step,
};

pub const Pending = struct {
    owner: Owner,
    bytes: usize,
};

pub const ResetTransition = struct {
    next: State = .{},
    dropped: ?Pending = null,
};

pub fn hasPending(state: State) bool {
    return state.len > 0;
}

pub fn reset(state: State) ResetTransition {
    return .{
        .dropped = if (state.owner) |owner| .{
            .owner = owner,
            .bytes = state.len,
        } else null,
    };
}

pub fn advance(state: State, owner: Owner, byte: u8) Transition {
    if (state.owner != null and state.owner.? != owner) {
        const restarted = advance(.{}, owner, byte);
        var step = restarted.step;
        const restarted_drop_bytes = if (step.dropped) |drop| drop.bytes else 0;
        step.dropped = .{
            .reason = .owner_changed,
            .owner = state.owner.?,
            .bytes = state.len + restarted_drop_bytes,
        };
        return .{ .next = restarted.next, .step = step };
    }
    if (state.len == 0) {
        const expected_len = std.unicode.utf8ByteSequenceLength(byte) catch {
            return .{
                .next = .{},
                .step = .{ .dropped = .{
                    .reason = .invalid_utf8,
                    .owner = owner,
                    .bytes = 1,
                } },
            };
        };
        var bytes: [4]u8 = .{ 0, 0, 0, 0 };
        bytes[0] = byte;
        if (expected_len == 1) {
            return .{
                .next = .{},
                .step = .{ .scalar = .{ .owner = owner, .bytes = bytes, .len = 1 } },
            };
        }
        return .{
            .next = .{
                .owner = owner,
                .bytes = bytes,
                .len = 1,
                .expected_len = expected_len,
            },
            .step = .{},
        };
    }
    if (byte & 0xC0 != 0x80) {
        const restarted = advance(.{}, owner, byte);
        var step = restarted.step;
        const restarted_drop_bytes = if (step.dropped) |drop| drop.bytes else 0;
        step.dropped = .{
            .reason = .invalid_utf8,
            .owner = owner,
            .bytes = state.len + restarted_drop_bytes,
        };
        return .{ .next = restarted.next, .step = step };
    }
    var next = state;
    next.bytes[next.len] = byte;
    next.len += 1;
    if (next.len < next.expected_len) return .{ .next = next, .step = .{} };
    _ = std.unicode.utf8Decode(next.bytes[0..next.len]) catch {
        return .{
            .next = .{},
            .step = .{ .dropped = .{
                .reason = .invalid_utf8,
                .owner = owner,
                .bytes = next.len,
            } },
        };
    };
    return .{
        .next = .{},
        .step = .{ .scalar = .{ .owner = owner, .bytes = next.bytes, .len = next.len } },
    };
}
