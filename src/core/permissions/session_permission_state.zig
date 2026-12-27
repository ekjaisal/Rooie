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

const Allocator = std.mem.Allocator;

pub const schema_version: u8 = 2;
pub const max_rules: usize = 1024;
pub const max_identity_bytes: usize = 4096;
pub const max_display_identity_bytes: usize = 4096;

pub const RuleId = struct {
    value: u64,
};

pub const RuleKey = struct {
    pub const Kind = enum {
        command,
        file_mutation,
        structured_tool,
    };
    kind: Kind,
    digest: [std.crypto.hash.sha2.Sha256.digest_length]u8,
    canonical: []const u8,
    pub fn init(kind: Kind, canonical: []const u8) !RuleKey {
        if (canonical.len == 0 or canonical.len > max_identity_bytes) {
            return error.InvalidPermissionIdentity;
        }
        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(canonical, &digest, .{});
        return .{
            .kind = kind,
            .digest = digest,
            .canonical = canonical,
        };
    }
    pub fn eql(a: RuleKey, b: RuleKey) bool {
        return a.kind == b.kind and
            std.mem.eql(u8, &a.digest, &b.digest) and
            std.mem.eql(u8, a.canonical, b.canonical);
    }
};

pub const Decision = enum {
    allow,
    deny,
};

pub const StateDecision = enum {
    allow,
    deny,
    unresolved,
};

pub const Rule = struct {
    id: RuleId,
    key: RuleKey,
    display_identity: []u8,
    decision: Decision,
    generation: u64,
    fn deinit(self: *Rule, alloc: Allocator) void {
        alloc.free(@constCast(self.key.canonical));
        alloc.free(self.display_identity);
        self.* = undefined;
    }
};

pub const State = struct {
    version: u8 = schema_version,
    next_generation: u64 = 1,
    rules: std.ArrayList(Rule) = .empty,
    pub fn deinit(self: *State, alloc: Allocator) void {
        for (self.rules.items) |*rule| rule.deinit(alloc);
        self.rules.deinit(alloc);
        self.* = .{};
    }
};

pub fn validate(state: State) !void {
    if (state.version != schema_version or
        state.next_generation == 0 or
        state.rules.items.len > max_rules)
    {
        return error.InvalidPermissionState;
    }
    for (state.rules.items, 0..) |rule, index| {
        if (rule.id.value == 0 or
            rule.generation == 0 or
            rule.id.value > rule.generation or
            rule.id.value >= state.next_generation or
            rule.generation >= state.next_generation or
            rule.key.canonical.len == 0 or
            rule.key.canonical.len > max_identity_bytes or
            rule.display_identity.len == 0 or
            rule.display_identity.len > max_display_identity_bytes)
        {
            return error.InvalidPermissionState;
        }
        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(rule.key.canonical, &digest, .{});
        if (!std.mem.eql(u8, &digest, &rule.key.digest)) {
            return error.InvalidPermissionState;
        }
        for (state.rules.items[0..index]) |prior| {
            if (prior.id.value == rule.id.value or RuleKey.eql(prior.key, rule.key)) {
                return error.InvalidPermissionState;
            }
        }
    }
}

fn writeIdentityField(writer: *std.Io.Writer, value: []const u8) !void {
    const value_len = std.math.cast(u64, value.len) orelse
        return error.InvalidPermissionIdentity;
    var length: [@sizeOf(u64)]u8 = undefined;
    std.mem.writeInt(u64, &length, value_len, .big);
    try writer.writeAll(&length);
    try writer.writeAll(value);
}

pub fn commandKeyV2(
    alloc: Allocator,
    command: []const u8,
    cwd: []const u8,
    background: []const u8,
    target_os: []const u8,
) !RuleKey {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    try writeIdentityField(&out.writer, "rooie-permission-state-v2");
    try writeIdentityField(&out.writer, command);
    try writeIdentityField(&out.writer, cwd);
    try writeIdentityField(&out.writer, background);
    try writeIdentityField(&out.writer, target_os);
    const canonical = try out.toOwnedSlice();
    errdefer alloc.free(canonical);
    return RuleKey.init(.command, canonical);
}

pub const SetEvent = struct {
    key: RuleKey,
    display_identity: []const u8,
    decision: Decision,
    expected_generation: ?u64,
};

