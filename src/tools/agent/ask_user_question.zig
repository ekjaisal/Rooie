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
const question_answer = @import("../../core/agent/question_answer.zig");
const question_form = @import("../../core/agent/question_form.zig");
const question_prompt = @import("../../core/agent/question_prompt.zig");
const core_types = @import("../../core/shared/types.zig");
const text_utils = @import("../../core/shared/text_utils.zig");
const tool_dispatch = @import("../../core/tooling/tool_dispatch.zig");

const Allocator = std.mem.Allocator;

const whitespace = " \t\r\n";
const legacy_permission_request_sentinel =
    "(ask_user_question: permission_request_id is no longer supported; use the safety review advice to choose a different action)";

pub const cancel_sentinel = "(user cancelled the question)";
pub const no_answer_route_text = "ask_user_question is not available in this run: no person or parent can answer a question here. Do not call it again. Decide from your task, or end your turn and ask your question in plain text in your final reply.";
pub const timed_out_text = "The user did not answer your question in time. Decide from your task, or end your turn and ask your question in plain text in your final reply.";
pub const too_long_text = std.fmt.comptimePrint(
    "Your questions are too long to show the user in full, so Rooie did not ask them. Ask again with fewer or shorter questions: each question and option label at most {d} bytes, and all questions with their option descriptions at most {d} bytes.",
    .{ question_form.max_title_bytes, question_form.max_message_bytes },
);
pub const not_available_sentinel = no_answer_route_text;

const invalid_args_sentinel = "(ask_user_question: invalid arguments; provide {questions})";
const question_fields = [_][]const u8{ "question", "options" };
const option_fields = [_][]const u8{ "label", "description" };
const batch_fields = [_][]const u8{"questions"};

const QuestionBatchParseError = Allocator.Error || error{
    InvalidArguments,
    MissingQuestions,
    QuestionsNotArray,
    QuestionCount,
    QuestionNotObject,
    MissingQuestionText,
    QuestionTextNotString,
    EmptyQuestionText,
    MissingOptions,
    OptionsNotArray,
    OptionCount,
    OptionNotObject,
    MissingOptionLabel,
    OptionLabelNotString,
    EmptyOptionLabel,
    DuplicateOptionLabel,
};

pub const Input = struct {
    args_json: []u8,
    pub fn deinit(self: *Input, alloc: Allocator) void {
        alloc.free(self.args_json);
        self.* = .{ .args_json = &.{} };
    }
};

pub const Requester = struct {
    ctx: ?*anyopaque,
    response_alloc: Allocator,
    request: tool_dispatch.AskQuestionBatchFn,
};

pub fn decode(ctx: tool_dispatch.DispatchContext, args_json: []const u8) tool_dispatch.DispatchError!tool_dispatch.DecodeResult {
    const input = try ctx.allocator.create(Input);
    errdefer ctx.allocator.destroy(input);
    input.* = .{ .args_json = try ctx.allocator.dupe(u8, args_json) };
    errdefer input.deinit(ctx.allocator);
    return .{ .input = .{ .ptr = input, .deinit_fn = inputDeinit } };
}

fn inputDeinit(ptr: *anyopaque, alloc: Allocator) void {
    const input: *Input = @ptrCast(@alignCast(ptr));
    input.deinit(alloc);
    alloc.destroy(input);
}

fn canAsk(ctx: tool_dispatch.DispatchContext) bool {
    return ctx.ask_question_batch != null;
}

