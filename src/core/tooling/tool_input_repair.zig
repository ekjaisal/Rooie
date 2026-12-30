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
const tool_repair = @import("../tool_repair/tool_repair.zig");
const model_tool_schema = @import("model_tool_schema.zig");
const tool_dispatch = @import("tool_dispatch.zig");

const Allocator = std.mem.Allocator;

const max_contract_fields = 32;

pub fn checksTool(executor_kind: tool_dispatch.ExecutorKind) bool {
    return switch (executor_kind) {
        .mcp_select_tool, .host => false,
        else => true,
    };
}

pub fn validateThenRepair(
    arena: Allocator,
    tool: tool_dispatch.Tool,
    ctx: tool_dispatch.DispatchContext,
    arguments_json: []const u8,
) Allocator.Error!tool_repair.Outcome {
    var fields: [max_contract_fields]tool_repair.Field = undefined;
    const contract = contractOf(tool.model_schema.input_schema, &fields) orelse return .valid;
    var rules = tool.input_rules;
    const check: DecodeCheck = .{ .tool = tool, .ctx = ctx };
    if (rules.accepts_fn == null) {
        rules.context = &check;
        rules.accepts_fn = DecodeCheck.accepts;
    }
    return tool_repair.validateThenRepair(arena, contract, rules, arguments_json);
}

const DecodeCheck = struct {
    tool: tool_dispatch.Tool,
    ctx: tool_dispatch.DispatchContext,

    fn accepts(context: ?*const anyopaque, scratch: Allocator, arguments_json: []const u8) Allocator.Error!bool {
        const self: *const DecodeCheck = @ptrCast(@alignCast(context.?));
        var ctx = self.ctx;
        ctx.allocator = scratch;
        const decoded = self.tool.decode(ctx, arguments_json) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return false,
        };
        switch (decoded) {
            .input => |input| {
                input.deinit(scratch);
                return true;
            },
            .failure => |text| {
                scratch.free(text);
                return false;
            },
        }
    }
};

const ContractShape = struct {
    buffer: *[max_contract_fields]tool_repair.Field,
    count: usize = 0,
};

fn contractOf(input: model_tool_schema.ObjectSchema, buffer: *[max_contract_fields]tool_repair.Field) ?tool_repair.Contract {
    var shape: ContractShape = .{ .buffer = buffer };
    if (!appendContractFields(input, &shape)) return null;
    if (shape.count == 0) return null;
    for (shape.buffer[0..shape.count]) |*field| {
        field.required = schemaRequires(input, field.name);
    }
    return .{
        .fields = shape.buffer[0..shape.count],
        .closed = schemaClosed(input),
    };
}

fn appendContractFields(schema: model_tool_schema.ObjectSchema, shape: *ContractShape) bool {
    if (schema.one_of.len > 0) {
        for (schema.one_of) |variant| {
            if (!appendContractFields(variant, shape)) return false;
        }
        return true;
    }
    if (requestWrapper(schema)) |nested| {
        return appendContractFields(nested, shape);
    }
    if (shape.count + schema.properties.len > shape.buffer.len) return false;
    for (schema.properties) |property| {
        if (fieldIndex(shape.buffer[0..shape.count], property.name) != null) continue;
        shape.buffer[shape.count] = .{
            .name = property.name,
            .expected = expectedOfProperty(property),
        };
        shape.count += 1;
    }
    return true;
}

fn requestWrapper(schema: model_tool_schema.ObjectSchema) ?model_tool_schema.ObjectSchema {
    if (schema.properties.len != 1) return null;
    const property = schema.properties[0];
    if (!std.mem.eql(u8, property.name, "request") or property.json_type != .object) return null;
    const shape = property.shape orelse return null;
    return switch (shape.*) {
        .object => |nested| nested.*,
        else => null,
    };
}

fn fieldIndex(fields: []const tool_repair.Field, name: []const u8) ?usize {
    for (fields, 0..) |field, index| {
        if (std.mem.eql(u8, field.name, name)) return index;
    }
    return null;
}

fn schemaRequires(schema: model_tool_schema.ObjectSchema, name: []const u8) bool {
    if (schema.one_of.len > 0) {
        for (schema.one_of) |variant| {
            if (!schemaRequires(variant, name)) return false;
        }
        return true;
    }
    if (requestWrapper(schema)) |nested| return schemaRequires(nested, name);
    return schema.requires(name);
}

