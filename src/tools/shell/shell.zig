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
const command_admission = @import("../../core/permissions/command_admission.zig");
const command_contract = @import("../../core/execution/command_contract.zig");
const command_environment = @import("../../core/execution/command_environment.zig");
const debug_trace = @import("../../core/shared/debug_trace.zig");
const managed_execution = @import("../../core/execution/managed_execution.zig");
const managed_contract = @import("../../core/execution/managed_execution_contract.zig");
const io_mod = @import("../../core/shared/io.zig");
const mem_utils = @import("../../core/shared/mem_utils.zig");
const pathing = @import("../../core/workspace/pathing.zig");
const terminal_identity = @import("../../core/terminal/identity.zig");
const terminal_action_executor = @import("../../core/terminal/action_executor.zig");
const terminal_managed_observer = @import("../../core/terminal/managed_observer.zig");
const terminal_operation = @import("../../core/terminal/operation.zig");
const terminal_store = @import("../../core/terminal/store.zig");
const shell_resolver = @import("../../core/terminal/shell_resolver.zig");
const shell_snapshot = @import("../../core/terminal/shell_snapshot.zig");
const sort_utils = @import("../../core/shared/sort_utils.zig");
const terminal_contracts = @import("../../core/terminal/contracts.zig");
const tool_args = @import("../../core/tooling/tool_args.zig");
const tool_dispatch = @import("../../core/tooling/tool_dispatch.zig");
const tool_repair = @import("../../core/tool_repair/tool_repair.zig");
const tool_result_limits = @import("../../core/tooling/tool_result_limits.zig");
const tool_result_errors = @import("../../core/tooling/tool_result_errors.zig");
const text_utils = @import("../../core/shared/text_utils.zig");
const result_commit = @import("../../core/tooling/result_commit.zig");
const result_store = @import("../../core/session/result_store.zig");
const types = @import("../../core/shared/types.zig");
const workspace_access = @import("../../core/workspace/workspace_access.zig");

const Allocator = std.mem.Allocator;

pub const Action = enum {
    run,
    interact,
    stop,
};

const ShellKind = enum { executable };

pub const ShellInput = struct {
    kind: ShellKind,
    path: []const u8,
    clean_start: bool = false,
};

pub const Input = struct {
    action: Action,
    command: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    profile: ?command_environment.Profile = null,
    shell: ?ShellInput = null,
    tty: bool = false,
    yield_time_ms: u32 = managed_contract.default_yield_time_ms,
    timeout_ms: ?u64 = null,
    reload: bool = false,
    session_id: ?[]const u8 = null,
    chars: ?[]const u8 = null,
    force: bool = false,
};

pub const public_field_names = blk: {
    const fields = @typeInfo(Input).@"struct".fields;
    var names: [fields.len][]const u8 = undefined;
    for (fields, 0..) |field, index| names[index] = field.name;
    break :blk names;
};

pub const ActionFieldContract = struct {
    allowed: []const []const u8,
    required: []const []const u8,
    conflicts: []const tool_result_errors.TerminalActionFieldConflict = &.{},
};

pub fn actionFieldContract(action: Action) ActionFieldContract {
    return switch (action) {
        .run => .{
            .allowed = &.{ "action", "command", "cwd", "profile", "shell", "tty", "yield_time_ms", "timeout_ms", "reload" },
            .required = &.{ "action", "command" },
            .conflicts = &.{.{ "profile", "shell" }},
        },
        .interact => .{
            .allowed = &.{ "action", "session_id", "chars", "yield_time_ms" },
            .required = &.{ "action", "session_id" },
        },
        .stop => .{
            .allowed = &.{ "action", "session_id", "force" },
            .required = &.{ "action", "session_id" },
        },
    };
}

const OwnedInput = struct {
    arena_state: std.heap.ArenaAllocator.State,
    value: Input,
    fn deinit(self: *OwnedInput, alloc: Allocator) void {
        self.arena_state.promote(alloc).deinit();
        self.* = undefined;
    }
};

pub fn decode(
    ctx: tool_dispatch.DispatchContext,
    args_json: []const u8,
) tool_dispatch.DispatchError!tool_dispatch.DecodeResult {
    if (try decode_input(ctx, args_json)) |input| return .{ .input = input };
    return .{ .failure = try request_correction(ctx.allocator, args_json, ctx.session_child_capability != null) };
}

fn decode_input(
    ctx: tool_dispatch.DispatchContext,
    args_json: []const u8,
) tool_dispatch.DispatchError!?tool_dispatch.ToolInput {
    var arena_state = std.heap.ArenaAllocator.init(ctx.allocator);
    defer mem_utils.deinit_arena(arena_state);
    const arena = arena_state.allocator();
    var raw = std.json.parseFromSliceLeaky(
        std.json.Value,
        arena,
        args_json,
        .{ .allocate = .alloc_always },
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    if (raw != .object) return null;
    const raw_action = raw.object.get("action") orelse return null;
    if (raw_action != .string) return null;
    const action = std.meta.stringToEnum(Action, raw_action.string) orelse
        return null;
    elideKnownNullFields(&raw.object);
    elideEmptyFieldsOutsideAction(&raw.object, action);
    var correction_scratch: ActionFieldCorrectionScratch = .{};
    defer correction_scratch.deinit(ctx.allocator);
    if (try actionFieldCorrection(
        ctx.allocator,
        action,
        raw.object,
        &correction_scratch,
    ) != null) return null;
    normalizeCompositeArgument(arena, &raw, "shell") catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    var input = std.json.parseFromValueLeaky(Input, arena, raw, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    if (raw.object.get("yield_time_ms") == null) {
        input.yield_time_ms = defaultYieldTime(action);
    }
    if (argument_problem(input) != null) return null;
    const owned = try ctx.allocator.create(OwnedInput);
    owned.* = .{
        .arena_state = arena_state.state,
        .value = input,
    };
    arena_state.state = .init;
    return .{
        .ptr = owned,
        .deinit_fn = inputDeinit,
    };
}

fn defaultYieldTime(action: Action) u32 {
    return switch (action) {
        .run => managed_contract.default_yield_time_ms,
        .interact => managed_contract.default_wait_ceiling_ms,
        .stop => 0,
    };
}

pub const input_rules: tool_repair.ToolRules = .{
    .accepts_fn = acceptsModelInput,
    .problems_fn = actionFieldProblems,
    .repair_fn = repairCommandInAction,
};

fn acceptsModelInput(_: ?*const anyopaque, scratch: Allocator, args_json: []const u8) Allocator.Error!bool {
    const decoded = decode_input(.{ .allocator = scratch }, args_json) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    const input = decoded orelse return false;
    input.deinit(scratch);
    return true;
}

fn actionFieldProblems(
    _: ?*const anyopaque,
    arena: Allocator,
    object: std.json.ObjectMap,
    problems: *std.ArrayList(tool_repair.Problem),
) Allocator.Error!void {
    const raw_action = object.get("action") orelse return;
    if (raw_action != .string) return;
    const action = std.meta.stringToEnum(Action, raw_action.string) orelse return;
    var view = try object.clone(arena);
    elideKnownNullFields(&view);
    elideEmptyFieldsOutsideAction(&view, action);
    var scratch: ActionFieldCorrectionScratch = .{};
    defer scratch.deinit(arena);
    const correction = try actionFieldCorrection(arena, action, view, &scratch) orelse return;
    for (correction.invalid_fields) |name| try problems.append(arena, .{ .field = name, .expected = null });
}

fn repairCommandInAction(_: ?*const anyopaque, arena: Allocator, object: *std.json.ObjectMap) Allocator.Error!?[]const u8 {
    const action = object.get("action") orelse return null;
    if (classifyAction(action) != .command_line) return null;
    for ([_][]const u8{ "command", "session_id", "chars", "force" }) |name| {
        const value = object.get(name) orelse continue;
        if (tool_repair.isAbsentPlaceholder(value) or tool_args.isEmptyArgumentValue(value)) continue;
        return null;
    }
    _ = object.orderedRemove("command");
    try object.put(arena, "command", action);
    try object.put(arena, "action", .{ .string = "run" });
    return "action";
}

const action_preview_max_bytes: usize = 32;

const leaked_action_markup_tokens = [_][]const u8{
    "<arg_key>",            "</arg_key>",        "<arg_value>",   "</arg_value>",
    "\u{ff5c}DSML\u{ff5c}", "<|DSML|",           "<parameter",    "</parameter>",
    "</invoke>",            "</function_calls>", "<tool_call>",   "</tool_call>",
    "<minimax:tool_call>",  "<|im_end|>",        "<|endoftext|>",
};

const ActionClassification = union(enum) {
    valid: Action,
    non_string: []const u8,
    empty,
    too_long,
    nul_byte,
    leaked_markup: []const u8,
    known_prefix: Action,
    bare_word,
    command_line,
};

fn classifyAction(value: std.json.Value) ActionClassification {
    const text = switch (value) {
        .string => |s| s,
        .null => return .{ .non_string = "null" },
        .bool => return .{ .non_string = "boolean" },
        .integer, .float, .number_string => return .{ .non_string = "number" },
        .array => return .{ .non_string = "array" },
        .object => return .{ .non_string = "object" },
    };
    if (std.meta.stringToEnum(Action, text)) |action| return .{ .valid = action };
    const trimmed = std.mem.trim(u8, text, &std.ascii.whitespace);
    if (trimmed.len == 0) return .empty;
    if (trimmed.len > terminal_contracts.max_command_bytes) return .too_long;
    if (std.mem.findScalar(u8, trimmed, 0) != null) return .nul_byte;
    for (leaked_action_markup_tokens) |token| {
        if (std.mem.find(u8, trimmed, token) != null) return .{ .leaked_markup = token };
    }
    for (std.enums.values(Action)) |action| {
        const name = @tagName(action);
        if (!std.ascii.startsWithIgnoreCase(trimmed, name) or trimmed.len <= name.len) continue;
        const rest = trimmed[name.len..];
        if (rest[0] == '<' or rest[0] == '>' or rest[0] == '"') return .{ .known_prefix = action };
        const after_ws = std.mem.trimStart(u8, rest, &std.ascii.whitespace);
        if (after_ws.len < rest.len and std.mem.startsWith(u8, after_ws, "\">")) return .{ .known_prefix = action };
    }
    for (trimmed) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') return .command_line;
    }
    return .bare_word;
}

fn invalidActionProblem(arena: Allocator, value: std.json.Value, classification: ActionClassification) Allocator.Error![]const u8 {
    var preview_buf: [action_preview_max_bytes]u8 = undefined;
    const preview = if (value == .string)
        text_utils.writeTerminalSafePrefix(&preview_buf, std.mem.trim(u8, value.string, &std.ascii.whitespace))
    else
        "";
    return switch (classification) {
        .valid => unreachable,
        .non_string => |kind| try std.fmt.allocPrint(arena, "action must be a string (run, interact, or stop), not {s}.", .{kind}),
        .empty => "action must not be empty; use run, interact, or stop, and put the shell command in command.",
        .too_long => try std.fmt.allocPrint(arena, "action exceeds {d} bytes; use run, interact, or stop, and put the shell command in command.", .{terminal_contracts.max_command_bytes}),
        .nul_byte => try std.fmt.allocPrint(arena, "action \"{s}\" contains a NUL byte; use run, interact, or stop, and put the shell command in command.", .{preview}),
        .leaked_markup => |token| try std.fmt.allocPrint(arena, "action \"{s}\" contains leaked tool-call markup ({s}); put the shell command in command.", .{ preview, token }),
        .known_prefix => |prefix| try std.fmt.allocPrint(arena, "action \"{s}\" starts with {s} followed by unexpected punctuation; use {s} and put the shell command in command.", .{ preview, @tagName(prefix), @tagName(prefix) }),
        .bare_word, .command_line => try std.fmt.allocPrint(arena, "action \"{s}\" is not run, interact, or stop; put the shell command in command.", .{preview}),
    };
}

fn effective_interact_yield_time(has_input: bool, requested_ms: u32) u32 {
    if (!has_input) {
        return @min(
            @max(requested_ms, managed_contract.default_wait_ceiling_ms),
            managed_contract.max_wait_ceiling_ms,
        );
    }
    return @min(requested_ms, managed_contract.max_yield_time_ms);
}

fn request_correction(alloc: Allocator, args_json: []const u8, supports_tty: bool) Allocator.Error![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer mem_utils.deinit_arena(arena_state);
    const arena = arena_state.allocator();
    if (args_json.len > 16 * 1024) {
        return correction_json(alloc, &.{"Request is too large to suggest a repair; submit the intended action with only its required fields."}, null);
    }
    const raw = std.json.parseFromSliceLeaky(std.json.Value, arena, args_json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return correction_json(alloc, &.{"Shell arguments must be a JSON object."}, null),
    };
    if (raw != .object or raw.object.count() > 32) {
        return correction_json(alloc, &.{"Shell arguments must be one bounded request object."}, null);
    }
    var problems: std.ArrayList([]const u8) = .empty;
    var repairable = true;
    var object = raw.object;
    if (raw.object.get("request")) |wrapper| {
        var request = wrapper;
        if (request == .string) {
            try problems.append(arena, "request must be an object, not a JSON string.");
            request = std.json.parseFromSliceLeaky(std.json.Value, arena, request.string, .{}) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return correction_json(alloc, problems.items, null),
            };
        }
        if (request != .object or request.object.count() > 32) {
            return correction_json(alloc, &.{"request must be one object containing the intended action."}, null);
        }
        object = request.object;
        if (raw.object.count() > 1) {
            try problems.append(arena, "Only request is allowed at the top level; put action fields inside request.");
            var outer = raw.object.iterator();
            while (outer.next()) |entry| {
                const name = entry.key_ptr.*;
                if (std.mem.eql(u8, name, "request")) continue;
                if (object.contains(name)) {
                    repairable = false;
                } else {
                    try object.put(arena, name, entry.value_ptr.*);
                }
            }
        }
    }
    elideKnownNullFields(&object);
    const action_value = object.get("action");
    const action: Action = if (action_value) |value| blk: {
        const classification = classifyAction(value);
        switch (classification) {
            .valid => |action| break :blk action,
            else => {
                try problems.append(arena, try invalidActionProblem(arena, value, classification));
                return correction_json(alloc, problems.items, null);
            },
        }
    } else blk: {
        try problems.append(arena, "request.action is required.");
        const command = object.get("command") orelse return correction_json(alloc, problems.items, null);
        if (command != .string or object.contains("session_id") or object.contains("chars") or object.contains("force")) {
            return correction_json(alloc, problems.items, null);
        }
        try object.put(arena, "action", .{ .string = "run" });
        break :blk .run;
    };
    elideEmptyFieldsOutsideAction(&object, action);
    var scratch: ActionFieldCorrectionScratch = .{};
    if (try actionFieldCorrection(arena, action, object, &scratch)) |correction| {
        for (correction.invalid_fields) |name| {
            try problems.append(arena, try std.fmt.allocPrint(
                arena,
                "request.{s} is not accepted for {s}.",
                .{ text_utils.utf8PrefixByBytes(name, 64), @tagName(action) },
            ));
            if (object.get(name).? != .null) repairable = false;
            _ = object.orderedRemove(name);
        }
        for (correction.missing_fields) |name| {
            try problems.append(arena, try std.fmt.allocPrint(arena, "request.{s} is required.", .{name}));
            repairable = false;
        }
        for (correction.conflicts) |conflict| {
            try problems.append(arena, try std.fmt.allocPrint(arena, "Choose either request.{s} or request.{s}.", .{ conflict[0], conflict[1] }));
            repairable = false;
        }
    }
    var canonical: std.json.ObjectMap = .empty;
    inline for (@typeInfo(Input).@"struct".fields) |field| {
        if (object.get(field.name)) |original| {
            var value = original;
            const T = if (@typeInfo(field.type) == .optional) @typeInfo(field.type).optional.child else field.type;
            const expected = comptime switch (@typeInfo(T)) {
                .int => "an integer",
                .bool => "a boolean",
                .pointer => "a string",
                .@"enum" => "an advertised value",
                else => "an object matching its schema",
            };
            var type_reported = false;
            if (comptime @typeInfo(T) == .int) {
                if (value == .string) {
                    try problems.append(arena, "request." ++ field.name ++ " must be an integer.");
                    type_reported = true;
                    if (std.fmt.parseInt(T, value.string, 10)) |number| {
                        value = if (std.math.cast(i64, number)) |integer|
                            .{ .integer = integer }
                        else
                            .{ .number_string = try std.fmt.allocPrint(arena, "{d}", .{number}) };
                    } else |_| {
                        repairable = false;
                    }
                }
            }
            if (std.json.parseFromValueLeaky(field.type, arena, value, .{})) |_| {
                if (comptime T == ShellInput) {
                    var shell: std.json.ObjectMap = .empty;
                    inline for (@typeInfo(ShellInput).@"struct".fields) |member| {
                        if (value.object.get(member.name)) |supplied| {
                            try shell.put(arena, member.name, supplied);
                        }
                    }
                    value = .{ .object = shell };
                }
            } else |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                if (!type_reported) try problems.append(arena, "request." ++ field.name ++ " must be " ++ expected ++ ".");
                repairable = false;
            }
            try canonical.put(arena, field.name, value);
        }
    }
    const candidate = std.json.parseFromValueLeaky(Input, arena, .{ .object = canonical }, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return correction_json(alloc, problems.items, null),
    };
    if (argument_problem(candidate)) |problem| {
        if (!containsFieldName(problems.items, problem)) try problems.append(arena, problem);
        repairable = false;
    }
    if (!supports_tty and (canonical.contains("tty") or canonical.contains("shell") or canonical.contains("chars"))) {
        try problems.append(arena, "Interactive Shell fields require a saved session.");
        repairable = false;
    }
    if (problems.items.len == 0) {
        try problems.append(arena, "Submit one Shell action inside request.");
    }
    return correction_json(alloc, problems.items, if (repairable) canonical else null);
}

