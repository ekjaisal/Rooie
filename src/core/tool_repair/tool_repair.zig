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
const json_depth = @import("../shared/json_depth.zig");
const json_number = @import("../mcp/json_number.zig");
const text_utils = @import("../shared/text_utils.zig");

const Allocator = std.mem.Allocator;

pub const max_argument_bytes: usize = 1024 * 1024;
pub const max_argument_depth: usize = 64;

pub const Expected = enum {
    string,
    integer,
    number,
    boolean,
    object,
    array,
    string_array,
    path,
};

pub const Field = struct {
    name: []const u8,
    expected: Expected,
    required: bool = false,
};

pub const Contract = struct {
    fields: []const Field,
    closed: bool = false,

    fn field(self: Contract, name: []const u8) ?Field {
        for (self.fields) |candidate| {
            if (std.mem.eql(u8, candidate.name, name)) return candidate;
        }
        return null;
    }
};

pub const Problem = struct {
    field: []const u8,
    expected: ?Expected,
    required: bool = false,
};

pub const Kind = enum {
    null_for_optional,
    text_as_type,
    empty_object_for_array,
    bare_string_for_array,
    markdown_autolink_path,
    tool_rule,
};

pub const Applied = struct {
    field: []const u8,
    kind: Kind,
};

pub const ToolRules = struct {
    context: ?*const anyopaque = null,
    accepts_fn: ?*const fn (context: ?*const anyopaque, scratch: Allocator, arguments_json: []const u8) Allocator.Error!bool = null,
    problems_fn: ?*const fn (context: ?*const anyopaque, arena: Allocator, object: std.json.ObjectMap, problems: *std.ArrayList(Problem)) Allocator.Error!void = null,
    repair_fn: ?*const fn (context: ?*const anyopaque, arena: Allocator, object: *std.json.ObjectMap) Allocator.Error!?[]const u8 = null,
};

pub const Repaired = struct {
    arguments_json: []const u8,
    applied: []const Applied,
};

pub const Outcome = union(enum) {
    valid,
    repaired: Repaired,
    invalid,
};