pub fn validate(
    ctx: tool_dispatch.DispatchContext,
    erased: tool_dispatch.ToolInput,
) tool_dispatch.DispatchError!?[]u8 {
    if (!canAsk(ctx)) return null;
    const input = erased.as(Input);
    var parsed = std.json.parseFromSlice(std.json.Value, ctx.allocator, input.args_json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    if (parsed.value.object.get("permission_request_id") != null) {
        return try ctx.allocator.dupe(u8, legacy_permission_request_sentinel);
    }
    const unknown = findUnknownFields(parsed.value.object);
    if (unknown.count == 0) return null;
    return try unknownFieldsText(ctx.allocator, &unknown);
}

const max_named_places = 8;

const ParsePosition = struct {
    question: usize = 0,
    option: usize = 0,
};

const PlaceUnknownFields = struct {
    names: FieldNames,
    position: ParsePosition = .{},
};

const UnknownFields = struct {
    places: [max_named_places]PlaceUnknownFields = undefined,
    count: usize = 0,
    fn add(self: *UnknownFields, names: FieldNames, position: ParsePosition) void {
        if (names.count == 0) return;
        if (self.count < max_named_places) self.places[self.count] = .{ .names = names, .position = position };
        self.count += 1;
    }
    fn named(self: *const UnknownFields) []const PlaceUnknownFields {
        return self.places[0..@min(self.count, max_named_places)];
    }
};

const max_named_fields = 8;

const FieldNames = struct {
    names: [max_named_fields][]const u8 = undefined,
    count: usize = 0,
    fn add(self: *FieldNames, name: []const u8) void {
        if (self.count < max_named_fields) self.names[self.count] = name;
        self.count += 1;
    }
    fn named(self: *const FieldNames) []const []const u8 {
        return self.names[0..@min(self.count, max_named_fields)];
    }
    fn unnamedCount(self: *const FieldNames) usize {
        return self.count - self.named().len;
    }
    fn hasNoText(self: *const FieldNames) []const u8 {
        return if (self.count == 1) "has no field" else "has no fields";
    }
    pub fn format(self: FieldNames, out: *std.Io.Writer) std.Io.Writer.Error!void {
        for (self.named(), 0..) |name, index| {
            if (index > 0) try out.writeAll(", ");
            try out.print("{f}", .{std.json.fmt(name, .{})});
        }
        if (self.unnamedCount() > 0) try out.print(", and {d} more", .{self.unnamedCount()});
    }
};

fn unknownFields(args: std.json.ObjectMap, fields: []const []const u8) FieldNames {
    var unknown: FieldNames = .{};
    var entries = args.iterator();
    while (entries.next()) |entry| {
        if (entry.value_ptr.* == .null or nameIn(entry.key_ptr.*, fields)) continue;
        unknown.add(entry.key_ptr.*);
    }
    return unknown;
}

fn nameIn(name: []const u8, names: []const []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, name, candidate)) return true;
    }
    return false;
}

fn findUnknownFields(args: std.json.ObjectMap) UnknownFields {
    var unknown: UnknownFields = .{};
    unknown.add(unknownFields(args, &batch_fields), .{});
    const questions_value = args.get("questions") orelse return unknown;
    if (questions_value != .array) return unknown;
    for (questions_value.array.items, 1..) |question, question_number| {
        if (question != .object) continue;
        unknown.add(unknownFields(question.object, &question_fields), .{ .question = question_number });
        const options_value = question.object.get("options") orelse continue;
        if (options_value != .array) continue;
        for (options_value.array.items, 1..) |option, option_number| {
            if (option != .object) continue;
            unknown.add(unknownFields(option.object, &option_fields), .{ .question = question_number, .option = option_number });
        }
    }
    return unknown;
}

fn fieldList(comptime names: []const []const u8) []const u8 {
    var list: []const u8 = "";
    for (names, 0..) |name, index| list = list ++ (if (index == 0) "" else ", ") ++ name;
    return list;
}

fn unknownFieldsText(alloc: Allocator, unknown: *const UnknownFields) Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    writeUnknownFields(&out.writer, unknown) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn writeUnknownFields(out: *std.Io.Writer, unknown: *const UnknownFields) std.Io.Writer.Error!void {
    try out.writeAll("ask_user_question");
    for (unknown.named(), 0..) |place, index| {
        if (index > 0) try out.writeByte(';');
        try writePlaceUnknownFields(out, place);
    }
    const unnamed = unknown.count - unknown.named().len;
    if (unnamed == 1) try out.writeAll("; and 1 more question or option has fields it does not take");
    if (unnamed > 1) try out.print("; and {d} more questions or options have fields they do not take", .{unnamed});
}