fn correction_json(
    alloc: Allocator,
    problems: []const []const u8,
    candidate: ?std.json.ObjectMap,
) Allocator.Error![]u8 {
    const Retry = struct { request: std.json.Value };
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    std.json.Stringify.value(.{ .@"error" = .{
        .code = "invalid_shell_request",
        .executed = false,
        .problems = problems,
        .instruction = if (candidate != null) @as(?[]const u8, "Call shell once using retry_with exactly.") else null,
        .retry_with = if (candidate) |object| @as(?Retry, .{ .request = .{ .object = object } }) else null,
    } }, .{ .emit_null_optional_fields = false }, &out.writer) catch return error.OutOfMemory;
    return try out.toOwnedSlice();
}

fn argument_problem(input: Input) ?[]const u8 {
    switch (input.action) {
        .run => {
            const command = input.command orelse return "request.command is required.";
            if (command.len == 0 or command.len > terminal_contracts.max_command_bytes) return "request.command must contain 1-65536 bytes.";
            if (std.mem.findScalar(u8, command, 0) != null) return "request.command must not contain a NUL byte.";
            if (input.cwd) |cwd| {
                if (std.mem.findScalar(u8, cwd, 0) != null) return "request.cwd must not contain a NUL byte.";
            }
            if (input.shell) |shell| {
                if (std.mem.findScalar(u8, shell.path, 0) != null) return "request.shell.path must not contain a NUL byte.";
            }
            if (input.timeout_ms == 0) return "request.timeout_ms must be at least 1; choose the intended deadline.";
            if (input.profile != null and input.shell != null) return "Choose either request.profile or request.shell.";
            if (!input.tty and input.shell != null) return "request.shell requires tty=true; choose the intended execution mode.";
            if (input.yield_time_ms > managed_contract.max_yield_time_ms) return "request.yield_time_ms must be between 0 and 30000.";
        },
        .interact => {
            if (input.yield_time_ms > managed_contract.max_wait_ceiling_ms) return "request.yield_time_ms must be between 0 and 120000.";
            if (input.chars) |chars| {
                if (chars.len > terminal_contracts.max_write_bytes) return "request.chars exceed 65536 bytes.";
            }
        },
        .stop => {},
    }
    return null;
}

fn normalizeCompositeArgument(
    alloc: Allocator,
    root: *std.json.Value,
    field_name: []const u8,
) !void {
    const value = root.object.getPtr(field_name) orelse return;
    try tool_args.normalizeCompositeObjectValue(alloc, value);
}

fn inputDeinit(ptr: *anyopaque, alloc: Allocator) void {
    const input: *OwnedInput = @ptrCast(@alignCast(ptr));
    input.deinit(alloc);
    alloc.destroy(input);
}

fn isDroppableOutsideAction(name: []const u8, value: std.json.Value) bool {
    return containsFieldName(public_field_names[1..], name) and tool_args.isEmptyArgumentValue(value);
}

fn elideEmptyFieldsOutsideAction(object: *std.json.ObjectMap, action: Action) void {
    const allowed = actionFieldContract(action).allowed;
    for (public_field_names[1..]) |field_name| {
        if (containsFieldName(allowed, field_name)) continue;
        const value = object.get(field_name) orelse continue;
        if (isDroppableOutsideAction(field_name, value)) _ = object.orderedRemove(field_name);
    }
}