pub const RevokeEvent = struct {
    id: RuleId,
    expected_generation: u64,
};

pub const ConfirmedRuleEvent = union(enum) {
    set: SetEvent,
    revoke: RevokeEvent,
};

pub const OwnedConfirmedRuleEvent = struct {
    event: ConfirmedRuleEvent,
    pub fn dupe(
        alloc: Allocator,
        event: ConfirmedRuleEvent,
    ) !OwnedConfirmedRuleEvent {
        return .{ .event = switch (event) {
            .revoke => |revoke| .{ .revoke = revoke },
            .set => |set| blk: {
                const canonical = try alloc.dupe(u8, set.key.canonical);
                errdefer alloc.free(canonical);
                const display_identity = try alloc.dupe(u8, set.display_identity);
                break :blk .{ .set = .{
                    .key = .{
                        .kind = set.key.kind,
                        .digest = set.key.digest,
                        .canonical = canonical,
                    },
                    .display_identity = display_identity,
                    .decision = set.decision,
                    .expected_generation = set.expected_generation,
                } };
            },
        } };
    }
    pub fn deinit(self: *OwnedConfirmedRuleEvent, alloc: Allocator) void {
        switch (self.event) {
            .revoke => {},
            .set => |set| {
                alloc.free(@constCast(set.key.canonical));
                alloc.free(@constCast(set.display_identity));
            },
        }
        self.* = undefined;
    }
};

pub const ApplyResult = union(enum) {
    applied: State,
    stale,
    full,
    invalid,
    pub fn takeApplied(self: *ApplyResult) ?State {
        return switch (self.*) {
            .applied => |state| blk: {
                self.* = .invalid;
                break :blk state;
            },
            else => null,
        };
    }
};

pub const ApplyStatus = enum {
    applied,
    stale,
    full,
    invalid,
};

pub fn apply(
    alloc: Allocator,
    state: State,
    event: ConfirmedRuleEvent,
) !ApplyResult {
    validate(state) catch return .invalid;
    return switch (event) {
        .set => |set| applySet(alloc, state, set),
        .revoke => |revoke| applyRevoke(alloc, state, revoke),
    };
}

fn applySet(alloc: Allocator, state: State, event: SetEvent) !ApplyResult {
    if (state.version != schema_version or
        state.next_generation == 0 or
        event.display_identity.len == 0 or
        event.display_identity.len > max_display_identity_bytes or
        event.key.canonical.len == 0 or
        event.key.canonical.len > max_identity_bytes)
    {
        return .invalid;
    }
    const next_generation = std.math.add(u64, state.next_generation, 1) catch
        return .invalid;
    if (keyIndex(state, event.key)) |index| {
        if (event.expected_generation != state.rules.items[index].generation) {
            return .stale;
        }
        const display_identity = try alloc.dupe(u8, event.display_identity);
        errdefer alloc.free(display_identity);
        var next = try cloneState(alloc, state);
        errdefer next.deinit(alloc);
        alloc.free(next.rules.items[index].display_identity);
        next.rules.items[index].display_identity = display_identity;
        next.rules.items[index].decision = event.decision;
        next.rules.items[index].generation = state.next_generation;
        next.next_generation = next_generation;
        return .{ .applied = next };
    }
    if (event.expected_generation != null) return .stale;
    if (state.rules.items.len >= max_rules) return .full;
    var next = try cloneState(alloc, state);
    errdefer next.deinit(alloc);
    const canonical = try alloc.dupe(u8, event.key.canonical);
    errdefer alloc.free(canonical);
    const display_identity = try alloc.dupe(u8, event.display_identity);
    errdefer alloc.free(display_identity);
    try next.rules.append(alloc, .{
        .id = .{ .value = state.next_generation },
        .key = .{
            .kind = event.key.kind,
            .digest = event.key.digest,
            .canonical = canonical,
        },
        .display_identity = display_identity,
        .decision = event.decision,
        .generation = state.next_generation,
    });
    next.next_generation = next_generation;
    return .{ .applied = next };
}

