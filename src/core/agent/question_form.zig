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
const elicitation = @import("../mcp/elicitation.zig");
const mrtr = @import("../mcp/mrtr.zig");
const question_prompt = @import("question_prompt.zig");
const types = @import("../shared/types.zig");

const Allocator = std.mem.Allocator;

pub const request_key = "\"questions\"";

pub const answer_limit_ms: i64 = 15 * 60 * 1000;

pub const max_message_bytes = 4096;
pub const max_title_bytes = 1024;

pub const max_request_bytes = @min((elicitation.Limits{}).max_request_bytes, (mrtr.Limits{}).max_json_bytes) - host_fields_bytes;
const host_fields_bytes = 4 * 1024;

pub const RequestError = Allocator.Error || error{
    QuestionsTooLong,
};

pub fn requestsJson(alloc: Allocator, entries: []const types.QuestionBatchEntry) RequestError![]u8 {
    for (entries) |entry| {
        if (entry.question.len > max_title_bytes) return error.QuestionsTooLong;
        for (entry.options) |option| if (option.label.len > max_title_bytes) return error.QuestionsTooLong;
    }
    const message = try messageText(alloc, entries);
    defer alloc.free(message);
    if (message.len > max_message_bytes) return error.QuestionsTooLong;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    writeRequests(&out.writer, message, entries) catch return error.OutOfMemory;
    if (out.written().len > max_request_bytes) return error.QuestionsTooLong;
    return out.toOwnedSlice();
}

fn writeJsonCompact(writer: *std.Io.Writer, value: []const u8) !void {
    try std.json.Stringify.value(value, .{}, writer);
}

fn writeRequests(writer: *std.Io.Writer, message: []const u8, entries: []const types.QuestionBatchEntry) !void {
    try writer.writeAll("{" ++ request_key ++ ":{\"method\":\"elicitation/create\",\"params\":{\"mode\":\"form\",\"message\":");
    try writeJsonCompact(writer, message);
    try writer.writeAll(",\"requestedSchema\":{\"type\":\"object\",\"properties\":{");
    for (entries, 1..) |entry, number| {
        if (number > 1) try writer.writeByte(',');
        try writeFieldName(writer, number);
        try writer.writeAll(":{\"type\":\"string\",\"title\":");
        try writeJsonCompact(writer, entry.question);
        try writer.writeAll(",\"oneOf\":[");
        for (entry.options) |option| {
            try writeChoice(writer, option.label);
            try writer.writeByte(',');
        }
        try writeChoice(writer, question_prompt.freeform_option_label);
        try writer.writeAll("]}");
    }
    try writer.writeAll("},\"required\":[");
    for (1..entries.len + 1) |number| {
        if (number > 1) try writer.writeByte(',');
        try writeFieldName(writer, number);
    }
    try writer.writeAll("]}}}}");
}

fn writeChoice(writer: *std.Io.Writer, label: []const u8) !void {
    try writer.writeAll("{\"const\":");
    try writeJsonCompact(writer, label);
    try writer.writeAll(",\"title\":");
    try writeJsonCompact(writer, label);
    try writer.writeByte('}');
}

fn writeFieldName(writer: *std.Io.Writer, number: usize) !void {
    try writer.print("\"answer_{d}\"", .{number});
}

fn messageText(alloc: Allocator, entries: []const types.QuestionBatchEntry) Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    writeMessage(&out.writer, entries) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn writeMessage(writer: *std.Io.Writer, entries: []const types.QuestionBatchEntry) std.Io.Writer.Error!void {
    for (entries, 1..) |entry, number| {
        if (number > 1) try writer.writeAll("\n\n");
        if (entries.len > 1) try writer.print("{d}. ", .{number});
        try writer.writeAll(entry.question);
        for (entry.options) |option| {
            const description = option.description orelse continue;
            try writer.print("\n- {s}: {s}", .{ option.label, description });
        }
    }
}

pub const Reply = union(enum) {
    answered: [][]u8,
    dismissed,
};