fn containsFieldName(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

fn elideKnownNullFields(object: *std.json.ObjectMap) void {
    comptime std.debug.assert(std.mem.eql(u8, public_field_names[0], "action"));
    for (public_field_names[1..]) |field_name| {
        const value = object.get(field_name) orelse continue;
        if (value == .null or
            (value == .string and tool_args.isNullPlaceholderText(value.string)))
        {
            _ = object.orderedRemove(field_name);
        }
    }
}

const ActionFieldCorrectionScratch = struct {
    invalid_fields: std.ArrayList([]const u8) = .empty,
    missing_fields: [public_field_names.len][]const u8 = undefined,
    conflicts: [public_field_names.len]tool_result_errors.TerminalActionFieldConflict = undefined,
    fn deinit(self: *ActionFieldCorrectionScratch, alloc: Allocator) void {
        self.invalid_fields.deinit(alloc);
        self.* = undefined;
    }
};

fn actionFieldCorrection(
    alloc: Allocator,
    action: Action,
    object: std.json.ObjectMap,
    scratch: *ActionFieldCorrectionScratch,
) Allocator.Error!?tool_result_errors.TerminalActionFieldCorrection {
    const field_contract = actionFieldContract(action);
    try scratch.invalid_fields.ensureTotalCapacity(alloc, object.count());
    var fields = object.iterator();
    while (fields.next()) |entry| {
        var allowed = false;
        for (field_contract.allowed) |name| {
            if (std.mem.eql(u8, entry.key_ptr.*, name)) {
                allowed = true;
                break;
            }
        }
        if (!allowed) scratch.invalid_fields.appendAssumeCapacity(entry.key_ptr.*);
    }
    sort_utils.sort(
        []const u8,
        scratch.invalid_fields.items,
        {},
        struct {
            fn lessThan(_: void, left: []const u8, right: []const u8) bool {
                return std.mem.order(u8, left, right) == .lt;
            }
        }.lessThan,
    );
    var missing_count: usize = 0;
    for (field_contract.required) |name| {
        if (object.get(name) != null) continue;
        scratch.missing_fields[missing_count] = name;
        missing_count += 1;
    }
    var conflict_count: usize = 0;
    for (field_contract.conflicts) |conflict| {
        if (object.get(conflict[0]) == null or object.get(conflict[1]) == null) continue;
        scratch.conflicts[conflict_count] = conflict;
        conflict_count += 1;
    }
    if (scratch.invalid_fields.items.len == 0 and
        missing_count == 0 and
        conflict_count == 0)
    {
        return null;
    }
    return .{
        .action = @tagName(action),
        .invalid_fields = scratch.invalid_fields.items,
        .missing_fields = scratch.missing_fields[0..missing_count],
        .allowed_fields = field_contract.allowed,
        .conflicts = scratch.conflicts[0..conflict_count],
    };
}

pub fn validate(
    ctx: tool_dispatch.DispatchContext,
    erased: tool_dispatch.ToolInput,
) tool_dispatch.DispatchError!?[]u8 {
    const input = erased.as(OwnedInput).value;
    var arena_state = std.heap.ArenaAllocator.init(ctx.allocator);
    defer mem_utils.deinit_arena(arena_state);
    const arena = arena_state.allocator();
    return switch (input.action) {
        .run => validateRun(ctx, arena, input),
        .interact => validateInteract(ctx, input),
        .stop => null,
    };
}

fn validateInteract(
    ctx: tool_dispatch.DispatchContext,
    input: Input,
) tool_dispatch.DispatchError!?[]u8 {
    if (argument_problem(input)) |problem| return try ctx.allocator.dupe(u8, problem);
    return null;
}

fn validateRun(
    ctx: tool_dispatch.DispatchContext,
    arena: Allocator,
    input: Input,
) tool_dispatch.DispatchError!?[]u8 {
    if (argument_problem(input)) |problem| return try ctx.allocator.dupe(u8, problem);
    _ = resolveCwd(arena, ctx, input.cwd) catch |err| {
        return try std.fmt.allocPrint(
            ctx.allocator,
            "shell run cwd is invalid: {s}",
            .{@errorName(err)},
        );
    };
    if (!input.tty or !ctx.tool_capabilities.terminalAvailable()) {
        _ = commandEnvironment(arena, ctx, input.profile) catch |err| {
            return try std.fmt.allocPrint(
                ctx.allocator,
                "shell run profile is invalid: {s}",
                .{@errorName(err)},
            );
        };
    }
    return null;
}

pub fn call(
    ctx: tool_dispatch.DispatchContext,
    erased: tool_dispatch.ToolInput,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const input = erased.as(OwnedInput).value;
    return switch (input.action) {
        .run => callRun(ctx, input),
        .interact => callInteract(ctx, input),
        .stop => callStop(ctx, input),
    };
}

fn callRun(
    ctx: tool_dispatch.DispatchContext,
    input: Input,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    if (input.tty and ctx.tool_capabilities.terminalAvailable()) {
        return callTtyRun(ctx, input);
    }
    const runtime = ctx.managed_executions orelse return unavailable(ctx);
    const execution_authority = ctx.execution_authority orelse return unavailable(ctx);
    const authority = switch (execution_authority) {
        .run_command => |value| value,
        else => return unavailable(ctx),
    };
    const command = input.command orelse return unavailable(ctx);
    if (input.reload) shell_snapshot.processOwner().markDirty(.agent_reload);
    var request_arena_state = std.heap.ArenaAllocator.init(ctx.allocator);
    defer mem_utils.deinit_arena(request_arena_state);
    const request_arena = request_arena_state.allocator();
    const cwd = resolveCwd(request_arena, ctx, input.cwd) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return .{ .failure = try std.fmt.allocPrint(
            ctx.allocator,
            "shell run cwd is invalid: {s}",
            .{@errorName(err)},
        ) };
    };
    const environment = commandEnvironment(
        request_arena,
        ctx,
        input.profile,
    ) catch |err| {
        return .{ .failure = try std.fmt.allocPrint(
            ctx.allocator,
            "shell run profile is invalid: {s}",
            .{@errorName(err)},
        ) };
    };
    var execution_id_buffer: [64]u8 = undefined;
    const execution_id = runtime.generatedId(&execution_id_buffer) catch |err|
        return runtimeFailure(ctx, err);
    var prepared = runtime.startCaptured(ctx.allocator, .{
        .execution_id = execution_id,
        .command = command,
        .cwd = cwd,
        .environment = environment,
        .authority = authority,
        .max_output_bytes = ctx.max_command_output_bytes,
        .timeout_ms = if (input.timeout_ms) |value|
            std.math.cast(usize, value) orelse return unavailable(ctx)
        else
            ctx.command_timeout_ms,
        .command_artifact_dir = ctx.command_artifact_dir,
        .replay_capability = ctx.session_child_capability,
        .output_chunk_lifecycle_id = ctx.output_chunk_lifecycle_id,
        .output_chunk_ctx = ctx.output_chunk_ctx,
        .on_output_chunk = ctx.on_output_chunk,
        .yield_time_ms = input.yield_time_ms,
        .cancel_flag = ctx.cancel_flag,
    }) catch |err| {
        if (err == error.Cancelled and
            ctx.cancel_flag != null and
            ctx.cancel_flag.?.load(.seq_cst))
        {
            return error.Cancelled;
        }
        return runtimeFailure(ctx, err);
    };
    defer prepared.deinit(ctx.allocator);
    const result = try finishPrepared(ctx, runtime, &prepared, .command);
    return attachSnapshotNotice(ctx.allocator, result) catch |err| {
        result.deinit(ctx.allocator);
        return err;
    };
}

fn attachSnapshotNotice(
    alloc: Allocator,
    result: tool_dispatch.ToolResult,
) Allocator.Error!tool_dispatch.ToolResult {
    const body = switch (result) {
        .success, .failure => |value| value,
        .rich => return result,
    };
    if (body.len == 0 or body[body.len - 1] != '}') return result;
    const notice = (try shell_snapshot.processOwner().takeResultNotice(alloc)) orelse return result;
    defer alloc.free(notice);
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    out.writer.writeAll(body[0 .. body.len - 1]) catch return error.OutOfMemory;
    out.writer.writeAll(",\"notice\":") catch return error.OutOfMemory;
    std.json.Stringify.value(notice, .{}, &out.writer) catch return error.OutOfMemory;
    out.writer.writeByte('}') catch return error.OutOfMemory;
    const updated = try out.toOwnedSlice();
    alloc.free(body);
    return switch (result) {
        .success => .{ .success = updated },
        .failure => .{ .failure = updated },
        .rich => unreachable,
    };
}

fn callInteract(
    ctx: tool_dispatch.DispatchContext,
    input: Input,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const runtime = ctx.managed_executions orelse return unavailable(ctx);
    const session_id = input.session_id orelse return unavailable(ctx);
    switch (ensureOwnedTtyIndexed(ctx, runtime, session_id) catch |err|
        return runtimeFailure(ctx, err)) {
        .indexed => {},
        .ended_with_owner => return terminalEndedWithOwner(ctx, session_id),
    }
    const chars = input.chars orelse "";
    const yield_time_ms = effective_interact_yield_time(chars.len != 0, input.yield_time_ms);
    if (runtime.isTombstone(session_id)) {
        if (chars.len != 0) return runtimeFailure(ctx, error.ExecutionTerminal);
        if (runtime.retainedTerminalSnapshot(ctx.allocator, session_id) catch |err|
            return runtimeFailure(ctx, err)) |retained|
        {
            var prepared = retained;
            defer prepared.deinit(ctx.allocator);
            return finishPrepared(ctx, runtime, &prepared, .command);
        }
    }
    if (runtime.backendFor(session_id) == .tty) {
        return callTtyInteract(ctx, input, yield_time_ms);
    }
    if (chars.len != 0) return runtimeFailure(ctx, error.InvalidBackend);
    var prepared = runtime.wait(
        ctx.allocator,
        session_id,
        yield_time_ms,
        ctx.cancel_flag,
    ) catch |err| return runtimeFailure(ctx, err);
    defer prepared.deinit(ctx.allocator);
    return finishPrepared(ctx, runtime, &prepared, .command);
}

fn callStop(
    ctx: tool_dispatch.DispatchContext,
    input: Input,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const runtime = ctx.managed_executions orelse return unavailable(ctx);
    const session_id = input.session_id orelse return unavailable(ctx);
    switch (ensureOwnedTtyIndexed(ctx, runtime, session_id) catch |err|
        return runtimeFailure(ctx, err)) {
        .indexed => {},
        .ended_with_owner => return terminalEndedWithOwner(ctx, session_id),
    }
    if (runtime.isTombstone(session_id)) {
        if (runtime.retainedTerminalSnapshot(ctx.allocator, session_id) catch |err|
            return runtimeFailure(ctx, err)) |retained|
        {
            var prepared = retained;
            defer prepared.deinit(ctx.allocator);
            return finishPrepared(ctx, runtime, &prepared, .stop);
        }
    }
    if (runtime.backendFor(session_id) == .tty) {
        if (runtime.stateFor(session_id)) |state| {
            if (state != .running) {
                return finishTerminalTtyStop(ctx, runtime, session_id, state);
            }
        }
        refreshTtyExecution(ctx, runtime, session_id, "") catch |err|
            return runtimeFailure(ctx, err);
        if (runtime.stateFor(session_id)) |state| {
            if (state != .running) {
                return finishTerminalTtyStop(ctx, runtime, session_id, state);
            }
        }
        return callTtyStop(ctx, input);
    }
    var prepared = runtime.stop(
        ctx.allocator,
        session_id,
        input.force,
    ) catch |err| return runtimeFailure(ctx, err);
    defer prepared.deinit(ctx.allocator);
    return finishPrepared(ctx, runtime, &prepared, .stop);
}

const ParsedTerminalExecution = struct {
    result: terminal_contracts.OwnedResult,
    fn deinit(self: *ParsedTerminalExecution, alloc: Allocator) void {
        self.result.deinit(alloc);
        self.* = undefined;
    }
};

fn callTtyRun(
    ctx: tool_dispatch.DispatchContext,
    input: Input,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const runtime = ctx.managed_executions orelse return unavailable(ctx);
    const owner = ctx.session_child_capability orelse return unavailable(ctx);
    const durable_session_id = ctx.terminal_owner_session_id orelse return unavailable(ctx);
    const command = input.command orelse return unavailable(ctx);
    const cwd = resolveCwd(ctx.allocator, ctx, input.cwd) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return runtimeFailure(ctx, err);
    };
    defer ctx.allocator.free(@constCast(cwd));
    var shell_arena_state = std.heap.ArenaAllocator.init(ctx.allocator);
    defer mem_utils.deinit_arena(shell_arena_state);
    var login_shell_buffer: [4096]u8 = undefined;
    const configured = shell_resolver.configuredLoginShellInto(&login_shell_buffer);
    const shell = ttyShell(shell_arena_state.allocator(), input, configured) catch |err|
        return runtimeFailure(ctx, err);
    const environment = shell_resolver.environmentForShellSpec(
        shell_arena_state.allocator(),
        configured,
        shell,
    ) catch |err| return runtimeFailure(ctx, err);
    requireTtyShellAuthority(ctx, .{
        .command = command,
        .resolved_cwd = cwd,
        .target_os = builtin.os.tag,
        .environment = environment,
        .execution_mode = .tty,
    }) catch |err| return runtimeFailure(ctx, err);
    runtime.reserveTtyCapacity() catch |err| return runtimeFailure(ctx, err);
    var capacity_reserved = true;
    defer if (capacity_reserved) runtime.releaseTtyCapacity();
    var profile_user_buffer: [64]u8 = undefined;
    const profile_user = terminal_identity.profileUser(&profile_user_buffer) orelse
        return unavailable(ctx);
    var persistence = terminal_operation.prepareStartPersistence(ctx.allocator, .{
        .profile_user = profile_user,
        .durable_session_id = durable_session_id,
        .workspace_root = ctx.workspace_root,
        .cwd = cwd,
        .transport_role = ctx.terminal_transport_role,
        .backend = .native,
        .actor = .agent,
        .controls = .full(),
        .lifetime = .session,
    }) catch |err| return runtimeFailure(ctx, err);
    defer persistence.deinit();
    const request = terminal_contracts.ActionRequest{ .start = .{
        .cwd = cwd,
        .command = command,
        .shell = shell,
        .backend = .native,
        .return_when = if (input.yield_time_ms == 0) .started else .exit,
        .wait_ceiling_ms = @max(@as(u64, 1), input.yield_time_ms),
        .timeout_ms = input.timeout_ms,
        .persistence = persistence.view(),
    } };
    var executed = executeTerminal(ctx, request) catch |err|
        return runtimeFailure(ctx, err);
    defer executed.deinit(ctx.allocator);
    const started = switch (executed.result.view()) {
        .failure => return cloneTerminalFailure(ctx, executed.result.view()),
        .success => |success| switch (success) {
            .start => |value| value,
            else => return runtimeFailure(ctx, error.InvalidTerminalResult),
        },
    };
    var session_owned = true;
    defer if (session_owned) closeTtyBestEffort(ctx, started.session.session_id);
    const initial_state = terminal_managed_observer.snapshotState(started.session, started.outcome);
    var observed = terminal_managed_observer.observe(
        ttyObserverContext(ctx, runtime) orelse return unavailable(ctx),
        started.session.session_id,
        initial_state,
        null,
    ) catch |err| return runtimeFailure(ctx, err);
    defer observed.deinit(ctx.allocator);
    finalizeCompletedTty(ctx, started.session.session_id, observed.state) catch |err|
        return runtimeFailure(ctx, err);
    var prepared = runtime.registerTty(ctx.allocator, .{
        .execution_id = started.session.session_id,
        .command = command,
        .cwd = cwd,
        .state = observed.state,
        .output = observed.output,
        .replay_output = observed.replay_output,
        .next_cursor = observed.next_cursor,
        .output_incomplete = observed.output_incomplete,
        .error_name = if (observed.timed_out) "TimeoutExpired" else null,
        .max_output_bytes = ctx.max_command_output_bytes,
        .published_running = observed.state == .running,
        .capacity_reserved = true,
        .replay_capability = ctx.session_child_capability,
    }) catch |err| return runtimeFailure(ctx, err);
    capacity_reserved = false;
    session_owned = false;
    defer prepared.deinit(ctx.allocator);
    _ = owner;
    return finishPrepared(ctx, runtime, &prepared, .command);
}