fn cloneState(alloc: Allocator, state: State) !State {
    var copy: State = .{
        .version = state.version,
        .next_generation = state.next_generation,
    };
    errdefer copy.deinit(alloc);
    try copy.rules.ensureTotalCapacity(alloc, state.rules.items.len);
    for (state.rules.items) |rule| {
        try appendRuleCopy(alloc, &copy, rule);
    }
    return copy;
}

pub fn dupe(alloc: Allocator, state: State) !State {
    try validate(state);
    return cloneState(alloc, state);
}

fn appendRuleCopy(alloc: Allocator, state: *State, rule: Rule) !void {
    const canonical = try alloc.dupe(u8, rule.key.canonical);
    errdefer alloc.free(canonical);
    const display_identity = try alloc.dupe(u8, rule.display_identity);
    errdefer alloc.free(display_identity);
    try state.rules.append(alloc, .{
        .id = rule.id,
        .key = .{
            .kind = rule.key.kind,
            .digest = rule.key.digest,
            .canonical = canonical,
        },
        .display_identity = display_identity,
        .decision = rule.decision,
        .generation = rule.generation,
    });
}

fn applyRevoke(
    alloc: Allocator,
    state: State,
    event: RevokeEvent,
) !ApplyResult {
    const index = idIndex(state, event.id) orelse return .stale;
    if (state.rules.items[index].generation != event.expected_generation) {
        return .stale;
    }
    const next_generation = std.math.add(u64, state.next_generation, 1) catch
        return .invalid;
    var next = try cloneState(alloc, state);
    errdefer next.deinit(alloc);
    var removed = next.rules.orderedRemove(index);
    removed.deinit(alloc);
    next.next_generation = next_generation;
    return .{ .applied = next };
}

fn keyIndex(state: State, key: RuleKey) ?usize {
    for (state.rules.items, 0..) |rule, index| {
        if (RuleKey.eql(rule.key, key)) return index;
    }
    return null;
}

fn idIndex(state: State, id: RuleId) ?usize {
    for (state.rules.items, 0..) |rule, index| {
        if (rule.id.value == id.value) return index;
    }
    return null;
}

pub fn ruleForId(state: State, id: RuleId) ?*const Rule {
    for (state.rules.items) |*rule| {
        if (rule.id.value == id.value) return rule;
    }
    return null;
}

pub fn ruleForKey(state: State, key: RuleKey) ?*const Rule {
    const index = keyIndex(state, key) orelse return null;
    return &state.rules.items[index];
}

pub fn decide(state: State, key: RuleKey) StateDecision {
    const index = keyIndex(state, key) orelse return .unresolved;
    return switch (state.rules.items[index].decision) {
        .allow => .allow,
        .deny => .deny,
    };
}

pub fn projectForChild(
    alloc: Allocator,
    state: State,
    delegated_allow_keys: []const RuleKey,
) !State {
    var projected: State = .{
        .version = state.version,
        .next_generation = state.next_generation,
    };
    errdefer projected.deinit(alloc);
    try projected.rules.ensureTotalCapacity(alloc, state.rules.items.len);
    for (state.rules.items) |rule| {
        if (rule.decision == .allow and
            !containsKey(delegated_allow_keys, rule.key))
        {
            continue;
        }
        try appendRuleCopy(alloc, &projected, rule);
    }
    return projected;
}

fn containsKey(keys: []const RuleKey, candidate: RuleKey) bool {
    for (keys) |key| {
        if (RuleKey.eql(key, candidate)) return true;
    }
    return false;
}

fn fixtureIdentity(
    alloc: Allocator,
    fields: []const []const u8,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    for (fields) |field| {
        var length: [@sizeOf(u64)]u8 = undefined;
        std.mem.writeInt(u64, &length, @intCast(field.len), .big);
        try out.writer.writeAll(&length);
        try out.writer.writeAll(field);
    }
    return out.toOwnedSlice();
}

fn appendFixtureRule(
    alloc: Allocator,
    state: *State,
    id: u64,
    generation: u64,
    kind: RuleKey.Kind,
    canonical: []u8,
    display_identity: []const u8,
    decision: Decision,
) !void {
    errdefer alloc.free(canonical);
    try state.rules.append(alloc, .{
        .id = .{ .value = id },
        .key = try RuleKey.init(kind, canonical),
        .display_identity = try alloc.dupe(u8, display_identity),
        .decision = decision,
        .generation = generation,
    });
}