pub fn readReply(alloc: Allocator, entries: []const types.QuestionBatchEntry, reply_json: []const u8) (Allocator.Error || error{InvalidAnswer})!Reply {
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, reply_json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidAnswer,
    };
    defer parsed.deinit();
    const response = objectField(parsed.value, request_key[1 .. request_key.len - 1]) orelse return error.InvalidAnswer;
    const action = stringField(response, "action") orelse return error.InvalidAnswer;
    if (std.mem.eql(u8, action, "decline") or std.mem.eql(u8, action, "cancel")) return .dismissed;
    if (!std.mem.eql(u8, action, "accept")) return error.InvalidAnswer;
    const content = objectField(response, "content") orelse return error.InvalidAnswer;

    const answers = try alloc.alloc([]u8, entries.len);
    var filled: usize = 0;
    errdefer {
        for (answers[0..filled]) |answer| alloc.free(answer);
        alloc.free(answers);
    }
    var name_buffer: [32]u8 = undefined;
    while (filled < entries.len) : (filled += 1) {
        const name = std.fmt.bufPrint(&name_buffer, "answer_{d}", .{filled + 1}) catch return error.InvalidAnswer;
        const answer = stringField(content, name) orelse return error.InvalidAnswer;
        answers[filled] = try alloc.dupe(u8, answer);
    }
    return .{ .answered = answers };
}

fn objectField(value: std.json.Value, name: []const u8) ?std.json.Value {
    if (value != .object) return null;
    const field = value.object.get(name) orelse return null;
    return if (field == .object) field else null;
}

fn stringField(value: std.json.Value, name: []const u8) ?[]const u8 {
    if (value != .object) return null;
    const field = value.object.get(name) orelse return null;
    return if (field == .string) field.string else null;
}

const test_entries = [_]types.QuestionBatchEntry{
    .{ .question = "Which branch?", .options = &.{ .{ .label = "main", .description = "The release branch" }, .{ .label = "dev" } } },
    .{ .question = "Run the tests?", .options = &.{ .{ .label = "Yes" }, .{ .label = "No" } } },
};

test "the questions form is one required choice for each question, which the form rules accept" {
    const alloc = std.testing.allocator;
    const text = try requestsJson(alloc, &test_entries);
    defer alloc.free(text);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, text, .{});
    defer parsed.deinit();
    const params = parsed.value.object.get("questions").?.object.get("params").?;
    const params_json = try std.json.Stringify.valueAlloc(alloc, params, .{});
    defer alloc.free(params_json);
    var request = try elicitation.parseRequest(alloc, .modern_mcp, params_json, .{});
    defer request.deinit(alloc);
    try std.testing.expectEqual(elicitation.Mode.form, request.mode);
    try std.testing.expectEqualStrings("1. Which branch?\n- main: The release branch\n\n2. Run the tests?", request.message);
    var schema = try elicitation.parseFormSchema(alloc, .modern_mcp, request.requested_schema_json.?, .{});
    defer schema.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 2), schema.fields.len);
    try std.testing.expectEqualStrings("answer_1", schema.fields[0].name);
    try std.testing.expect(schema.fields[0].required);
    try std.testing.expectEqual(@as(usize, 3), schema.fields[0].choices.len);

    const answer = "{\"action\":\"accept\",\"content\":{\"answer_1\":\"dev\",\"answer_2\":\"Yes\"}}";
    _ = try elicitation.validateResponse(alloc, request, answer, .{});
    try std.testing.expectError(error.InvalidResponse, elicitation.validateResponse(alloc, request, "{\"action\":\"accept\",\"content\":{\"answer_1\":\"staging\",\"answer_2\":\"Yes\"}}", .{}));
}