fn callTtyInteract(
    ctx: tool_dispatch.DispatchContext,
    input: Input,
    yield_time_ms: u32,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const runtime = ctx.managed_executions orelse return unavailable(ctx);
    const session_id = input.session_id orelse return unavailable(ctx);
    if (runtime.isTombstone(session_id)) {
        return runtimeFailure(ctx, error.ExecutionTerminal);
    }
    var state: managed_execution.SnapshotState = .running;
    var accepted_bytes: ?u32 = null;
    const chars = input.chars orelse "";
    if (chars.len != 0) {
        if (runtime.backendFor(session_id) != .tty) {
            return runtimeFailure(ctx, error.InvalidBackend);
        }
        var ready = executeAuthorizedTerminal(ctx, session_id, .{ .wait = .{
            .session_id = session_id,
            .return_when = .started,
            .safety_ceiling_ms = 20_000,
            .authority = null,
        } }) catch |err| return runtimeFailure(ctx, err);
        defer ready.deinit(ctx.allocator);
        const ready_result = switch (ready.result.view()) {
            .failure => return cloneTerminalFailure(ctx, ready.result.view()),
            .success => |success| switch (success) {
                .wait => |value| value,
                else => return runtimeFailure(ctx, error.InvalidTerminalResult),
            },
        };
        if (ready_result.session.lifecycle != .running) {
            return runtimeFailure(ctx, error.TerminalNotReady);
        }
        var acquired = executeAuthorizedTerminal(ctx, session_id, .{ .write = .{
            .session_id = session_id,
            .lease = .acquire,
            .authority = null,
        } }) catch |err| return runtimeFailure(ctx, err);
        defer acquired.deinit(ctx.allocator);
        switch (acquired.result.view()) {
            .failure => return cloneTerminalFailure(ctx, acquired.result.view()),
            .success => |success| switch (success) {
                .write => {},
                else => return runtimeFailure(ctx, error.InvalidTerminalResult),
            },
        }
        var release_needed = true;
        defer if (release_needed) releaseTtyLease(ctx, session_id);
        var used = executeAuthorizedTerminal(ctx, session_id, .{ .write = .{
            .session_id = session_id,
            .payload = .{ .text = chars },
            .lease = .use,
            .authority = null,
        } }) catch |err| return runtimeFailure(ctx, err);
        defer used.deinit(ctx.allocator);
        accepted_bytes = switch (used.result.view()) {
            .failure => return cloneTerminalFailure(ctx, used.result.view()),
            .success => |success| switch (success) {
                .write => |value| value.accepted_bytes,
                else => return runtimeFailure(ctx, error.InvalidTerminalResult),
            },
        };
        var released = executeAuthorizedTerminal(ctx, session_id, .{ .write = .{
            .session_id = session_id,
            .lease = .release,
            .authority = null,
        } }) catch |err| return runtimeFailure(ctx, err);
        defer released.deinit(ctx.allocator);
        const facts = switch (released.result.view()) {
            .failure => return cloneTerminalFailure(ctx, released.result.view()),
            .success => |success| switch (success) {
                .write => |value| value.session,
                else => return runtimeFailure(ctx, error.InvalidTerminalResult),
            },
        };
        release_needed = false;
        state = terminal_managed_observer.snapshotState(facts, null);
    }
    const waiter_id = runtime.reserveExternalWait(session_id) catch |err|
        return runtimeFailure(ctx, err);
    defer runtime.releaseExternalWait(session_id, waiter_id);
    if (state == .running and yield_time_ms != 0) {
        var waited = executeAuthorizedTerminal(ctx, session_id, .{ .wait = .{
            .session_id = session_id,
            .return_when = .exit,
            .safety_ceiling_ms = yield_time_ms,
            .authority = null,
        } }) catch |err| return runtimeFailure(ctx, err);
        defer waited.deinit(ctx.allocator);
        const result = switch (waited.result.view()) {
            .failure => return cloneTerminalFailure(ctx, waited.result.view()),
            .success => |success| switch (success) {
                .wait => |value| value,
                else => return runtimeFailure(ctx, error.InvalidTerminalResult),
            },
        };
        state = terminal_managed_observer.snapshotState(result.session, result.outcome);
    }
    if (accepted_bytes != null and yield_time_ms == 0) {
        io_mod.sleep(100 * std.time.ns_per_ms);
    }
    var observed = terminal_managed_observer.observe(
        ttyObserverContext(ctx, runtime) orelse return unavailable(ctx),
        session_id,
        state,
        runtime.ttyCursorFor(session_id),
    ) catch |err|
        return runtimeFailure(ctx, err);
    defer observed.deinit(ctx.allocator);
    if (runtime.externalWaitPreempted(session_id, waiter_id)) {
        return runtimeFailure(ctx, error.WaitPreempted);
    }
    finalizeCompletedTty(ctx, session_id, observed.state) catch |err|
        return runtimeFailure(ctx, err);
    var prepared = runtime.updateTty(ctx.allocator, .{
        .execution_id = session_id,
        .command = "",
        .state = observed.state,
        .output = observed.output,
        .replay_output = observed.replay_output,
        .next_cursor = observed.next_cursor,
        .output_incomplete = observed.output_incomplete,
        .error_name = if (observed.timed_out) "TimeoutExpired" else null,
        .max_output_bytes = ctx.max_command_output_bytes,
        .published_running = true,
    }) catch |err| return runtimeFailure(ctx, err);
    defer prepared.deinit(ctx.allocator);
    return if (accepted_bytes) |count|
        finishPreparedWithAccepted(ctx, runtime, &prepared, count)
    else
        finishPrepared(ctx, runtime, &prepared, .command);
}

fn callTtyStop(
    ctx: tool_dispatch.DispatchContext,
    input: Input,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const runtime = ctx.managed_executions orelse return unavailable(ctx);
    const session_id = input.session_id orelse return unavailable(ctx);
    runtime.preemptWait(session_id);
    var signaled = executeAuthorizedTerminal(ctx, session_id, .{ .signal = .{
        .session_id = session_id,
        .signal = if (input.force) .kill else .terminate,
        .authority = null,
    } }) catch |err| return runtimeFailure(ctx, err);
    defer signaled.deinit(ctx.allocator);
    switch (signaled.result.view()) {
        .failure => return cloneTerminalFailure(ctx, signaled.result.view()),
        .success => |success| switch (success) {
            .signal => {},
            else => return runtimeFailure(ctx, error.InvalidTerminalResult),
        },
    }
    var stopped_status: ?command_contract.CommandStatus = null;
    var waited = executeAuthorizedTerminal(ctx, session_id, .{ .wait = .{
        .session_id = session_id,
        .return_when = .exit,
        .safety_ceiling_ms = 2_000,
        .authority = null,
    } }) catch |err| return runtimeFailure(ctx, err);
    defer waited.deinit(ctx.allocator);
    const wait_result = switch (waited.result.view()) {
        .failure => return cloneTerminalFailure(ctx, waited.result.view()),
        .success => |success| switch (success) {
            .wait => |value| value,
            else => return runtimeFailure(ctx, error.InvalidTerminalResult),
        },
    };
    stopped_status = statusFromOutcome(wait_result.outcome);
    var observed = terminal_managed_observer.observe(
        ttyObserverContext(ctx, runtime) orelse return unavailable(ctx),
        session_id,
        terminal_managed_observer.snapshotState(wait_result.session, wait_result.outcome),
        runtime.ttyCursorFor(session_id),
    ) catch |err| return runtimeFailure(ctx, err);
    defer observed.deinit(ctx.allocator);
    var closed = executeAuthorizedTerminal(ctx, session_id, .{ .close = .{
        .session_id = session_id,
        .policy = if (input.force) .force else .graceful,
        .authority = null,
    } }) catch |err| return runtimeFailure(ctx, err);
    defer closed.deinit(ctx.allocator);
    switch (closed.result.view()) {
        .failure => return cloneTerminalFailure(ctx, closed.result.view()),
        .success => |success| switch (success) {
            .close => {},
            else => return runtimeFailure(ctx, error.InvalidTerminalResult),
        },
    }
    var prepared = runtime.updateTty(ctx.allocator, .{
        .execution_id = session_id,
        .command = "",
        .state = .{ .stopped = stopped_status },
        .output = observed.output,
        .replay_output = observed.replay_output,
        .next_cursor = observed.next_cursor,
        .output_incomplete = observed.output_incomplete,
        .error_name = if (observed.timed_out) "TimeoutExpired" else null,
        .max_output_bytes = ctx.max_command_output_bytes,
        .published_running = true,
    }) catch |err| return runtimeFailure(ctx, err);
    defer prepared.deinit(ctx.allocator);
    return finishPrepared(ctx, runtime, &prepared, .stop);
}

fn ttyShell(
    alloc: Allocator,
    input: Input,
    configured_login_shell: ?[]const u8,
) !terminal_contracts.ShellSpec {
    if (input.shell) |shell| return .{ .executable = .{
        .path = shell.path,
        .clean_start = shell.clean_start,
    } };
    return shell_resolver.profileShell(
        alloc,
        configured_login_shell,
        input.profile orelse .user,
    );
}

fn requireTtyShellAuthority(
    ctx: tool_dispatch.DispatchContext,
    command_ctx: command_admission.CommandContext,
) !void {
    const execution_authority = ctx.execution_authority orelse
        return error.CommandAuthorityContextMismatch;
    const command_authority = switch (execution_authority) {
        .run_command => |value| value,
        .ordinary, .file_mutation, .vision_paths => return error.CommandAuthorityContextMismatch,
    };
    const shell_allowed = switch (command_authority) {
        .shell_allowed => |value| value,
        .direct_only => return error.CommandAdmissionChanged,
    };
    if (!shell_allowed.fingerprint.matches(command_ctx)) {
        return error.CommandAuthorityContextMismatch;
    }
}

fn executeTerminal(
    ctx: tool_dispatch.DispatchContext,
    request: terminal_contracts.ActionRequest,
) !ParsedTerminalExecution {
    return .{ .result = try terminal_action_executor.execute(.{
        .alloc = ctx.allocator,
        .lifecycle_allocator = ctx.lifecycle_allocator,
        .runtime = ctx.terminal_client orelse return error.TerminalUnavailable,
        .cancel_flag = ctx.cancel_flag,
    }, request) };
}

fn executeAuthorizedTerminal(
    ctx: tool_dispatch.DispatchContext,
    session_id: []const u8,
    request: terminal_contracts.ActionRequest,
) !ParsedTerminalExecution {
    var authority = try reloadTerminalAuthority(ctx, session_id);
    defer authority.deinit();
    const authorized: terminal_contracts.ActionRequest = switch (request) {
        .read => |value| .{ .read = blk: {
            var owned = value;
            owned.authority = authority.view();
            break :blk owned;
        } },
        .write => |value| .{ .write = blk: {
            var owned = value;
            owned.authority = authority.view();
            break :blk owned;
        } },
        .wait => |value| .{ .wait = blk: {
            var owned = value;
            owned.authority = authority.view();
            break :blk owned;
        } },
        .signal => |value| .{ .signal = blk: {
            var owned = value;
            owned.authority = authority.view();
            break :blk owned;
        } },
        .close => |value| .{ .close = blk: {
            var owned = value;
            owned.authority = authority.view();
            break :blk owned;
        } },
        .screen => |value| .{ .screen = blk: {
            var owned = value;
            owned.authority = authority.view();
            break :blk owned;
        } },
        .start, .inspect, .list, .resize => return error.InvalidTerminalRequest,
    };
    return executeTerminal(ctx, authorized);
}

fn reloadTerminalAuthority(
    ctx: tool_dispatch.DispatchContext,
    session_id: []const u8,
) !terminal_operation.OwnedAuthorityClaim {
    const owner = ctx.session_child_capability orelse return error.TerminalAuthorityUnavailable;
    const durable_session_id = ctx.terminal_owner_session_id orelse
        return error.TerminalAuthorityUnavailable;
    var profile_user_buffer: [64]u8 = undefined;
    const profile_user = terminal_identity.profileUser(&profile_user_buffer) orelse
        return error.TerminalAuthorityUnavailable;
    return terminal_store.reloadOwnerAuthorityClaim(ctx.allocator, owner, .{
        .terminal_session_id = session_id,
        .profile_user = profile_user,
        .durable_session_id = durable_session_id,
        .workspace_root = ctx.workspace_root,
        .transport_role = ctx.terminal_transport_role,
        .actor = .agent,
    });
}