fn schemaClosed(schema: model_tool_schema.ObjectSchema) bool {
    if (schema.one_of.len > 0) {
        for (schema.one_of) |variant| {
            if (!schemaClosed(variant)) return false;
        }
        return true;
    }
    if (requestWrapper(schema)) |nested| {
        return schema.additional_properties == false and schemaClosed(nested);
    }
    return schema.additional_properties == false;
}

fn expectedOfProperty(property: model_tool_schema.Property) tool_repair.Expected {
    return switch (property.json_type) {
        .string => if (isPathName(property.name)) .path else .string,
        .integer => .integer,
        .boolean => .boolean,
        .object => .object,
        .array => blk: {
            if (property.shape) |shape| switch (shape.*) {
                .array_values => |values| if (values.json_type == .string) break :blk .string_array,
                else => {},
            };
            break :blk .array;
        },
    };
}

fn isPathName(name: []const u8) bool {
    return std.mem.eql(u8, name, "path") or std.mem.eql(u8, name, "cwd") or std.mem.endsWith(u8, name, "_path");
}

pub fn describeApplied(arena: Allocator, applied: []const tool_repair.Applied) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (applied, 0..) |item, index| {
        if (index != 0) try out.append(arena, ',');
        const part = try std.fmt.allocPrint(arena, "{s}:{s}", .{ item.field, @tagName(item.kind) });
        try out.appendSlice(arena, part);
    }
    return out.items;
}

fn probeAccepts(_: ?*const anyopaque, scratch: Allocator, arguments_json: []const u8) Allocator.Error!bool {
    const value = std.json.parseFromSliceLeaky(std.json.Value, scratch, arguments_json, .{}) catch return false;
    if (value != .object) return false;
    const path = value.object.get("path") orelse return false;
    if (path != .string) return false;
    if (value.object.get("limit")) |limit| if (limit != .integer) return false;
    if (value.object.get("globs")) |globs| if (globs != .array) return false;
    return true;
}

test "a built-in schema becomes a contract with its types, required fields, and paths" {
    const probe: tool_dispatch.Tool = .{
        .name = "probe",
        .description = "probe",
        .model_schema = .{ .name = "probe", .description = "probe", .input_schema = comptime model_tool_schema.ObjectSchema{
            .properties = &.{
                .{ .name = "path", .json_type = .string },
                .{ .name = "limit", .json_type = .integer },
                .{ .name = "globs", .json_type = .array, .shape = &.{ .array_values = .{ .json_type = .string } } },
            },
            .required = &.{"path"},
            .additional_properties = false,
        } },
        .input_rules = .{ .accepts_fn = probeAccepts },
        .decode = undefined,
        .call = undefined,
        .reads_only_fn = undefined,
        .irreversible_fn = undefined,
    };
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ctx: tool_dispatch.DispatchContext = .{ .allocator = arena };
    const valid = "{\"path\":\"a.zig\",\"limit\":2,\"globs\":[\"*.zig\"]}";
    try std.testing.expect(try validateThenRepair(arena, probe, ctx, valid) == .valid);
    const outcome = try validateThenRepair(arena, probe, ctx, "{\"path\":\"[a.zig](http://a.zig)\",\"limit\":null,\"globs\":\"*.zig\"}");
    try std.testing.expectEqualStrings("{\"path\":\"a.zig\",\"globs\":[\"*.zig\"]}", outcome.repaired.arguments_json);
    try std.testing.expectEqualStrings(
        "path:markdown_autolink_path,limit:null_for_optional,globs:bare_string_for_array",
        try describeApplied(arena, outcome.repaired.applied),
    );
    try std.testing.expect(try validateThenRepair(arena, probe, ctx, "{\"limit\":2}") == .invalid);
}

fn probeActionAccepts(_: ?*const anyopaque, scratch: Allocator, arguments_json: []const u8) Allocator.Error!bool {
    const value = std.json.parseFromSliceLeaky(std.json.Value, scratch, arguments_json, .{}) catch return false;
    if (value != .object) return false;
    const action = value.object.get("action") orelse return false;
    if (action != .string) return false;
    if (value.object.get("command")) |command| if (command != .string) return false;
    if (value.object.get("cwd")) |cwd| if (cwd != .string) return false;
    return true;
}