test "questions as long as the form shows in full make a form the form rules accept, and a byte more is refused" {
    const alloc = std.testing.allocator;
    const title: [max_title_bytes]u8 = @splat('q');
    const description: [max_message_bytes - max_title_bytes - "\n- A: ".len]u8 = @splat('d');
    const fits = [_]types.QuestionBatchEntry{.{ .question = &title, .options = &.{ .{ .label = "A", .description = &description }, .{ .label = &title } } }};
    const text = try requestsJson(alloc, &fits);
    defer alloc.free(text);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, text, .{});
    defer parsed.deinit();
    const params_json = try std.json.Stringify.valueAlloc(alloc, parsed.value.object.get("questions").?.object.get("params").?, .{});
    defer alloc.free(params_json);
    var request = try elicitation.parseRequest(alloc, .modern_mcp, params_json, .{});
    defer request.deinit(alloc);
    try std.testing.expectEqual(@as(usize, max_message_bytes), request.message.len);
    try std.testing.expect(std.mem.endsWith(u8, request.message, &description));
    var schema = try elicitation.parseFormSchema(alloc, .modern_mcp, request.requested_schema_json.?, .{});
    defer schema.deinit(alloc);
    try std.testing.expectEqualStrings(&title, schema.fields[0].title.?);
    try std.testing.expectEqualStrings(&title, schema.fields[0].choices[1].title);

    const long: [max_title_bytes + 1]u8 = @splat('q');
    const longer_description: [description.len + 1]u8 = @splat('d');
    for ([_]types.QuestionBatchEntry{
        .{ .question = &long, .options = &.{ .{ .label = "A" }, .{ .label = "B" } } },
        .{ .question = "Which?", .options = &.{ .{ .label = &long }, .{ .label = "B" } } },
        .{ .question = &title, .options = &.{ .{ .label = "A", .description = &longer_description }, .{ .label = "B" } } },
    }) |entry| try std.testing.expectError(error.QuestionsTooLong, requestsJson(alloc, &.{entry}));
}

test "each question in the form offers Other" {
    const alloc = std.testing.allocator;
    const text = try requestsJson(alloc, &test_entries);
    defer alloc.free(text);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, text, .{});
    defer parsed.deinit();
    const properties = parsed.value.object.get("questions").?.object.get("params").?.object.get("requestedSchema").?.object.get("properties").?.object;
    for ([_][]const u8{ "answer_1", "answer_2" }, test_entries) |name, entry| {
        const choices = properties.get(name).?.object.get("oneOf").?.array.items;
        try std.testing.expectEqual(entry.options.len + 1, choices.len);
        const last = choices[choices.len - 1].object;
        try std.testing.expectEqualStrings("Other", last.get("const").?.string);
        try std.testing.expectEqualStrings("Other", last.get("title").?.string);
    }
}

test "Rooie's own form takes questions with words such as pin, token, or API key, which a server's form may not use" {
    const alloc = std.testing.allocator;
    const entries = [_]types.QuestionBatchEntry{.{
        .question = "Pin the zig version, or raise the token limit?",
        .options = &.{ .{ .label = "Pin it" }, .{ .label = "Raise the API key quota" } },
    }};
    const text = try requestsJson(alloc, &entries);
    defer alloc.free(text);
    const own_rules: elicitation.Limits = .{ .refuse_secret_fields = false };

    const requests = try mrtr.parseRequestJsonForWire(alloc, text, .modern_mcp, .{ .refuse_secret_fields = false });
    defer {
        for (requests) |*request| request.deinit(alloc);
        alloc.free(requests);
    }
    const request = requests[0].payload.elicitation_create;
    const projected = try elicitation.projectToAcpCreateParams(alloc, request, .{ .session = .{ .session_id = "s" } }, null, null, own_rules);
    defer alloc.free(projected);
    var projected_request = try elicitation.parseRequest(alloc, .acp, projected, own_rules);
    defer projected_request.deinit(alloc);
    const answer = "{\"action\":\"accept\",\"content\":{\"answer_1\":\"Pin it\"}}";
    try std.testing.expectEqual(elicitation.Action.accept, try elicitation.validateResponse(alloc, projected_request, answer, own_rules));
    const canonical = try elicitation.canonicalResponse(alloc, projected_request, answer, own_rules);
    alloc.free(canonical);

    try std.testing.expectError(error.InvalidInputRequired, mrtr.parseRequestJsonForWire(alloc, text, .modern_mcp, .{}));
    try std.testing.expectError(error.SecretField, elicitation.projectToAcpCreateParams(alloc, request, .{ .session = .{ .session_id = "s" } }, null, null, .{}));
}