fn cloneTerminalFailure(
    ctx: tool_dispatch.DispatchContext,
    result: terminal_contracts.Result,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    if (result == .success) return runtimeFailure(ctx, error.InvalidTerminalResult);
    var out: std.Io.Writer.Allocating = .init(ctx.allocator);
    errdefer out.deinit();
    std.json.Stringify.value(result, .{}, &out.writer) catch
        return error.OutOfMemory;
    return .{ .failure = try out.toOwnedSlice() };
}

fn statusFromOutcome(
    outcome: terminal_contracts.ReturnOutcome,
) ?command_contract.CommandStatus {
    return switch (outcome) {
        .exited => |code| .{ .exit_code = code },
        .signal => |signal| .{ .signal = signal },
        .started, .condition_met, .safety_ceiling, .cancelled => null,
    };
}

fn releaseTtyLease(
    ctx: tool_dispatch.DispatchContext,
    session_id: []const u8,
) void {
    var released = executeAuthorizedTerminal(ctx, session_id, .{ .write = .{
        .session_id = session_id,
        .lease = .release,
        .authority = null,
    } }) catch |err| {
        debug_trace.logf(
            "shell",
            "TTY write lease release failed session_id={s} err={s}",
            .{ session_id, @errorName(err) },
        );
        return;
    };
    released.deinit(ctx.allocator);
}

pub fn releaseAgentWriteLease(
    ctx: tool_dispatch.DispatchContext,
    session_id: []const u8,
) !void {
    var released = try executeAuthorizedTerminal(ctx, session_id, .{ .write = .{
        .session_id = session_id,
        .lease = .release,
        .authority = null,
    } });
    defer released.deinit(ctx.allocator);
    switch (released.result.view()) {
        .success => |success| switch (success) {
            .write => {},
            else => return error.InvalidTerminalLeaseCleanupResult,
        },
        .failure => |failure| switch (failure.code) {
            .session_not_found, .lease_conflict => {},
            else => return error.TerminalLeaseCleanupFailed,
        },
    }
}

fn finalizeCompletedTty(
    ctx: tool_dispatch.DispatchContext,
    session_id: []const u8,
    state: managed_execution.SnapshotState,
) !void {
    switch (state) {
        .completed => {},
        .running, .stopped, .lost => return,
    }
    var closed = try executeAuthorizedTerminal(ctx, session_id, .{ .close = .{
        .session_id = session_id,
        .policy = .graceful,
        .authority = null,
    } });
    defer closed.deinit(ctx.allocator);
    switch (closed.result.view()) {
        .failure => return error.TerminalCloseFailed,
        .success => |success| switch (success) {
            .close => {},
            else => return error.InvalidTerminalResult,
        },
    }
}

fn closeTtyBestEffort(
    ctx: tool_dispatch.DispatchContext,
    session_id: []const u8,
) void {
    var closed = executeAuthorizedTerminal(ctx, session_id, .{ .close = .{
        .session_id = session_id,
        .policy = .force,
        .authority = null,
    } }) catch |err| {
        debug_trace.logf(
            "shell",
            "unpublished TTY cleanup failed session_id={s} err={s}",
            .{ session_id, @errorName(err) },
        );
        return;
    };
    closed.deinit(ctx.allocator);
}

fn finishPreparedWithAccepted(
    ctx: tool_dispatch.DispatchContext,
    runtime: *managed_execution.Runtime,
    prepared: *managed_execution.PreparedSnapshot,
    accepted_bytes: u32,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const body = formatSnapshotWithLimit(
        ctx.allocator,
        prepared.snapshot,
        accepted_bytes,
        ctx.max_tool_result_bytes,
    ) catch |err| {
        runtime.cancelDelivery(
            prepared.snapshot.execution_id,
            prepared.reservation_id,
        ) catch {};
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return runtimeFailure(ctx, err);
    };
    errdefer ctx.allocator.free(body);
    publishSnapshotMetadata(ctx, prepared.snapshot) catch |err| {
        runtime.cancelDelivery(
            prepared.snapshot.execution_id,
            prepared.reservation_id,
        ) catch {};
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return runtimeFailure(ctx, err);
    };
    handoffPreparedDelivery(ctx, runtime, prepared.reservation_id) catch
        return runtimeFailure(ctx, error.ResultCommitFailed);
    return .{ .success = body };
}

fn ensureOwnedTtyIndexed(
    ctx: tool_dispatch.DispatchContext,
    runtime: *managed_execution.Runtime,
    session_id: []const u8,
) !terminal_managed_observer.SyncOutcome {
    if (runtime.stateFor(session_id) != null) return .indexed;
    const observer = ttyObserverContext(ctx, runtime) orelse return .indexed;
    return terminal_managed_observer.syncOwned(observer, session_id);
}

fn terminalEndedWithOwner(
    ctx: tool_dispatch.DispatchContext,
    session_id: []const u8,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    var out: std.Io.Writer.Allocating = .init(ctx.allocator);
    errdefer out.deinit();
    std.json.Stringify.value(.{ .@"error" = .{
        .tool = "shell",
        .code = tool_result_errors.terminal_ended_error_code,
        .session_id = session_id,
        .message = "This terminal ended when the rooie process that started it exited. It cannot be resumed. Start a new terminal with shell action run and tty true.",
        .retryable = false,
    } }, .{}, &out.writer) catch return error.OutOfMemory;
    return .{ .failure = try out.toOwnedSlice() };
}

fn refreshTtyExecution(
    ctx: tool_dispatch.DispatchContext,
    runtime: *managed_execution.Runtime,
    session_id: []const u8,
    command: []const u8,
) !void {
    return terminal_managed_observer.refresh(
        ttyObserverContext(ctx, runtime) orelse
            return error.TerminalAuthorityUnavailable,
        session_id,
        command,
    );
}

fn ttyObserverContext(
    ctx: tool_dispatch.DispatchContext,
    runtime: *managed_execution.Runtime,
) ?terminal_managed_observer.Context {
    return .{
        .alloc = ctx.allocator,
        .lifecycle_allocator = ctx.lifecycle_allocator,
        .terminal_client = ctx.terminal_client orelse return null,
        .managed_runtime = runtime,
        .owner = ctx.session_child_capability orelse return null,
        .durable_session_id = ctx.terminal_owner_session_id orelse return null,
        .workspace_root = ctx.workspace_root,
        .transport_role = ctx.terminal_transport_role,
        .max_output_bytes = ctx.max_command_output_bytes,
        .cancel_flag = ctx.cancel_flag,
    };
}

fn finishTerminalTtyStop(
    ctx: tool_dispatch.DispatchContext,
    runtime: *managed_execution.Runtime,
    session_id: []const u8,
    state: managed_execution.SnapshotState,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    finalizeCompletedTty(ctx, session_id, state) catch |err|
        return runtimeFailure(ctx, err);
    var prepared = runtime.updateTty(ctx.allocator, .{
        .execution_id = session_id,
        .command = "",
        .state = state,
        .max_output_bytes = ctx.max_command_output_bytes,
        .published_running = true,
    }) catch |err| return runtimeFailure(ctx, err);
    defer prepared.deinit(ctx.allocator);
    return finishPrepared(ctx, runtime, &prepared, .stop);
}

fn finishPrepared(
    ctx: tool_dispatch.DispatchContext,
    runtime: *managed_execution.Runtime,
    prepared: *managed_execution.PreparedSnapshot,
    action: enum { command, stop },
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const body = formatSnapshotWithLimit(
        ctx.allocator,
        prepared.snapshot,
        null,
        ctx.max_tool_result_bytes,
    ) catch |err| {
        runtime.cancelDelivery(
            prepared.snapshot.execution_id,
            prepared.reservation_id,
        ) catch {};
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return .{ .failure = try ctx.allocator.dupe(u8, "shell result is unavailable") };
    };
    errdefer ctx.allocator.free(body);
    publishSnapshotMetadata(ctx, prepared.snapshot) catch |err| {
        runtime.cancelDelivery(
            prepared.snapshot.execution_id,
            prepared.reservation_id,
        ) catch {};
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return runtimeFailure(ctx, err);
    };
    handoffPreparedDelivery(ctx, runtime, prepared.reservation_id) catch {
        return .{ .failure = try ctx.allocator.dupe(u8, "shell result commit failed") };
    };
    const failed = switch (action) {
        .command => snapshotFailed(prepared.snapshot),
        .stop => stop_result_failed(prepared.snapshot.state),
    };
    return if (failed)
        .{ .failure = body }
    else
        .{ .success = body };
}

fn publishSnapshotMetadata(
    ctx: tool_dispatch.DispatchContext,
    snapshot: managed_execution.Snapshot,
) !void {
    if (ctx.command_result_json_sink == null and
        ctx.tool_result_memory_sink == null) return;
    const status: ?command_contract.CommandStatus = switch (snapshot.state) {
        .completed => |value| value,
        .stopped => |value| value,
        .lost => .indeterminate,
        .running => return,
    };
    const projection: command_contract.StatusProjection = if (status) |value|
        command_contract.projectStatus(value)
    else
        .{
            .exit_code = null,
            .signal = null,
            .termination_indeterminate = false,
        };
    const timed_out = if (snapshot.error_name) |name|
        std.mem.eql(u8, name, "TimeoutExpired")
    else
        false;
    var memory = types.ToolResultMemory{
        .output_bytes = snapshot.stdout_bytes +| snapshot.stderr_bytes,
        .stored_output_bytes = snapshot.stdout_bytes +| snapshot.stderr_bytes,
        .truncated = snapshot.output_truncated,
    };
    if (ctx.tool_result_memory_sink != null) {
        if (snapshot.output_file) |handle| {
            memory.command_output_replay = .{ .available = .{
                .handle = try ctx.allocator.dupe(u8, handle),
                .framed_bytes = snapshot.output_framed_bytes,
            } };
        }
    }
    errdefer if (memory.command_output_replay) |replay| switch (replay) {
        .available => |descriptor| ctx.allocator.free(@constCast(descriptor.handle)),
        .unavailable => {},
    };
    const completed = switch (snapshot.state) {
        .completed => true,
        .running, .stopped, .lost => false,
    };
    if (timed_out) {
        memory.command_process_presentation = .timed_out;
    } else if (completed) {
        if (projection.signal) |signal| {
            memory.command_process_presentation = .{ .signal = signal };
        } else if (projection.exit_code) |exit_code| {
            if (exit_code != 0) {
                memory.command_process_presentation = .{ .exit_code = exit_code };
            }
        }
    }
    if (ctx.command_result_json_sink != null) {
        const command_result = command_contract.CommandResult{
            .command = snapshot.command,
            .cwd = snapshot.cwd,
            .exit_code = projection.exit_code,
            .signal = projection.signal,
            .timed_out = timed_out,
            .termination_indeterminate = projection.termination_indeterminate,
            .output_incomplete = snapshot.output_incomplete,
            .duration_ms = snapshot.duration_ms,
            .stdout_bytes = snapshot.stdout_bytes,
            .stderr_bytes = snapshot.stderr_bytes,
            .truncated = snapshot.output_truncated,
            .output_file = snapshot.output_file,
        };
        const command_result_json = try command_result.toJson(ctx.allocator);
        tool_dispatch.reportCommandResultJson(ctx, command_result_json);
    }
    if (ctx.tool_result_memory_sink != null) {
        tool_dispatch.reportToolResultMemory(ctx, memory);
    }
}

fn handoffPreparedDelivery(
    ctx: tool_dispatch.DispatchContext,
    runtime: *managed_execution.Runtime,
    reservation_id: u64,
) !void {
    if (ctx.result_commit_sink == null) {
        return runtime.commitReservation(reservation_id);
    }
    tool_dispatch.reportResultCommit(ctx, result_commit.Token{
        .context = runtime,
        .identity = reservation_id,
        .commit_fn = commitManagedDelivery,
        .cancel_fn = cancelManagedDelivery,
    });
}

fn commitManagedDelivery(raw: *anyopaque, reservation_id: u64) !void {
    const runtime: *managed_execution.Runtime = @ptrCast(@alignCast(raw));
    return runtime.commitReservation(reservation_id);
}

fn cancelManagedDelivery(raw: *anyopaque, reservation_id: u64) void {
    const runtime: *managed_execution.Runtime = @ptrCast(@alignCast(raw));
    runtime.cancelReservation(reservation_id) catch |err| {
        debug_trace.logf(
            "shell",
            "managed delivery cancellation failed reservation={d} err={s}",
            .{ reservation_id, @errorName(err) },
        );
    };
}