fn writePlaceUnknownFields(out: *std.Io.Writer, place: PlaceUnknownFields) std.Io.Writer.Error!void {
    const position = place.position;
    if (position.option > 0) {
        return out.print(" question {d}, option {d} {s} {f}; its fields are {s}", .{
            position.question, position.option, place.names.hasNoText(), place.names, comptime fieldList(&option_fields),
        });
    }
    if (position.question > 0) {
        return out.print(" question {d} {s} {f}; its fields are {s}", .{
            position.question, place.names.hasNoText(), place.names, comptime fieldList(&question_fields),
        });
    }
    return out.print(" {s} {f}; its fields are {s}", .{ place.names.hasNoText(), place.names, comptime fieldList(&batch_fields) });
}

pub fn call(ctx: tool_dispatch.DispatchContext, erased: tool_dispatch.ToolInput) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    if (!canAsk(ctx)) {
        return .{ .failure = try ctx.allocator.dupe(u8, no_answer_route_text) };
    }
    const request = ctx.ask_question_batch.?;
    const input = erased.as(Input);
    const output = executeWithRequester(ctx.allocator, input.args_json, .{
        .ctx = ctx.ask_question_ctx,
        .response_alloc = ctx.allocator,
        .request = request,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QuestionTimedOut => return .{ .failure = try ctx.allocator.dupe(u8, timed_out_text) },
        error.QuestionsTooLong => return .{ .failure = try ctx.allocator.dupe(u8, too_long_text) },
        else => return .{ .failure = try std.fmt.allocPrint(ctx.allocator, "ask_user_question failed: {s}", .{@errorName(err)}) },
    };
    return .{ .success = output };
}

pub fn executeWithRequester(result_alloc: Allocator, args_json: []const u8, requester: Requester) ![]u8 {
    var parse_arena_state = std.heap.ArenaAllocator.init(result_alloc);
    defer parse_arena_state.deinit();
    const parse_arena = parse_arena_state.allocator();
    const entries = parseQuestionBatch(parse_arena, args_json) catch |err| return invalidArgsBody(result_alloc, err);
    const answers_opt = try requester.request(requester.ctx, requester.response_alloc, entries);
    if (answers_opt) |answers| {
        defer freeAnswers(requester.response_alloc, answers);
        return question_answer.encodeJson(result_alloc, entries, answers);
    }
    return result_alloc.dupe(u8, cancel_sentinel);
}