pub fn validateThenRepair(
    arena: Allocator,
    contract: Contract,
    rules: ToolRules,
    arguments_json: []const u8,
) Allocator.Error!Outcome {
    if (arguments_json.len > max_argument_bytes) return .invalid;
    if (json_depth.exceedsDepth(arguments_json, max_argument_depth)) return .invalid;
    var value = std.json.parseFromSliceLeaky(std.json.Value, arena, arguments_json, .{
        .parse_numbers = false,
        .allocate = .alloc_always,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .invalid,
    };
    if (value != .object) return .invalid;
    if (try accepts(arena, contract, rules, arguments_json, value.object)) return .valid;

    var applied: std.ArrayList(Applied) = .empty;
    for (0..max_repair_rounds) |_| {
        const before = applied.items.len;
        var problems: std.ArrayList(Problem) = .empty;
        try findProblems(arena, contract, rules, value.object, &problems);
        for (problems.items) |problem| {
            const kind = try repairAt(arena, &value.object, problem) orelse continue;
            try applied.append(arena, .{ .field = problem.field, .kind = kind });
        }
        if (rules.repair_fn) |repair| {
            if (try repair(rules.context, arena, &value.object)) |name| {
                try applied.append(arena, .{ .field = name, .kind = .tool_rule });
            }
        }
        if (applied.items.len == before) return .invalid;

        var out: std.Io.Writer.Allocating = .init(arena);
        text_utils.writeJsonCompact(value, &out.writer) catch return error.OutOfMemory;
        const repaired_json = out.written();
        if (try accepts(arena, contract, rules, repaired_json, value.object)) {
            return .{ .repaired = .{ .arguments_json = repaired_json, .applied = applied.items } };
        }
    }
    return .invalid;
}

const max_repair_rounds = 2;

fn accepts(
    arena: Allocator,
    contract: Contract,
    rules: ToolRules,
    arguments_json: []const u8,
    object: std.json.ObjectMap,
) Allocator.Error!bool {
    if (!pathsHold(contract, object)) return false;
    if (rules.accepts_fn) |check| return check(rules.context, arena, arguments_json);
    var problems: std.ArrayList(Problem) = .empty;
    try findProblems(arena, contract, rules, object, &problems);
    return problems.items.len == 0;
}

fn pathsHold(contract: Contract, object: std.json.ObjectMap) bool {
    for (contract.fields) |field| {
        if (field.expected != .path) continue;
        const value = object.get(field.name) orelse continue;
        if (value == .string and !holds(value, .path)) return false;
    }
    return true;
}

fn findProblems(
    arena: Allocator,
    contract: Contract,
    rules: ToolRules,
    object: std.json.ObjectMap,
    problems: *std.ArrayList(Problem),
) Allocator.Error!void {
    var entries = object.iterator();
    while (entries.next()) |entry| {
        const name = entry.key_ptr.*;
        const field = contract.field(name) orelse {
            if (contract.closed) try problems.append(arena, .{ .field = name, .expected = null });
            continue;
        };
        if (!holds(entry.value_ptr.*, field.expected)) {
            try problems.append(arena, .{ .field = name, .expected = field.expected, .required = field.required });
        }
    }
    for (contract.fields) |field| {
        if (field.required and !object.contains(field.name)) {
            try problems.append(arena, .{ .field = field.name, .expected = field.expected, .required = true });
        }
    }
    if (rules.problems_fn) |find| try find(rules.context, arena, object, problems);
}

fn holds(value: std.json.Value, expected: Expected) bool {
    return switch (expected) {
        .string => value == .string,
        .path => value == .string and selfLinkAt(value.string, 0) == null,
        .integer => value == .integer or (value == .number_string and isIntegerText(value.number_string)),
        .number => value == .integer or value == .float or value == .number_string,
        .boolean => value == .bool,
        .object => value == .object,
        .array => value == .array,
        .string_array => value == .array and allStrings(value.array.items),
    };
}

fn allStrings(items: []const std.json.Value) bool {
    for (items) |item| {
        if (item != .string) return false;
    }
    return true;
}

fn isIntegerText(text: []const u8) bool {
    return std.mem.findAny(u8, text, ".eE") == null;
}

fn repairAt(arena: Allocator, object: *std.json.ObjectMap, problem: Problem) Allocator.Error!?Kind {
    const value = object.getPtr(problem.field) orelse return null;
    if (!problem.required and isAbsentPlaceholder(value.*)) {
        _ = object.orderedRemove(problem.field);
        return .null_for_optional;
    }
    const expected = problem.expected orelse return null;
    if (value.* == .string) {
        if (try textAsType(arena, value.string, expected)) |decoded| {
            value.* = decoded;
            return .text_as_type;
        }
    }
    if ((expected == .array or expected == .string_array) and value.* == .object and value.object.count() == 0) {
        value.* = .{ .array = .init(arena) };
        return .empty_object_for_array;
    }
    if (expected == .string_array and value.* == .string) {
        var items: std.json.Array = .init(arena);
        try items.append(value.*);
        value.* = .{ .array = items };
        return .bare_string_for_array;
    }
    if (expected == .path and value.* == .string) {
        if (try unwrapSelfLinks(arena, value.string)) |path| {
            value.* = .{ .string = path };
            return .markdown_autolink_path;
        }
    }
    return null;
}

pub fn isAbsentPlaceholder(value: std.json.Value) bool {
    return switch (value) {
        .null => true,
        .string => |text| blk: {
            const trimmed = std.mem.trim(u8, text, &std.ascii.whitespace);
            break :blk std.ascii.eqlIgnoreCase(trimmed, "null") or std.ascii.eqlIgnoreCase(trimmed, "none");
        },
        else => false,
    };
}

pub fn textAsType(arena: Allocator, text: []const u8, expected: Expected) Allocator.Error!?std.json.Value {
    switch (expected) {
        .string, .path => return null,
        .number, .integer => {
            const number = json_number.Number.parse(arena, text, .{}) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return null,
            };
            if (expected == .integer and !number.isInteger()) return null;
            return .{ .number_string = text };
        },
        .boolean => {
            if (std.mem.eql(u8, text, "true")) return .{ .bool = true };
            if (std.mem.eql(u8, text, "false")) return .{ .bool = false };
            return null;
        },
        .array, .string_array, .object => {
            if (json_depth.exceedsDepth(text, max_argument_depth)) return null;
            const decoded = std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{
                .parse_numbers = false,
                .allocate = .alloc_always,
            }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return null,
            };
            const wanted: std.meta.Tag(std.json.Value) = if (expected == .object) .object else .array;
            if (std.meta.activeTag(decoded) != wanted) return null;
            if (expected == .string_array and !allStrings(decoded.array.items)) return null;
            return decoded;
        },
    }
}