fn formatSnapshot(
    alloc: Allocator,
    snapshot: managed_execution.Snapshot,
    accepted_bytes: ?u32,
) ![]u8 {
    return formatSnapshotWithLimit(
        alloc,
        snapshot,
        accepted_bytes,
        tool_result_limits.default_max_tool_result_bytes,
    );
}

fn formatSnapshotWithLimit(
    alloc: Allocator,
    snapshot: managed_execution.Snapshot,
    accepted_bytes: ?u32,
    max_bytes: usize,
) ![]u8 {
    const inline_max_bytes = @min(
        max_bytes,
        result_store.large_result_threshold_bytes,
    );
    if (try formatModelSafeSnapshotRaw(
        alloc,
        snapshot,
        accepted_bytes,
        snapshot.output_delta,
        snapshot.output_truncated,
        inline_max_bytes,
    )) |full| {
        if (full.len <= inline_max_bytes) return full;
        alloc.free(full);
    }
    const has_handle = snapshot.output_file != null;
    var minimum: usize = 0;
    var maximum: usize = inline_max_bytes;
    var best: ?[]u8 = null;
    errdefer if (best) |value| alloc.free(value);
    while (minimum <= maximum) {
        const content_budget = minimum + (maximum - minimum) / 2;
        var marker_buf: [truncation_marker_max_bytes]u8 = undefined;
        var marker_len = formatTruncationMarker(&marker_buf, 0, has_handle).len;
        var split: HeadTailSplit = undefined;
        var marker: []const u8 = &.{};
        for (0..3) |_| {
            split = splitOutputForBudget(snapshot, content_budget -| marker_len);
            marker = formatTruncationMarker(&marker_buf, split.omitted_bytes, has_handle);
            if (marker.len == marker_len) break;
            marker_len = marker.len;
        }
        if (split.omitted_bytes == 0 and snapshot.output_gap == null) {
            if (content_budget == 0) break;
            maximum = content_budget - 1;
            continue;
        }
        const candidate = (try formatModelSafeSplitSnapshotRaw(
            alloc,
            snapshot,
            accepted_bytes,
            split.head,
            marker,
            split.tail,
            inline_max_bytes,
        )) orelse {
            if (content_budget == 0) break;
            maximum = content_budget - 1;
            continue;
        };
        if (candidate.len <= inline_max_bytes) {
            if (best) |value| alloc.free(value);
            best = candidate;
            minimum = content_budget + 1;
        } else {
            alloc.free(candidate);
            if (content_budget == 0) break;
            maximum = content_budget - 1;
        }
    }
    if (best) |value| return value;
    const truncated = snapshot.output_truncated or snapshot.output_delta.len > 0;
    return formatSnapshotRaw(
        alloc,
        snapshot,
        accepted_bytes,
        "",
        truncated,
    );
}

const truncation_marker_max_bytes = 96;

const HeadTailSplit = struct {
    head: []const u8,
    tail: []const u8,
    omitted_bytes: u64,
};

fn formatTruncationMarker(
    buf: *[truncation_marker_max_bytes]u8,
    omitted_bytes: u64,
    has_handle: bool,
) []const u8 {
    const with_handle = " bytes omitted; use full_output_handle for exact output ...\n";
    const without_handle = " bytes omitted ...\n";
    comptime std.debug.assert(truncation_marker_max_bytes >= "\n... ".len + 20 + with_handle.len);
    const suffix = if (has_handle) with_handle else without_handle;
    return std.fmt.bufPrint(buf, "\n... {d}{s}", .{ omitted_bytes, suffix }) catch "";
}

fn splitOutputForBudget(
    snapshot: managed_execution.Snapshot,
    retained_bytes: usize,
) HeadTailSplit {
    const delta = snapshot.output_delta;
    if (snapshot.output_gap) |gap| {
        const gap_head_len = @min(gap.head_len, delta.len);
        const gap_tail_start = @min(@max(gap.tail_start, gap_head_len), delta.len);
        const raw_head = delta[0..gap_head_len];
        const raw_tail = delta[gap_tail_start..];
        const head_bytes = (retained_bytes +| 1) / 2;
        const tail_bytes = retained_bytes -| head_bytes;
        const head_end = text_utils.utf8BackwardBoundary(raw_head, @min(head_bytes, raw_head.len));
        const tail_drop = text_utils.utf8ForwardBoundary(raw_tail, raw_tail.len -| tail_bytes);
        const tail_start = gap_tail_start + tail_drop;
        return .{
            .head = raw_head[0..head_end],
            .tail = delta[tail_start..],
            .omitted_bytes = @as(u64, gap_head_len - head_end) +| gap.omitted_bytes +| @as(u64, tail_start - gap_tail_start),
        };
    }
    if (retained_bytes >= delta.len) {
        return .{ .head = delta, .tail = &.{}, .omitted_bytes = 0 };
    }
    const head_bytes = (retained_bytes +| 1) / 2;
    const tail_bytes = retained_bytes - head_bytes;
    const head_end = text_utils.utf8BackwardBoundary(delta, head_bytes);
    const tail_start = text_utils.utf8ForwardBoundary(delta, delta.len - tail_bytes);
    return .{
        .head = delta[0..head_end],
        .tail = delta[tail_start..],
        .omitted_bytes = @as(u64, tail_start -| head_end),
    };
}

fn formatModelSafeSplitSnapshotRaw(
    alloc: Allocator,
    snapshot: managed_execution.Snapshot,
    accepted_bytes: ?u32,
    head: []const u8,
    marker: []const u8,
    tail: []const u8,
    max_encoded_bytes: usize,
) !?[]u8 {
    if (marker.len > max_encoded_bytes) return null;
    const needs_escape = !text_utils.isModelSafeText(head) or !text_utils.isModelSafeText(tail);
    var combined: std.ArrayList(u8) = .empty;
    defer combined.deinit(alloc);
    if (!needs_escape) {
        const head_and_marker = std.math.add(usize, head.len, marker.len) catch return null;
        const total = std.math.add(usize, head_and_marker, tail.len) catch return null;
        if (total > max_encoded_bytes) return null;
        try combined.ensureTotalCapacity(alloc, total);
        combined.appendSliceAssumeCapacity(head);
        combined.appendSliceAssumeCapacity(marker);
        combined.appendSliceAssumeCapacity(tail);
        return try formatSnapshotRaw(alloc, snapshot, accepted_bytes, combined.items, true);
    }
    const slice_budget = max_encoded_bytes - marker.len;
    var encoded_head = try text_utils.encodeTerminalSafePreservingWhitespace(alloc, head, slice_budget);
    defer encoded_head.deinit(alloc);
    if (encoded_head.truncated) return null;
    const tail_budget = slice_budget -| encoded_head.bytes.len;
    var encoded_tail = try text_utils.encodeTerminalSafePreservingWhitespace(alloc, tail, tail_budget);
    defer encoded_tail.deinit(alloc);
    if (encoded_tail.truncated) return null;
    try combined.ensureTotalCapacity(alloc, encoded_head.bytes.len + marker.len + encoded_tail.bytes.len);
    combined.appendSliceAssumeCapacity(encoded_head.bytes);
    combined.appendSliceAssumeCapacity(marker);
    combined.appendSliceAssumeCapacity(encoded_tail.bytes);
    return try formatSnapshotRaw(alloc, snapshot, accepted_bytes, combined.items, true);
}

fn formatModelSafeSnapshotRaw(
    alloc: Allocator,
    snapshot: managed_execution.Snapshot,
    accepted_bytes: ?u32,
    output_delta: []const u8,
    output_truncated: bool,
    max_encoded_bytes: usize,
) !?[]u8 {
    if (text_utils.isModelSafeText(output_delta)) {
        return try formatSnapshotRaw(
            alloc,
            snapshot,
            accepted_bytes,
            output_delta,
            output_truncated,
        );
    }
    var encoded = try text_utils.encodeTerminalSafePreservingWhitespace(
        alloc,
        output_delta,
        max_encoded_bytes,
    );
    defer encoded.deinit(alloc);
    if (encoded.truncated) return null;
    return try formatSnapshotRaw(
        alloc,
        snapshot,
        accepted_bytes,
        encoded.bytes,
        output_truncated,
    );
}

const shell_parse_retry_guidance = "The shell could not parse this command (unmatched quote or syntax error), so nothing executed. Rewrite the command with corrected quoting or escaping and submit the full corrected command instead of rerunning the same text.";
const usage_error_retry_guidance = "The command exited with a usage error (missing or invalid arguments). Rebuild the command with the required arguments explicitly set, then submit the corrected command instead of rerunning it unchanged.";

fn failureRetryGuidance(exit_code: ?i64, output: []const u8) ?[]const u8 {
    const code = exit_code orelse return null;
    if (code == 0) return null;
    if (isShellParseErrorOutput(output)) return shell_parse_retry_guidance;
    if (hasUsageBannerOutput(output)) return usage_error_retry_guidance;
    return null;
}

fn isShellParseErrorOutput(output: []const u8) bool {
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (!hasShellErrorPrefix(trimmed)) continue;
        if (text_utils.containsIgnoreCase(trimmed, "unmatched") or
            text_utils.containsIgnoreCase(trimmed, "syntax error") or
            text_utils.containsIgnoreCase(trimmed, "parse error") or
            text_utils.containsIgnoreCase(trimmed, "unterminated quoted string")) return true;
    }
    return false;
}

fn hasShellErrorPrefix(line: []const u8) bool {
    const colon = std.mem.findScalar(u8, line, ':') orelse return false;
    const token = line[0..colon];
    if (token.len == 0 or std.mem.findScalar(u8, token, ' ') != null) return false;
    const base = if (std.mem.findLast(u8, token, "/")) |slash| token[slash + 1 ..] else token;
    const names = [_][]const u8{ "zsh", "bash", "sh", "dash" };
    for (names) |name| {
        if (std.mem.eql(u8, base, name)) return true;
    }
    return false;
}