fn parseQuestionBatch(arena: Allocator, args_json: []const u8) QuestionBatchParseError![]const core_types.QuestionBatchEntry {
    var parsed = std.json.parseFromSlice(std.json.Value, arena, args_json, .{}) catch {
        return error.InvalidArguments;
    };
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidArguments;
    const args = parsed.value.object;
    const questions_value = args.get("questions") orelse return error.MissingQuestions;
    if (questions_value != .array) return error.QuestionsNotArray;
    const questions_arr = questions_value.array;
    if (questions_arr.items.len < 1 or questions_arr.items.len > 4) return error.QuestionCount;
    var entries_buf: std.ArrayList(core_types.QuestionBatchEntry) = .empty;
    try entries_buf.ensureTotalCapacity(arena, questions_arr.items.len);
    for (questions_arr.items) |q_item| {
        if (q_item != .object) return error.QuestionNotObject;
        const question_value = q_item.object.get("question") orelse return error.MissingQuestionText;
        if (question_value != .string) return error.QuestionTextNotString;
        const question_trimmed = std.mem.trim(u8, question_value.string, whitespace);
        if (question_trimmed.len == 0) return error.EmptyQuestionText;
        const question_safe = try dupeTerminalSafeQuestionText(arena, question_trimmed);
        const options_value = q_item.object.get("options") orelse return error.MissingOptions;
        if (options_value != .array) return error.OptionsNotArray;
        const options_arr = options_value.array;
        if (options_arr.items.len < 2 or options_arr.items.len > 6) return error.OptionCount;
        var options_buf: std.ArrayList(core_types.QuestionOption) = .empty;
        try options_buf.ensureTotalCapacity(arena, options_arr.items.len);
        var saw_freeform_label = false;
        for (options_arr.items) |item| {
            if (item != .object) return error.OptionNotObject;
            const label_value = item.object.get("label") orelse return error.MissingOptionLabel;
            if (label_value != .string) return error.OptionLabelNotString;
            const label_trimmed = std.mem.trim(u8, label_value.string, whitespace);
            if (label_trimmed.len == 0) return error.EmptyOptionLabel;
            const label_safe = try dupeTerminalSafeQuestionText(arena, label_trimmed);
            if (std.ascii.eqlIgnoreCase(label_safe, question_prompt.freeform_option_label)) {
                if (saw_freeform_label) return error.DuplicateOptionLabel;
                saw_freeform_label = true;
                continue;
            }
            for (options_buf.items) |existing| {
                if (std.ascii.eqlIgnoreCase(existing.label, label_safe)) return error.DuplicateOptionLabel;
            }
            var desc_slice: ?[]const u8 = null;
            if (item.object.get("description")) |desc_value| {
                if (desc_value == .string) {
                    const trimmed_desc = std.mem.trim(u8, desc_value.string, whitespace);
                    if (trimmed_desc.len > 0) desc_slice = try dupeTerminalSafeQuestionText(arena, trimmed_desc);
                }
            }
            options_buf.appendAssumeCapacity(.{
                .label = label_safe,
                .description = desc_slice,
            });
        }
        entries_buf.appendAssumeCapacity(.{
            .question = question_safe,
            .options = try options_buf.toOwnedSlice(arena),
        });
    }
    return entries_buf.toOwnedSlice(arena);
}

fn dupeTerminalSafeQuestionText(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (text_utils.isTerminalSafe(text)) return arena.dupe(u8, text);
    const encoded = try text_utils.encodeTerminalSafeInline(arena, text, std.math.maxInt(usize));
    return encoded.bytes;
}

fn invalidArgsBody(alloc: Allocator, err: QuestionBatchParseError) Allocator.Error![]u8 {
    const body = switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidArguments => invalid_args_sentinel,
        error.MissingQuestions => "(ask_user_question: missing required array \"questions\")",
        error.QuestionsNotArray => "(ask_user_question: \"questions\" must be an array)",
        error.QuestionCount => "(ask_user_question: provide 1 to 4 questions)",
        error.QuestionNotObject => "(ask_user_question: each question must be an object with a \"question\" and \"options\")",
        error.MissingQuestionText => "(ask_user_question: each question requires a \"question\" string)",
        error.QuestionTextNotString => "(ask_user_question: question \"question\" must be a string)",
        error.EmptyQuestionText => "(ask_user_question: question text must not be empty)",
        error.MissingOptions => "(ask_user_question: each question requires an \"options\" array)",
        error.OptionsNotArray => "(ask_user_question: \"options\" must be an array)",
        error.OptionCount => "(ask_user_question: provide 2 to 6 options per question)",
        error.OptionNotObject => "(ask_user_question: each option must be an object with a \"label\")",
        error.MissingOptionLabel => "(ask_user_question: each option requires a \"label\" string)",
        error.OptionLabelNotString => "(ask_user_question: option \"label\" must be a string)",
        error.EmptyOptionLabel => "(ask_user_question: option labels must not be empty)",
        error.DuplicateOptionLabel => "(ask_user_question: option labels must be unique within a question)",
    };
    return alloc.dupe(u8, body);
}

fn freeAnswers(alloc: Allocator, answers: [][]u8) void {
    for (answers) |answer| alloc.free(answer);
    alloc.free(answers);
}

pub fn readsOnly(_: tool_dispatch.ToolInput) bool {
    return true;
}

pub fn isIrreversible(_: tool_dispatch.ToolInput) bool {
    return false;
}