const SelfLink = struct { start: usize, end: usize, label: []const u8 };

fn selfLinkAt(text: []const u8, from: usize) ?SelfLink {
    var start = from;
    while (std.mem.findScalarPos(u8, text, start, '[')) |open| : (start = open + 1) {
        const close = std.mem.findScalarPos(u8, text, open + 1, ']') orelse return null;
        const label = text[open + 1 .. close];
        if (label.len == 0 or std.mem.findScalar(u8, label, '[') != null) continue;
        const rest = text[close + 1 ..];
        inline for (.{ "(http://", "(https://" }) |prefix| {
            if (std.mem.startsWith(u8, rest, prefix) and
                std.mem.startsWith(u8, rest[prefix.len..], label) and
                rest.len > prefix.len + label.len and rest[prefix.len + label.len] == ')')
            {
                return .{ .start = open, .end = close + 1 + prefix.len + label.len + 1, .label = label };
            }
        }
    }
    return null;
}

fn unwrapSelfLinks(arena: Allocator, text: []const u8) Allocator.Error!?[]const u8 {
    var link = selfLinkAt(text, 0) orelse return null;
    var out: std.ArrayList(u8) = .empty;
    var copied: usize = 0;
    while (true) {
        try out.appendSlice(arena, text[copied..link.start]);
        try out.appendSlice(arena, link.label);
        copied = link.end;
        link = selfLinkAt(text, copied) orelse break;
    }
    try out.appendSlice(arena, text[copied..]);
    return out.items;
}

const test_contract: Contract = .{
    .closed = true,
    .fields = &.{
        .{ .name = "path", .expected = .path, .required = true },
        .{ .name = "limit", .expected = .integer },
        .{ .name = "patterns", .expected = .string_array },
        .{ .name = "items", .expected = .array },
        .{ .name = "verbose", .expected = .boolean },
        .{ .name = "content", .expected = .string },
    },
};

fn expectOutcome(arguments: []const u8, expected: ?[]const u8, kinds: []const Kind) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const outcome = try validateThenRepair(arena_state.allocator(), test_contract, .{}, arguments);
    const wanted = expected orelse return std.testing.expect(outcome == .invalid);
    if (std.mem.eql(u8, wanted, arguments)) return std.testing.expect(outcome == .valid);
    try std.testing.expect(outcome == .repaired);
    try std.testing.expectEqualStrings(wanted, outcome.repaired.arguments_json);
    try std.testing.expectEqual(kinds.len, outcome.repaired.applied.len);
    for (kinds, outcome.repaired.applied) |kind, applied| try std.testing.expectEqual(kind, applied.kind);
}

test "a valid call is never changed, even when its text looks repairable" {
    try expectOutcome("{\"path\":\"a.md\",\"content\":\"[\\\"a\\\",\\\"b\\\"]\"}", "{\"path\":\"a.md\",\"content\":\"[\\\"a\\\",\\\"b\\\"]\"}", &.{});
    try expectOutcome("{\"path\":\"a.md\",\"content\":\"null\"}", "{\"path\":\"a.md\",\"content\":\"null\"}", &.{});
    try expectOutcome("{\"path\":\"a.md\",\"content\":\"[a.md](http://a.md)\"}", "{\"path\":\"a.md\",\"content\":\"[a.md](http://a.md)\"}", &.{});
    try expectOutcome("{\"path\":\"[docs](https://example.com)\"}", "{\"path\":\"[docs](https://example.com)\"}", &.{});
}