test "a wrapped action schema flattens into a contract for the tool call" {
    const probe: tool_dispatch.Tool = .{
        .name = "probe",
        .description = "probe",
        .model_schema = .{ .name = "probe", .description = "probe", .input_schema = comptime model_tool_schema.ObjectSchema{
            .properties = &.{.{
                .name = "request",
                .json_type = .object,
                .shape = &.{ .object = &model_tool_schema.ObjectSchema{
                    .one_of = &.{
                        .{ .properties = &.{
                            .{ .name = "action", .json_type = .string },
                            .{ .name = "command", .json_type = .string },
                        }, .required = &.{ "action", "command" }, .additional_properties = false },
                        .{ .properties = &.{
                            .{ .name = "action", .json_type = .string },
                            .{ .name = "cwd", .json_type = .string },
                        }, .required = &.{"action"}, .additional_properties = false },
                    },
                } },
            }},
            .required = &.{"request"},
            .additional_properties = false,
        } },
        .input_rules = .{ .accepts_fn = probeActionAccepts },
        .decode = undefined,
        .call = undefined,
        .reads_only_fn = undefined,
        .irreversible_fn = undefined,
    };
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const outcome = try validateThenRepair(arena, probe, .{ .allocator = arena }, "{\"action\":\"run\",\"command\":\"pwd\",\"cwd\":\"[sub](http://sub)\"}");
    try std.testing.expect(outcome == .repaired);
    try std.testing.expectEqualStrings("{\"action\":\"run\",\"command\":\"pwd\",\"cwd\":\"sub\"}", outcome.repaired.arguments_json);
}

const DecodeProbeInput = struct {
    value: u8 = 0,
};

fn decodeProbeDeinit(_: *anyopaque, _: Allocator) void {}

fn decodeProbe(ctx: tool_dispatch.DispatchContext, arguments_json: []const u8) tool_dispatch.DispatchError!tool_dispatch.DecodeResult {
    const value = std.json.parseFromSliceLeaky(std.json.Value, ctx.allocator, arguments_json, .{}) catch {
        return .{ .failure = try ctx.allocator.dupe(u8, "invalid json") };
    };
    if (value != .object) return .{ .failure = try ctx.allocator.dupe(u8, "not an object") };
    const path = value.object.get("path") orelse return .{ .failure = try ctx.allocator.dupe(u8, "missing path") };
    if (path != .string) return .{ .failure = try ctx.allocator.dupe(u8, "bad path") };
    if (value.object.get("limit")) |limit| if (limit != .integer) return .{ .failure = try ctx.allocator.dupe(u8, "bad limit") };
    const input = try ctx.allocator.create(DecodeProbeInput);
    input.* = .{};
    return .{ .input = .{ .ptr = input, .deinit_fn = decodeProbeDeinit } };
}

test "a repair is used only when the tool's own decoder accepts it" {
    const probe: tool_dispatch.Tool = .{
        .name = "probe",
        .description = "probe",
        .model_schema = .{ .name = "probe", .description = "probe", .input_schema = comptime model_tool_schema.ObjectSchema{
            .properties = &.{
                .{ .name = "path", .json_type = .string },
                .{ .name = "limit", .json_type = .integer },
            },
            .required = &.{"path"},
            .additional_properties = false,
        } },
        .decode = decodeProbe,
        .call = undefined,
        .reads_only_fn = undefined,
        .irreversible_fn = undefined,
    };
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ctx: tool_dispatch.DispatchContext = .{ .allocator = arena };
    try std.testing.expect(try validateThenRepair(arena, probe, ctx, "{\"path\":\"a\",\"limit\":3}") == .valid);
    const repaired = try validateThenRepair(arena, probe, ctx, "{\"path\":\"[a](http://a)\",\"limit\":\"3\"}");
    try std.testing.expect(repaired == .repaired);
    try std.testing.expectEqualStrings("{\"path\":\"a\",\"limit\":3}", repaired.repaired.arguments_json);
    try std.testing.expect(try validateThenRepair(arena, probe, ctx, "{\"path\":\"a\",\"limit\":\"many\"}") == .invalid);
}