test "the largest form a batch may make passes every limit on its way to an ACP client, and a byte more is refused" {
    const alloc = std.testing.allocator;
    const question_count = 11;
    const option_count = 6;
    var labels: [question_count][option_count][max_title_bytes]u8 = undefined;
    var options: [question_count][option_count]types.QuestionOption = undefined;
    var entries: [question_count]types.QuestionBatchEntry = undefined;
    for (&labels, &options, &entries, 0..) |*question_labels, *question_options, *entry, question| {
        for (question_labels, question_options, 0..) |*label, *option, index| {
            label.* = @splat('x');
            _ = try std.fmt.bufPrint(label[0..4], "{d:0>2}{d:0>2}", .{ question, index });
            option.* = .{ .label = label };
        }
        entry.* = .{ .question = "Which?", .options = question_options };
    }
    var full: std.Io.Writer.Allocating = .init(alloc);
    defer full.deinit();
    const full_message = try messageText(alloc, &entries);
    defer alloc.free(full_message);
    try writeRequests(&full.writer, full_message, &entries);
    var excess_label_bytes = (full.written().len - max_request_bytes + 1) / 2;
    var slot: usize = question_count * option_count;
    while (excess_label_bytes > 0) {
        slot -= 1;
        const option = &options[slot / option_count][slot % option_count];
        const cut = @min(excess_label_bytes, option.label.len - 4);
        option.label = option.label[0 .. option.label.len - cut];
        excess_label_bytes -= cut;
    }

    const text = try requestsJson(alloc, &entries);
    defer alloc.free(text);
    try std.testing.expect(text.len + 2 > max_request_bytes);
    const requests = try mrtr.parseRequestJsonForWire(alloc, text, .modern_mcp, .{ .refuse_secret_fields = false });
    defer {
        for (requests) |*request| request.deinit(alloc);
        alloc.free(requests);
    }
    const request = requests[0].payload.elicitation_create;
    const id: [256]u8 = @splat(0x01);
    const display_message = try std.mem.concat(alloc, u8, &.{ "rooie asks: ", request.message });
    defer alloc.free(display_message);
    const projected = try elicitation.projectToAcpCreateParams(alloc, request, .{ .session = .{ .session_id = &id, .tool_call_id = &id } }, null, display_message, .{ .refuse_secret_fields = false });
    alloc.free(projected);

    const option = &options[slot / option_count][slot % option_count];
    option.label = labels[slot / option_count][slot % option_count][0 .. option.label.len + 1];
    try std.testing.expectError(error.QuestionsTooLong, requestsJson(alloc, &entries));
}

test "a batch whose every question and label fits but whose form passes what a form request may carry is refused" {
    const alloc = std.testing.allocator;
    var labels: [12][6][1020]u8 = undefined;
    var options: [12][6]types.QuestionOption = undefined;
    var entries: [12]types.QuestionBatchEntry = undefined;
    for (&labels, &options, &entries, 0..) |*question_labels, *question_options, *entry, question| {
        for (question_labels, question_options, 0..) |*label, *option, index| {
            label.* = @splat('x');
            _ = try std.fmt.bufPrint(label[label.len - 4 ..], "{d:0>2}{d:0>2}", .{ question, index });
            option.* = .{ .label = label };
        }
        entry.* = .{ .question = "Which?", .options = question_options };
    }
    try std.testing.expectError(error.QuestionsTooLong, requestsJson(alloc, &entries));
}

test "a form's reply gives each answer in order, a decline or cancel dismisses, and a missing answer is an error" {
    const alloc = std.testing.allocator;
    const reply = try readReply(alloc, &test_entries, "{\"questions\":{\"action\":\"accept\",\"content\":{\"answer_2\":\"No\",\"answer_1\":\"main\"}}}");
    defer {
        for (reply.answered) |answer| alloc.free(answer);
        alloc.free(reply.answered);
    }
    try std.testing.expectEqualStrings("main", reply.answered[0]);
    try std.testing.expectEqualStrings("No", reply.answered[1]);
    for ([_][]const u8{ "decline", "cancel" }) |action| {
        const text = try std.fmt.allocPrint(alloc, "{{\"questions\":{{\"action\":\"{s}\"}}}}", .{action});
        defer alloc.free(text);
        try std.testing.expectEqual(Reply.dismissed, try readReply(alloc, &test_entries, text));
    }
    for ([_][]const u8{
        "{\"questions\":{\"action\":\"accept\",\"content\":{\"answer_1\":\"main\"}}}",
        "{\"questions\":{\"action\":\"accept\"}}",
        "{\"other\":{\"action\":\"accept\"}}",
        "{\"questions\":{\"action\":\"bogus\"}}",
        "{\"questions\":{\"action\":\"Decline\"}}",
        "{\"questions\":{\"action\":\"\"}}",
        "not json",
    }) |text| try std.testing.expectError(error.InvalidAnswer, readReply(alloc, &test_entries, text));
}