test "each repair applies only at the field the check named" {
    try expectOutcome("{\"path\":\"a\",\"limit\":null}", "{\"path\":\"a\"}", &.{.null_for_optional});
    try expectOutcome("{\"path\":\"a\",\"limit\":\"None\"}", "{\"path\":\"a\"}", &.{.null_for_optional});
    try expectOutcome("{\"path\":\"a\",\"limit\":\"40\"}", "{\"path\":\"a\",\"limit\":40}", &.{.text_as_type});
    try expectOutcome("{\"path\":\"a\",\"verbose\":\"false\"}", "{\"path\":\"a\",\"verbose\":false}", &.{.text_as_type});
    try expectOutcome("{\"path\":\"a\",\"items\":{}}", "{\"path\":\"a\",\"items\":[]}", &.{.empty_object_for_array});
    try expectOutcome("{\"path\":\"a\",\"patterns\":\"*.zig\"}", "{\"path\":\"a\",\"patterns\":[\"*.zig\"]}", &.{.bare_string_for_array});
    try expectOutcome("{\"path\":\"/w/[notes.md](http://notes.md)\"}", "{\"path\":\"/w/notes.md\"}", &.{.markdown_autolink_path});
    try expectOutcome("{\"path\":\"[a](https://a)/[b.md](http://b.md)\"}", "{\"path\":\"a/b.md\"}", &.{.markdown_autolink_path});
    try expectOutcome("{\"path\":\"a\",\"other\":null}", "{\"path\":\"a\"}", &.{.null_for_optional});
}

test "a string array holds only strings" {
    try expectOutcome("{\"path\":\"a\",\"patterns\":[1]}", null, &.{});
    try expectOutcome("{\"path\":\"a\",\"patterns\":\"[0]\"}", "{\"path\":\"a\",\"patterns\":[\"[0]\"]}", &.{.bare_string_for_array});
}

test "an array written as JSON text is parsed before a bare string is wrapped" {
    try expectOutcome("{\"path\":\"a\",\"patterns\":\"[\\\"a\\\",\\\"b\\\"]\"}", "{\"path\":\"a\",\"patterns\":[\"a\",\"b\"]}", &.{.text_as_type});
}

test "a call no repair can fix stays as sent" {
    try expectOutcome("{\"limit\":3}", null, &.{});
    try expectOutcome("{\"path\":null}", null, &.{});
    try expectOutcome("{\"path\":\"a\",\"limit\":\"many\"}", null, &.{});
    try expectOutcome("{\"path\":\"a\",\"other\":\"x\"}", null, &.{});
    try expectOutcome("[1]", null, &.{});
    try expectOutcome("{\"path\":", null, &.{});
    try expectOutcome("{\"path\":" ++ text_utils.repeat("[", 70) ++ text_utils.repeat("]", 70) ++ "}", null, &.{});
}

const RulesProbe = struct {
    fn acceptsOnlyRun(_: ?*const anyopaque, _: Allocator, arguments_json: []const u8) Allocator.Error!bool {
        return std.mem.eql(u8, arguments_json, "{\"action\":\"run\",\"command\":\"ls -la\"}");
    }
    fn moveCommand(_: ?*const anyopaque, arena: Allocator, object: *std.json.ObjectMap) Allocator.Error!?[]const u8 {
        const action = object.get("action") orelse return null;
        if (action != .string or std.mem.eql(u8, action.string, "run")) return null;
        try object.put(arena, "command", action);
        try object.put(arena, "action", .{ .string = "run" });
        return "action";
    }
};

test "a tool's own check decides validity, and its own repair runs after the shared ones" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const contract: Contract = .{ .fields = &.{ .{ .name = "action", .expected = .string, .required = true }, .{ .name = "command", .expected = .string } } };
    const rules: ToolRules = .{ .accepts_fn = RulesProbe.acceptsOnlyRun, .repair_fn = RulesProbe.moveCommand };
    try std.testing.expect(try validateThenRepair(arena, contract, rules, "{\"action\":\"run\",\"command\":\"ls -la\"}") == .valid);
    const outcome = try validateThenRepair(arena, contract, rules, "{\"action\":\"ls -la\"}");
    try std.testing.expectEqualStrings("{\"action\":\"run\",\"command\":\"ls -la\"}", outcome.repaired.arguments_json);
    try std.testing.expectEqual(Kind.tool_rule, outcome.repaired.applied[0].kind);
    try std.testing.expect(try validateThenRepair(arena, contract, rules, "{\"action\":\"pwd\"}") == .invalid);
}