fn hasUsageBannerOutput(output: []const u8) bool {
    var lines = std.mem.splitScalar(u8, output, '\n');
    var scanned: usize = 0;
    while (lines.next()) |line| {
        const trimmed = std.mem.trimStart(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        if (scanned >= 4) return false;
        scanned += 1;
        if (std.ascii.startsWithIgnoreCase(trimmed, "usage:")) return true;
    }
    return false;
}

fn formatSnapshotRaw(
    alloc: Allocator,
    snapshot: managed_execution.Snapshot,
    accepted_bytes: ?u32,
    output_delta: []const u8,
    output_truncated: bool,
) ![]u8 {
    const status = switch (snapshot.state) {
        .completed => |value| value,
        .stopped => |value| value,
        .lost => .indeterminate,
        .running => null,
    };
    const projection: command_contract.StatusProjection = if (status) |value|
        command_contract.projectStatus(value)
    else
        .{
            .exit_code = null,
            .signal = null,
            .termination_indeterminate = false,
        };
    const retry_guidance: ?[]const u8 = if (snapshot.output_incomplete)
        "Command output is incomplete. Inspect external state and available output before retrying; do not blindly rerun a command that may have changed state."
    else switch (snapshot.state) {
        .lost => "Execution status is indeterminate. Inspect external state before retrying; do not blindly rerun a command that may have changed state.",
        .completed => failureRetryGuidance(projection.exit_code, snapshot.output_delta),
        .running, .stopped => null,
    };
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    try std.json.Stringify.value(.{
        .session_id = if (snapshot.retained) snapshot.execution_id else null,
        .state = snapshotStateName(snapshot.state),
        .backend = @tagName(snapshot.backend),
        .persistence = @tagName(snapshot.persistence),
        .output_truncated = output_truncated,
        .output_incomplete = snapshot.output_incomplete,
        .output_terminal_safe = true,
        .full_output_handle = snapshot.output_file,
        .exit_code = projection.exit_code,
        .signal = projection.signal,
        .termination_indeterminate = projection.termination_indeterminate,
        .duration_ms = snapshot.duration_ms,
        .accepted_bytes = accepted_bytes,
        .@"error" = snapshot.error_name,
        .retry_guidance = retry_guidance,
        .output_delta = output_delta,
    }, .{}, &out.writer);
    return try out.toOwnedSlice();
}

fn snapshotStateName(state: managed_execution.SnapshotState) []const u8 {
    return switch (state) {
        .running => "running",
        .completed => "completed",
        .stopped => "stopped",
        .lost => "lost",
    };
}

fn snapshotFailed(snapshot: managed_execution.Snapshot) bool {
    if (snapshot.output_incomplete) return true;
    return switch (snapshot.state) {
        .running => false,
        .completed => |status| switch (status) {
            .exit_code => |code| code != 0,
            .signal, .indeterminate => true,
            .finished => false,
        },
        .stopped, .lost => true,
    };
}

fn stop_result_failed(state: managed_execution.SnapshotState) bool {
    return switch (state) {
        .lost => true,
        .stopped => |status| if (status) |value| switch (value) {
            .indeterminate => true,
            .exit_code, .signal, .finished => false,
        } else false,
        .running, .completed => false,
    };
}

fn runtimeFailure(
    ctx: tool_dispatch.DispatchContext,
    err: anyerror,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    return .{ .failure = try std.fmt.allocPrint(
        ctx.allocator,
        "{{\"error\":{{\"tool\":\"shell\",\"code\":\"{s}\",\"retryable\":false}}}}",
        .{@errorName(err)},
    ) };
}

fn unavailable(
    ctx: tool_dispatch.DispatchContext,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    return .{ .failure = try ctx.allocator.dupe(
        u8,
        "{\"error\":{\"tool\":\"shell\",\"code\":\"unavailable\",\"retryable\":false}}",
    ) };
}

fn resolveCwd(
    arena: Allocator,
    ctx: tool_dispatch.DispatchContext,
    requested: ?[]const u8,
) ![]const u8 {
    const scope = ctx.access_scope orelse
        workspace_access.AccessScope.primaryOnly(ctx.workspace_root);
    const value = requested orelse return arena.dupe(u8, scope.primary_directory);
    if (std.mem.eql(u8, value, ".")) {
        return arena.dupe(u8, scope.primary_directory);
    }
    return pathing.resolveWorkspaceOrExternalPath(
        arena,
        scope.primary_directory,
        value,
    );
}

fn commandEnvironment(
    alloc: Allocator,
    ctx: tool_dispatch.DispatchContext,
    profile: ?command_environment.Profile,
) !command_environment.Environment {
    if (ctx.captured_command_host == .workspace_clean) {
        if (profile != null) return error.InvalidWorkspaceInput;
        return .workspace_clean;
    }
    var login_shell_buffer: [4096]u8 = undefined;
    const configured = shell_resolver.configuredLoginShellInto(&login_shell_buffer);
    return shell_resolver.environment(alloc, configured, profile);
}

pub fn isCapturedCommand(erased: tool_dispatch.ToolInput) bool {
    const input = erased.as(OwnedInput).value;
    if (comptime builtin.os.tag == .windows) return input.action == .run;
    return input.action == .run and !input.tty;
}

pub fn isProcessLocal(erased: tool_dispatch.ToolInput) bool {
    const input = erased.as(OwnedInput).value;
    return switch (input.action) {
        .run => if (comptime builtin.os.tag == .windows) true else !input.tty,
        .interact => input.chars == null or input.chars.?.len == 0,
        .stop => true,
    };
}

pub fn readsOnly(erased: tool_dispatch.ToolInput) bool {
    const input = erased.as(OwnedInput).value;
    return switch (input.action) {
        .interact => input.chars == null or input.chars.?.len == 0,
        .run, .stop => false,
    };
}

pub fn presentation(args: std.json.ObjectMap) ?tool_dispatch.CallPresentation {
    const action = std.meta.stringToEnum(
        Action,
        tool_args.optionalStringArg(args, "action") orelse return null,
    ) orelse return null;
    return switch (action) {
        .run => .{
            .activity_kind = .command,
            .action_label = "Running",
            .completed_action_label = "Ran",
            .label_arg_kind = .command,
            .label_arg_default = "command",
        },
        .interact => if (tool_args.optionalStringArg(args, "chars")) |chars|
            if (chars.len == 0)
                sessionPresentation("Waiting for", "Observed")
            else
                sessionPresentation("Sending input to", "Sent input to")
        else
            sessionPresentation("Waiting for", "Observed"),
        .stop => sessionPresentation("Stopping", "Stopped"),
    };
}

fn sessionPresentation(
    action_label: []const u8,
    completed_action_label: []const u8,
) tool_dispatch.CallPresentation {
    return .{
        .activity_kind = .command,
        .action_label = action_label,
        .completed_action_label = completed_action_label,
        .label_arg_kind = .session_id,
        .label_arg_default = "shell execution",
    };
}

pub fn isIrreversible(_: tool_dispatch.ToolInput) bool {
    return false;
}

fn check_request_correction_allocations(alloc: Allocator, args_json: []const u8) !void {
    const result = try decode(.{ .allocator = alloc }, args_json);
    switch (result) {
        .failure => |failure| alloc.free(failure),
        .input => |input| {
            input.deinit(alloc);
            return error.TestUnexpectedResult;
        },
    }
}

fn timedOutSnapshotCapture(_: shell_snapshot.CaptureRequest) shell_snapshot.CaptureOutcome {
    return .{ .failed = .timed_out };
}

fn expectShellRepair(arguments: []const u8, expected: ?[]const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const contract: tool_repair.Contract = .{ .fields = &.{
        .{ .name = "action", .expected = .string, .required = true },
        .{ .name = "command", .expected = .string },
        .{ .name = "session_id", .expected = .string },
        .{ .name = "chars", .expected = .string },
        .{ .name = "cwd", .expected = .path },
    } };
    const outcome = try tool_repair.validateThenRepair(arena_state.allocator(), contract, input_rules, arguments);
    const wanted = expected orelse return std.testing.expect(outcome == .invalid);
    if (std.mem.eql(u8, wanted, arguments)) return std.testing.expect(outcome == .valid);
    try std.testing.expect(outcome == .repaired);
    try std.testing.expectEqualStrings(wanted, outcome.repaired.arguments_json);
}

test "shell intake runs a command line written as the action only when it is a command line" {
    try expectShellRepair(
        "{\"action\": \"cd /w && which uv python3; uv --version 2>&1 | head -2\"}",
        "{\"action\":\"run\",\"command\":\"cd /w && which uv python3; uv --version 2>&1 | head -2\"}",
    );
    try expectShellRepair("{\"action\":\"git status\",\"session_id\":\"none\",\"chars\":\"\"}", "{\"action\":\"run\",\"chars\":\"\",\"command\":\"git status\"}");
    try expectShellRepair("{\"action\": \"run\", \"command\": \"ls\"}", "{\"action\": \"run\", \"command\": \"ls\"}");
    try expectShellRepair("{\"action\":\"execute\"}", null);
    try expectShellRepair("{\"action\":\"ls\"}", null);
    try expectShellRepair("{\"action\":\"cd src && make\",\"session_id\":\"shell-1\"}", null);
    try expectShellRepair("{\"action\":\"cd src && make\",\"command\":\"make\"}", null);
}

fn actionProblemFor(alloc: Allocator, args_json: []const u8) ![]u8 {
    const corr = try request_correction(alloc, args_json, true);
    defer alloc.free(corr);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, corr, .{});
    defer parsed.deinit();
    const err = parsed.value.object.get("error").?.object;
    try std.testing.expectEqualStrings("invalid_shell_request", err.get("code").?.string);
    try std.testing.expect(!err.get("executed").?.bool);
    try std.testing.expect(err.get("retry_with") == null);
    try std.testing.expect((try tool_result_errors.inspectTerminalActionFieldCorrection(alloc, corr)) != null);
    const problem = err.get("problems").?.array.items[0].string;
    try std.testing.expect(text_utils.isTerminalSafe(problem));
    return try alloc.dupe(u8, problem);
}

test "shell action correction names malformed action problems" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expect(std.mem.find(u8, try actionProblemFor(a, "{\"action\":7}"), "number") != null);
    try std.testing.expect(std.mem.find(u8, try actionProblemFor(a, "{\"action\":true}"), "boolean") != null);
    try std.testing.expect(std.mem.find(u8, try actionProblemFor(a, "{\"action\":{}}"), "object") != null);
    try std.testing.expect(std.mem.find(u8, try actionProblemFor(a, "{\"action\":[]}"), "array") != null);
    try std.testing.expect(std.mem.find(u8, try actionProblemFor(a, "{\"action\":null}"), "null") != null);
    const p_empty = try actionProblemFor(a, "{\"action\":\"\"}");
    try std.testing.expect(std.mem.find(u8, p_empty, "empty") != null);
    const p_order = try actionProblemFor(a, "{\"action\":\"" ++ text_utils.repeat("a", 32) ++ "</arg_value><arg_key>\"}");
    try std.testing.expect(std.mem.find(u8, p_order, "<arg_key>") != null and std.mem.find(u8, p_order, "</arg_value>") == null);
    const p_nul = try actionProblemFor(a, "{\"action\":\"echo\\u0000hi\"}");
    try std.testing.expect(std.mem.findScalar(u8, p_nul, 0) == null and std.mem.find(u8, p_nul, "NUL") != null);
    const p_gt = try actionProblemFor(a, "{\"action\":\"run>out\"}");
    const p_qt = try actionProblemFor(a, "{\"action\":\"run\\\"x\"}");
    try std.testing.expect(!std.mem.eql(u8, p_gt, p_qt) and std.mem.find(u8, p_gt, "run>out") != null and std.mem.find(u8, p_qt, "run\"x") != null);
    const p_runn = try actionProblemFor(a, "{\"action\":\"runn\"}");
    try std.testing.expect(std.mem.find(u8, p_runn, "runn") != null and !std.mem.eql(u8, p_runn, p_empty));
    const p_cmd = try actionProblemFor(a, "{\"action\":\"cd src && make\",\"session_id\":\"s1\"}");
    try std.testing.expect(std.mem.find(u8, p_cmd, "cd src && make") != null);
}

test "shell action repair rejects leaked markup, bad prefixes, NUL, and oversize values" {
    const tokens = [_][]const u8{
        "<arg_key>",            "</arg_key>",        "<arg_value>",   "</arg_value>",
        "\u{ff5c}DSML\u{ff5c}", "<|DSML|",           "<parameter",    "</parameter>",
        "</invoke>",            "</function_calls>", "<tool_call>",   "</tool_call>",
        "<minimax:tool_call>",  "<|im_end|>",        "<|endoftext|>",
    };
    const alloc = std.testing.allocator;
    for (tokens) |tok| {
        const js = try std.fmt.allocPrint(alloc, "{{\"action\":\"echo '{s}'\"}}", .{tok});
        defer alloc.free(js);
        try expectShellRepair(js, null);
    }
    const bad = [_][]const u8{
        "run>out",      "RUN<in",         "run\"x",      "interact<in",   "stop>x",     "STOP\"x",
        "run \">",      "run\t\">",       "run\n\">\n",  "run\r\">",      "run\x0b\">", "run\x0c\">",
        "  RUN  \">  ", "interact\t\">x", "stop\x0b\">", "echo hi\x00ok", "",           "  \t\n ",
        "runn",         "RUN",            "run-tests",   "pwd",           " run ",
    };
    for (bad) |action| {
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        try out.writer.writeAll("{\"action\":");
        try text_utils.writeJsonCompact(action, &out.writer);
        try out.writer.writeByte('}');
        try expectShellRepair(out.written(), null);
    }
    try expectShellRepair("{\"action\":\"run>out\",\"command\":\"echo ok\"}", null);
    try expectShellRepair("{\"action\":\"echo ok\",\"command\":\"echo ok\"}", null);
    try expectShellRepair("{\"action\":\"run\",\"command\":\"echo '<arg_key>'\"}", "{\"action\":\"run\",\"command\":\"echo '<arg_key>'\"}");
    try expectShellRepair("{\"action\":\"run\",\"command\":\"run>out\"}", "{\"action\":\"run\",\"command\":\"run>out\"}");
    const good = [_][]const u8{
        "cd src && make", "ls -la",        "cat < in.txt", "./script.sh",   "run --help",
        "run_tests.sh",   "run=1 echo ok", "run; echo ok", "<in.txt wc -l", "  echo hi  ",
    };
    for (good) |action| {
        const in_js = try std.fmt.allocPrint(alloc, "{{\"action\":\"{s}\"}}", .{action});
        defer alloc.free(in_js);
        const exp_js = try std.fmt.allocPrint(alloc, "{{\"action\":\"run\",\"command\":\"{s}\"}}", .{action});
        defer alloc.free(exp_js);
        try expectShellRepair(in_js, exp_js);
    }
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const over = try arena.alloc(u8, terminal_contracts.max_command_bytes + 1);
    @memset(over, 'a');
    over[1] = ' ';
    var obj: std.json.ObjectMap = .empty;
    try obj.put(arena, "action", .{ .string = over });
    try std.testing.expect((try repairCommandInAction(null, arena, &obj)) == null);
    try std.testing.expectEqual(ActionClassification.too_long, classifyAction(.{ .string = over }));
    try std.testing.expect(std.mem.find(u8, try invalidActionProblem(arena, .{ .string = over }, .too_long), "65536") != null);
    try obj.put(arena, "action", .{ .string = over[0..terminal_contracts.max_command_bytes] });
    try std.testing.expectEqualStrings("action", (try repairCommandInAction(null, arena, &obj)).?);
}