fn requesterCancel(_: ?*anyopaque, _: Allocator, _: []const core_types.QuestionBatchEntry) anyerror!?[][]u8 {
    return null;
}

const FakeRequester = struct {
    called: bool = false,
    saw_trimmed: bool = false,
    fn request(raw_ctx: ?*anyopaque, alloc: Allocator, entries: []const core_types.QuestionBatchEntry) anyerror!?[][]u8 {
        const self: *FakeRequester = @ptrCast(@alignCast(raw_ctx.?));
        self.called = true;
        if (entries.len == 1 and
            std.mem.eql(u8, entries[0].question, "Choose?") and
            entries[0].options.len == 2 and
            std.mem.eql(u8, entries[0].options[0].label, "Yes") and
            entries[0].options[0].description != null and
            std.mem.eql(u8, entries[0].options[0].description.?, "Go ahead") and
            entries[0].options[1].description == null)
        {
            self.saw_trimmed = true;
        }
        const answers = try alloc.alloc([]u8, entries.len);
        errdefer alloc.free(answers);
        var filled: usize = 0;
        errdefer {
            var i: usize = 0;
            while (i < filled) : (i += 1) alloc.free(answers[i]);
        }
        while (filled < entries.len) : (filled += 1) {
            answers[filled] = try alloc.dupe(u8, entries[filled].options[0].label);
        }
        return answers;
    }
};

const TerminalSafeRequester = struct {
    called: bool = false,
    saw_terminal_safe: bool = false,
    fn request(raw_ctx: ?*anyopaque, alloc: Allocator, entries: []const core_types.QuestionBatchEntry) anyerror!?[][]u8 {
        const self: *TerminalSafeRequester = @ptrCast(@alignCast(raw_ctx.?));
        self.called = true;
        if (entries.len == 1 and
            std.mem.eql(u8, entries[0].question, "Q \\x1b[31m?") and
            entries[0].options.len == 2 and
            std.mem.eql(u8, entries[0].options[0].label, "Alpha Fake") and
            entries[0].options[0].description != null and
            std.mem.eql(u8, entries[0].options[0].description.?, "Desc Gap") and
            std.mem.eql(u8, entries[0].options[1].label, "\\x1b[31mRed\\x1b[0m"))
        {
            self.saw_terminal_safe = true;
        }
        const answers = try alloc.alloc([]u8, entries.len);
        errdefer alloc.free(answers);
        var filled: usize = 0;
        errdefer {
            var i: usize = 0;
            while (i < filled) : (i += 1) alloc.free(answers[i]);
        }
        while (filled < entries.len) : (filled += 1) {
            answers[filled] = try alloc.dupe(u8, entries[filled].options[0].label);
        }
        return answers;
    }
};

fn expectRequesterOutput(args_json: []const u8, expected: []const u8) !void {
    const alloc = std.testing.allocator;
    var fake = FakeRequester{};
    const output = try executeWithRequester(alloc, args_json, .{
        .ctx = &fake,
        .response_alloc = alloc,
        .request = FakeRequester.request,
    });
    defer alloc.free(output);
    try std.testing.expectEqualStrings(expected, output);
}

test "ask_user_question with no one to answer fails before parsing and says what to do instead" {
    const alloc = std.testing.allocator;
    const cases = [_][]const u8{
        "not-json",
        "{\"questions\":[{\"question\":\"Proceed?\",\"options\":[{\"label\":\"Yes\"},{\"label\":\"No\"}]}],\"multiSelect\":true}",
        "{\"questions\":[{\"question\":\"Proceed?\",\"options\":[{\"label\":\"Yes\"},{\"label\":\"No\"}]}],\"permission_request_id\":\"p1\"}",
    };
    for (cases) |args_json| {
        const decoded = try decode(.{ .allocator = alloc }, args_json);
        const input = switch (decoded) {
            .failure => |body| {
                alloc.free(body);
                return error.TestExpectedEqual;
            },
            .input => |owned| owned,
        };
        defer input.deinit(alloc);
        const ctx: tool_dispatch.DispatchContext = .{ .allocator = alloc };
        try std.testing.expectEqual(@as(?[]u8, null), try validate(ctx, input));
        const result = try call(ctx, input);
        defer result.deinit(alloc);
        switch (result) {
            .failure => |body| try std.testing.expectEqualStrings(no_answer_route_text, body),
            else => return error.TestExpectedEqual,
        }
    }
}

test "ask_user_question with no one to answer names unsupported fields only when someone can answer" {
    const alloc = std.testing.allocator;
    const args_json = "{\"questions\":[{\"question\":\"Proceed?\",\"options\":[{\"label\":\"Yes\"},{\"label\":\"No\"}]}],\"multiSelect\":true}";
    const decoded = try decode(.{ .allocator = alloc }, args_json);
    const input = switch (decoded) {
        .failure => |body| {
            alloc.free(body);
            return error.TestExpectedEqual;
        },
        .input => |owned| owned,
    };
    defer input.deinit(alloc);
    const reason = (try validate(.{ .allocator = alloc, .ask_question_batch = requesterCancel }, input)) orelse
        return error.TestExpectedRefusal;
    defer alloc.free(reason);
    try std.testing.expectEqualStrings(
        "ask_user_question has no field \"multiSelect\"; its fields are questions",
        reason,
    );
}

test "ask_user_question reads a timeout and a too-long form as their own errors" {
    const alloc = std.testing.allocator;
    const Late = struct {
        fn request(_: ?*anyopaque, _: Allocator, _: []const core_types.QuestionBatchEntry) anyerror!?[][]u8 {
            return error.QuestionTimedOut;
        }
    };
    const TooLong = struct {
        fn request(_: ?*anyopaque, _: Allocator, _: []const core_types.QuestionBatchEntry) anyerror!?[][]u8 {
            return error.QuestionsTooLong;
        }
    };
    const args_json = "{\"questions\":[{\"question\":\"Continue?\",\"options\":[{\"label\":\"Yes\"},{\"label\":\"No\"}]}]}";
    const cases = [_]struct { request: tool_dispatch.AskQuestionBatchFn, says: []const u8 }{
        .{ .request = Late.request, .says = timed_out_text },
        .{ .request = TooLong.request, .says = too_long_text },
    };
    for (cases) |case| {
        const decoded = try decode(.{ .allocator = alloc }, args_json);
        const input = switch (decoded) {
            .failure => |body| {
                alloc.free(body);
                return error.TestExpectedEqual;
            },
            .input => |owned| owned,
        };
        defer input.deinit(alloc);
        const result = try call(.{ .allocator = alloc, .ask_question_batch = case.request }, input);
        defer result.deinit(alloc);
        switch (result) {
            .failure => |body| try std.testing.expectEqualStrings(case.says, body),
            else => return error.TestExpectedEqual,
        }
    }
}

test "ask_user_question leaves the Other row to the prompt" {
    const alloc = std.testing.allocator;
    const OnlyKnown = struct {
        fn request(_: ?*anyopaque, answer_alloc: Allocator, entries: []const core_types.QuestionBatchEntry) anyerror!?[][]u8 {
            if (entries.len != 1 or entries[0].options.len != 1) return error.TestUnexpectedResult;
            if (!std.mem.eql(u8, entries[0].options[0].label, "Yes")) return error.TestUnexpectedResult;
            const answers = try answer_alloc.alloc([]u8, 1);
            errdefer answer_alloc.free(answers);
            answers[0] = try answer_alloc.dupe(u8, "Other");
            return answers;
        }
    };
    const output = try executeWithRequester(
        alloc,
        "{\"questions\":[{\"question\":\"Proceed?\",\"options\":[{\"label\":\"Yes\"},{\"label\":\"Other\"}]}]}",
        .{ .ctx = null, .response_alloc = alloc, .request = OnlyKnown.request },
    );
    defer alloc.free(output);
    try std.testing.expectEqualStrings("[{\"question\":\"Proceed?\",\"answer\":\"Other\"}]", output);
}