fn testShellSnapshot(
    alloc: Allocator,
    state: managed_execution.SnapshotState,
    delta: []const u8,
    truncated: bool,
    handle: ?[]const u8,
) !managed_execution.Snapshot {
    return .{
        .execution_id = try alloc.dupe(u8, "shell-test"),
        .command = try alloc.dupe(u8, "true"),
        .cwd = try alloc.dupe(u8, "/tmp"),
        .retained = true,
        .state = state,
        .output_delta = try alloc.dupe(u8, delta),
        .output_truncated = truncated,
        .output_file = if (handle) |value| try alloc.dupe(u8, value) else null,
    };
}

fn repeatForTest(alloc: Allocator, pattern: []const u8, count: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.ensureTotalCapacity(alloc, pattern.len * count);
    for (0..count) |_| out.appendSliceAssumeCapacity(pattern);
    return out.toOwnedSlice(alloc);
}

fn parseOmittedMarker(delta: []const u8) !struct { head: []const u8, marker: []const u8, tail: []const u8, count: u64 } {
    const tag = " bytes omitted";
    const tag_pos = std.mem.find(u8, delta, tag) orelse return error.TestExpectedEqual;
    const line_start = std.mem.findScalarLast(u8, delta[0..tag_pos], '\n') orelse return error.TestExpectedEqual;
    const line_end_rel = std.mem.findScalar(u8, delta[tag_pos..], '\n') orelse return error.TestExpectedEqual;
    const line_end = tag_pos + line_end_rel;
    const prefix = "\n... ";
    try std.testing.expect(std.mem.startsWith(u8, delta[line_start..], prefix));
    if (tag_pos <= line_start + prefix.len) return error.TestExpectedEqual;
    const count_slice = delta[line_start + prefix.len .. tag_pos];
    const count = try std.fmt.parseInt(u64, count_slice, 10);
    return .{
        .head = delta[0..line_start],
        .marker = delta[line_start + 1 .. line_end],
        .tail = delta[line_end + 1 ..],
        .count = count,
    };
}

test "embedded NUL is rejected in shell run fields and allowed in interact chars" {
    const alloc = std.testing.allocator;
    const ctx = tool_dispatch.DispatchContext{ .allocator = alloc };
    const rejected = [_][]const u8{
        "{\"action\":\"run\",\"command\":\"echo a\\u0000b\"}",
        "{\"action\":\"run\",\"command\":\"true\",\"cwd\":\"sub\\u0000extra\"}",
        "{\"action\":\"run\",\"command\":\"true\",\"tty\":true,\"shell\":{\"kind\":\"executable\",\"path\":\"/bin/sh\\u0000extra\"}}",
    };
    for (rejected) |payload| {
        const decoded = try decode(ctx, payload);
        switch (decoded) {
            .failure => |text| {
                defer alloc.free(text);
                try std.testing.expect(std.mem.find(u8, text, "must not contain a NUL byte") != null);
                try std.testing.expect(std.mem.findScalar(u8, text, 0) == null);
            },
            .input => |input| {
                input.deinit(alloc);
                return error.TestExpectedError;
            },
        }
    }
    const accepted = try decode(ctx, "{\"action\":\"interact\",\"session_id\":\"shell-1\",\"chars\":\"a\\u0000b\"}");
    switch (accepted) {
        .failure => |text| {
            alloc.free(text);
            return error.TestUnexpectedResult;
        },
        .input => |input| {
            defer input.deinit(alloc);
            try std.testing.expectEqualStrings("a\x00b", input.as(OwnedInput).value.chars.?);
        },
    }
}

test "shell interact yield_time_ms is capped at 120000 ms" {
    const alloc = std.testing.allocator;
    const ctx = tool_dispatch.DispatchContext{ .allocator = alloc };
    try std.testing.expectEqual(@as(u32, 120_000), managed_contract.max_wait_ceiling_ms);
    const accepted = try decode(ctx, "{\"action\":\"interact\",\"session_id\":\"shell-1\",\"yield_time_ms\":120000}");
    switch (accepted) {
        .failure => |text| {
            alloc.free(text);
            return error.TestUnexpectedResult;
        },
        .input => |input| {
            defer input.deinit(alloc);
            try std.testing.expectEqual(@as(u32, 120_000), input.as(OwnedInput).value.yield_time_ms);
        },
    }
    const rejected = try decode(ctx, "{\"action\":\"interact\",\"session_id\":\"shell-1\",\"yield_time_ms\":120001}");
    switch (rejected) {
        .failure => |text| {
            defer alloc.free(text);
            try std.testing.expect(std.mem.find(u8, text, "120000") != null);
        },
        .input => |input| {
            input.deinit(alloc);
            return error.TestExpectedError;
        },
    }
    try std.testing.expectEqual(@as(u32, 120_000), effective_interact_yield_time(false, 999_999));
    try std.testing.expectEqual(@as(u32, 30_000), effective_interact_yield_time(true, 120_000));
}

test "truncated shell snapshot reports exact omitted bytes and hides absent handle hint" {
    const alloc = std.testing.allocator;
    const output_repeat = try repeatForTest(alloc, "r", 4096);
    defer alloc.free(output_repeat);
    const output = try std.mem.concat(alloc, u8, &.{
        "HEAD\n",
        output_repeat,
        "\nTAIL",
    });
    defer alloc.free(output);
    var snapshot = try testShellSnapshot(alloc, .running, output, false, null);
    defer snapshot.deinit(alloc);
    const body = try formatSnapshotWithLimit(alloc, snapshot, null, 1024);
    defer alloc.free(body);
    try std.testing.expect(body.len <= 1024);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, body, .{});
    defer parsed.deinit();
    const delta = parsed.value.object.get("output_delta").?.string;
    try std.testing.expect(std.mem.find(u8, delta, "full_output_handle") == null);
    const parts = try parseOmittedMarker(delta);
    try std.testing.expectEqual(@as(u64, output.len), parts.head.len + parts.count + parts.tail.len);
    try std.testing.expect(std.mem.startsWith(u8, output, parts.head));
    try std.testing.expect(std.mem.endsWith(u8, output, parts.tail));

    var handled = try testShellSnapshot(alloc, .running, output, false, "rooie-output:abc");
    defer handled.deinit(alloc);
    const handled_body = try formatSnapshotWithLimit(alloc, handled, null, 1024);
    defer alloc.free(handled_body);
    var handled_parsed = try std.json.parseFromSlice(std.json.Value, alloc, handled_body, .{});
    defer handled_parsed.deinit();
    const handled_delta = handled_parsed.value.object.get("output_delta").?.string;
    try std.testing.expect(std.mem.find(u8, handled_delta, "use full_output_handle") != null);

    var empty = try testShellSnapshot(alloc, .{ .completed = .{ .exit_code = 0 } }, "", false, null);
    defer empty.deinit(alloc);
    const empty_body = try formatSnapshotWithLimit(alloc, empty, null, 16);
    defer alloc.free(empty_body);
    var empty_parsed = try std.json.parseFromSlice(std.json.Value, alloc, empty_body, .{});
    defer empty_parsed.deinit();
    if (empty_parsed.value.object.get("output_truncated")) |flag| {
        try std.testing.expectEqual(false, flag.bool);
    }
}

test "truncated shell snapshot tracks exact omitted counts across UTF-8 and output gaps" {
    const alloc = std.testing.allocator;
    const completed: managed_execution.SnapshotState = .{ .completed = .{ .exit_code = 0 } };
    const utf8 = try repeatForTest(alloc, "h\xc3\xa9llo\n", 400);
    defer alloc.free(utf8);
    var snapshot = try testShellSnapshot(alloc, completed, utf8, false, "rooie-output:abc");
    defer snapshot.deinit(alloc);
    const body = try formatSnapshotWithLimit(alloc, snapshot, null, 1024);
    defer alloc.free(body);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, body, .{});
    defer parsed.deinit();
    const parts = try parseOmittedMarker(parsed.value.object.get("output_delta").?.string);
    try std.testing.expectEqual(@as(u64, utf8.len), parts.head.len + parts.count + parts.tail.len);
    try std.testing.expect(std.mem.startsWith(u8, utf8, parts.head));
    try std.testing.expect(std.mem.endsWith(u8, utf8, parts.tail));

    const kept_head_repeat = try repeatForTest(alloc, "a", 32 * 1024 - 5);
    defer alloc.free(kept_head_repeat);
    const kept_head = try std.mem.concat(alloc, u8, &.{
        "HEAD_",
        kept_head_repeat,
    });
    defer alloc.free(kept_head);
    const tail_repeat = try repeatForTest(alloc, "a", 32 * 1024 - 5);
    defer alloc.free(tail_repeat);
    const kept_tail = try std.mem.concat(alloc, u8, &.{ tail_repeat, "_TAIL" });
    defer alloc.free(kept_tail);
    const inner = "\n[... 14464 bytes truncated ...]\n";
    const delta = try std.mem.concat(alloc, u8, &.{ kept_head, inner, kept_tail });
    defer alloc.free(delta);
    var gap_snapshot = try testShellSnapshot(alloc, completed, delta, true, "rooie-output:abc");
    defer gap_snapshot.deinit(alloc);
    gap_snapshot.output_gap = .{
        .head_len = kept_head.len,
        .tail_start = kept_head.len + inner.len,
        .tail_starts_line = false,
        .omitted_bytes = 14_464,
    };
    const gap_body = try formatSnapshotWithLimit(alloc, gap_snapshot, null, 64 * 1024);
    defer alloc.free(gap_body);
    var gap_parsed = try std.json.parseFromSlice(std.json.Value, alloc, gap_body, .{});
    defer gap_parsed.deinit();
    const gap_delta = gap_parsed.value.object.get("output_delta").?.string;
    try std.testing.expect(std.mem.find(u8, gap_delta, "bytes truncated") == null);
    const gap_parts = try parseOmittedMarker(gap_delta);
    const expected_total: u64 = kept_head.len + 14_464 + kept_tail.len;
    try std.testing.expectEqual(expected_total, gap_parts.head.len + gap_parts.count + gap_parts.tail.len);
}

test "truncated shell snapshot preserves CR LF TAB while escaping terminal hazards" {
    const alloc = std.testing.allocator;
    const head_raw = "H1\r\nH2\t\x1b[31mRED\x1b[0m\x00AFTER\n";
    const tail_raw = "\nT1\t\x1b[32mGRN\x1b[0m\xc2\x9b\u{202e}\xffTAIL\r\n";
    const middle = try repeatForTest(alloc, "m", 4 * 1024);
    defer alloc.free(middle);
    const raw = try std.mem.concat(alloc, u8, &.{ head_raw, middle, tail_raw });
    defer alloc.free(raw);
    var snapshot = try testShellSnapshot(alloc, .{ .completed = .{ .exit_code = 0 } }, raw, false, "rooie-output:abc");
    defer snapshot.deinit(alloc);
    const body = try formatSnapshotWithLimit(alloc, snapshot, null, 1024);
    defer alloc.free(body);
    try std.testing.expect(body.len <= 1024);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, body, .{});
    defer parsed.deinit();
    const delta = parsed.value.object.get("output_delta").?.string;
    try std.testing.expect(std.mem.find(u8, delta, "\\x0a") == null);
    try std.testing.expect(std.mem.find(u8, delta, "\\x0d") == null);
    try std.testing.expect(std.mem.find(u8, delta, "\\x09") == null);
    try std.testing.expect(std.mem.startsWith(u8, delta, "H1\r\nH2\t\\x1b[31mRED\\x1b[0m\\x00AFTER\n"));
    try std.testing.expect(std.mem.endsWith(u8, delta, "\nT1\t\\x1b[32mGRN\\x1b[0m\\u{009b}\\u{202e}\\xffTAIL\r\n"));
    const parts = try parseOmittedMarker(delta);
    try std.testing.expect(std.mem.find(u8, parts.marker, "use full_output_handle") != null);
}
