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
const display_width = @import("display_width.zig");
const text_utils = @import("text_utils.zig");

const Allocator = std.mem.Allocator;
const max_published_error_bytes: usize = 1024;
const max_recovery_diagnostic_bytes: usize = 600;

pub fn formatSchemaDiagnostic(alloc: Allocator, detail: []const u8) !?[]u8 {
    if (detail.len == 0) return null;
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, detail, .{}) catch return null;
    defer parsed.deinit();
    const root = objectValue(parsed.value) orelse return null;
    const error_value = root.get("error") orelse return null;
    const error_object = objectValue(error_value) orelse return null;
    const message = stringField(error_object, "message");
    const param_path = if (error_object.get("param")) |param_value|
        try formatParamPath(alloc, param_value)
    else
        null;
    defer if (param_path) |path| alloc.free(path);
    const expected = stringField(error_object, "expected") orelse schemaKindAfter(message, "expected ");
    const received = stringField(error_object, "received") orelse schemaKindAfter(message, "received ");
    if (param_path == null and expected == null and received == null) return null;
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    var wrote = false;
    if (param_path) |path| {
        if (path.len > 0) {
            try out.writer.writeAll("path=");
            try appendSafeToken(&out.writer, path);
            wrote = true;
        }
    }
    if (expected) |kind| {
        if (kind.len > 0) {
            if (wrote) try out.writer.writeByte(' ');
            try out.writer.writeAll("expected=");
            try appendSafeToken(&out.writer, kind);
            wrote = true;
        }
    }
    if (received) |kind| {
        if (kind.len > 0) {
            if (wrote) try out.writer.writeByte(' ');
            try out.writer.writeAll("received=");
            try appendSafeToken(&out.writer, kind);
            wrote = true;
        }
    }
    if (!wrote) {
        out.deinit();
        return null;
    }
    return try out.toOwnedSlice();
}

pub fn formatHttpErrorMessage(alloc: Allocator, status: std.http.Status, detail: []const u8) ![]u8 {
    const status_code = @intFromEnum(status);
    const title = if (status_code == 401 or status_code == 403)
        "API access denied"
    else
        "API request failed";
    return formatHttpDiagnostic(alloc, status, detail, title, max_published_error_bytes);
}

pub fn formatHttpRecoveryDiagnostic(alloc: Allocator, status: std.http.Status, detail: []const u8) ![]u8 {
    return formatHttpDiagnostic(alloc, status, detail, null, max_recovery_diagnostic_bytes);
}

fn formatHttpDiagnostic(
    alloc: Allocator,
    status: std.http.Status,
    detail: []const u8,
    title: ?[]const u8,
    max_bytes: usize,
) ![]u8 {
    if (detail.len == 0) return std.fmt.allocPrint(alloc, "HTTP {d}", .{@intFromEnum(status)});
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, detail, .{}) catch
        return formatFallbackBounded(alloc, status, detail, max_bytes);
    defer parsed.deinit();
    const root = objectValue(parsed.value) orelse
        return formatFallbackBounded(alloc, status, detail, max_bytes);
    const error_value = root.get("error") orelse
        return formatFallbackBounded(alloc, status, detail, max_bytes);
    const error_object = objectValue(error_value) orelse
        return formatFallbackBounded(alloc, status, detail, max_bytes);
    const param_object = if (error_object.get("param")) |param_value| objectValue(param_value) else null;
    const code = stringField(error_object, "code") orelse
        stringField(error_object, "type") orelse
        if (param_object) |param| stringField(param, "name") else null;
    const message = stringField(error_object, "message") orelse if (param_object) |param| stringField(param, "message") else null;
    const provider = stringField(error_object, "provider") orelse providerFromGatewayMessage(message);
    const raw = try formatParsedHttpMessage(
        alloc,
        title,
        @intFromEnum(status),
        provider,
        code,
        message,
    );
    defer alloc.free(raw);
    return sanitizeExternalText(alloc, raw, max_bytes);
}

fn formatParsedHttpMessage(
    alloc: Allocator,
    title: ?[]const u8,
    status_code: u16,
    provider: ?[]const u8,
    code: ?[]const u8,
    message: ?[]const u8,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    if (title) |title_text| {
        try out.writer.print("{s} · ", .{title_text});
    }
    try out.writer.print("HTTP {d}", .{status_code});
    if (provider) |provider_text| {
        try out.writer.print(" · Provider: {s}", .{provider_text});
    }
    if (code) |code_text| {
        try out.writer.print(" · {s}", .{code_text});
        if (message) |message_text| {
            if (!std.mem.eql(u8, code_text, message_text)) {
                try out.writer.print(": {s}", .{message_text});
            }
        }
    } else if (message) |message_text| {
        try out.writer.print(" · {s}", .{message_text});
    }
    return out.toOwnedSlice();
}

const out_of_credits_codes = [_][]const u8{ "insufficient_quota", "credit_card_required", "insufficient_funds" };

pub fn namesOutOfCredits(alloc: Allocator, detail: []const u8) bool {
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, detail, .{}) catch return false;
    defer parsed.deinit();
    const root = objectValue(parsed.value) orelse return false;
    const error_object = objectValue(root.get("error") orelse return false) orelse return false;
    const code = stringField(error_object, "code") orelse stringField(error_object, "type") orelse return false;
    for (out_of_credits_codes) |known| {
        if (std.mem.eql(u8, code, known)) return true;
    }
    return false;
}

/// What an error body's message says when it gives no reason: nothing, or
/// only the words of HTTP 400 itself.
const no_cause_messages = [_][]const u8{ "", "Bad Request" };
/// The AI SDK names its error before the provider's message.
const sdk_error_prefix = "AI_APICallError:";

/// Whether an HTTP error body gives no reason for the refusal: a JSON body
/// whose `error.message` is missing or says only what the status does, or a
/// plain text body that says no more. Some providers refuse a request past
/// their context window this way.
pub fn namesNoCause(alloc: Allocator, detail: []const u8) bool {
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, detail, .{}) catch return saysOnlyTheStatus(detail);
    defer parsed.deinit();
    const root = objectValue(parsed.value) orelse return false;
    const error_object = objectValue(root.get("error") orelse return false) orelse return false;
    return saysOnlyTheStatus(stringField(error_object, "message") orelse "");
}

/// Whether `message` says nothing more than HTTP 400 itself, once the AI
/// SDK's name for its error is off.
fn saysOnlyTheStatus(message: []const u8) bool {
    var text = std.mem.trim(u8, message, " \t\r\n");
    if (std.mem.startsWith(u8, text, sdk_error_prefix)) text = std.mem.trim(u8, text[sdk_error_prefix.len..], " \t\r\n");
    for (no_cause_messages) |bare| {
        if (std.ascii.eqlIgnoreCase(text, bare)) return true;
    }
    return false;
}

pub fn formatMarkedLine(alloc: Allocator, marker_prefix: []const u8, message: []const u8, cols: u16) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    const safe_cols = @max(@as(usize, cols), 1);
    const prefix_width = display_width.visibleWidth(marker_prefix);
    const continuation_width = @max(prefix_width, 1);
    const continuation_indent = try alloc.alloc(u8, continuation_width);
    defer alloc.free(continuation_indent);
    @memset(continuation_indent, ' ');
    var remaining = message;
    var first = true;
    while (remaining.len > 0) {
        const prefix = if (first) marker_prefix else continuation_indent;
        const available = if (safe_cols > display_width.visibleWidth(prefix))
            safe_cols - display_width.visibleWidth(prefix)
        else
            1;
        var chunk = wrapCut(remaining, available);
        if (chunk.len == 0) {
            const rune = display_width.decodeNextRune(remaining, 0);
            chunk = remaining[0..@max(rune.len, 1)];
        }
        if (!first) try out.append(alloc, '\n');
        try out.appendSlice(alloc, prefix);
        try out.appendSlice(alloc, chunk);
        remaining = trimBreakWhitespace(remaining[chunk.len..]);
        first = false;
    }
    if (message.len == 0) try out.appendSlice(alloc, marker_prefix);
    return try out.toOwnedSlice(alloc);
}

fn formatFallbackBounded(
    alloc: Allocator,
    status: std.http.Status,
    detail: []const u8,
    max_bytes: usize,
) ![]u8 {
    if (detail.len == 0) return std.fmt.allocPrint(alloc, "HTTP {d}", .{@intFromEnum(status)});
    const raw = try std.fmt.allocPrint(alloc, "HTTP {d}: {s}", .{ @intFromEnum(status), detail });
    defer alloc.free(raw);
    return sanitizeExternalText(alloc, raw, max_bytes);
}

fn sanitizeExternalText(alloc: Allocator, raw: []const u8, max_bytes: usize) ![]u8 {
    const masked = try text_utils.maskSecrets(alloc, raw);
    defer if (masked.ptr != raw.ptr) alloc.free(masked);
    const encoded = try text_utils.encodeTerminalSafe(alloc, masked, max_bytes);
    return encoded.bytes;
}

fn objectValue(value: std.json.Value) ?std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => null,
    };
}

fn stringField(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

fn formatParamPath(alloc: Allocator, value: std.json.Value) !?[]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    if (!try writeParamPath(&out.writer, value)) {
        out.deinit();
        return null;
    }
    return try out.toOwnedSlice();
}

fn writeParamPath(writer: *std.Io.Writer, value: std.json.Value) !bool {
    switch (value) {
        .string => |text| {
            if (text.len == 0) return false;
            try appendSafeToken(writer, text);
            return true;
        },
        .array => |array| {
            if (array.items.len == 0) return false;
            for (array.items, 0..) |item, i| {
                if (i > 0) try writer.writeByte('.');
                switch (item) {
                    .string => |text| try appendSafeToken(writer, text),
                    .integer => |number| try writer.print("{d}", .{number}),
                    .number_string => |raw| try appendSafeToken(writer, raw),
                    .object => |object| {
                        if (object.get("path")) |path| {
                            if (!try writeParamPath(writer, path)) try writer.writeAll("object");
                        } else if (object.get("param")) |param| {
                            if (!try writeParamPath(writer, param)) try writer.writeAll("object");
                        } else {
                            try writer.writeAll("object");
                        }
                    },
                    else => try writer.writeAll(jsonKindName(item)),
                }
            }
            return true;
        },
        .object => |object| {
            if (object.get("path")) |path| return writeParamPath(writer, path);
            if (object.get("param")) |param| return writeParamPath(writer, param);
            return false;
        },
        else => return false,
    }
}

fn schemaKindAfter(message: ?[]const u8, marker: []const u8) ?[]const u8 {
    const text = message orelse return null;
    const marker_index = std.mem.indexOf(u8, text, marker) orelse return null;
    var start = marker_index + marker.len;
    while (start < text.len and (text[start] == ' ' or text[start] == '\'' or text[start] == '"' or text[start] == '`')) : (start += 1) {}
    var end = start;
    while (end < text.len) : (end += 1) {
        switch (text[end]) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '-' => {},
            else => break,
        }
    }
    if (end == start) return null;
    return text[start..end];
}

fn appendSafeToken(writer: *std.Io.Writer, raw: []const u8) !void {
    var wrote = false;
    var last_was_underscore = false;
    for (raw) |c| {
        switch (c) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '-', '.', '[', ']' => {
                try writer.writeByte(c);
                wrote = true;
                last_was_underscore = c == '_';
            },
            else => {
                if (!last_was_underscore) {
                    try writer.writeByte('_');
                    wrote = true;
                    last_was_underscore = true;
                }
            },
        }
    }
    if (!wrote) try writer.writeAll("unknown");
}

fn jsonKindName(value: std.json.Value) []const u8 {
    return switch (value) {
        .null => "null",
        .bool => "bool",
        .integer, .float, .number_string => "number",
        .string => "string",
        .array => "array",
        .object => "object",
    };
}

fn providerFromGatewayMessage(message: ?[]const u8) ?[]const u8 {
    const text = message orelse return null;
    const marker = "Providers considered: ";
    const start = std.mem.indexOf(u8, text, marker) orelse return null;
    const provider_text = trimBreakWhitespace(text[start + marker.len ..]);
    var end: usize = 0;
    while (end < provider_text.len) : (end += 1) {
        switch (provider_text[end]) {
            '.', '\n', '\r', '\t' => break,
            else => {},
        }
    }
    if (end == 0) return null;
    return provider_text[0..end];
}

fn wrapCut(text: []const u8, max_width: usize) []const u8 {
    const prefix = display_width.prefixByWidth(text, max_width);
    if (prefix.len == text.len) return prefix;
    var last_space: ?usize = null;
    var index: usize = 0;
    while (index < prefix.len) {
        const rune = display_width.decodeNextRune(prefix, index);
        if (prefix[index] == ' ' or prefix[index] == '\t') last_space = index;
        index += @max(rune.len, 1);
    }
    if (last_space) |space_index| {
        if (space_index > 0) return text[0..space_index];
    }
    return prefix;
}

fn trimBreakWhitespace(text: []const u8) []const u8 {
    var index: usize = 0;
    while (index < text.len and (text[index] == ' ' or text[index] == '\t')) : (index += 1) {}
    return text[index..];
}

test "namesNoCause reads only a refusal that gives no reason" {
    const alloc = std.testing.allocator;
    try std.testing.expect(namesNoCause(alloc,
        \\{"error":{"message":"Bad Request","type":"AI_APICallError","param":{"statusCode":400}}}
    ));
    try std.testing.expect(namesNoCause(alloc,
        \\{"error":{"message":"AI_APICallError: Bad Request"}}
    ));
    try std.testing.expect(namesNoCause(alloc,
        \\{"error":{"type":"invalid_request_error"}}
    ));
    try std.testing.expect(namesNoCause(alloc,
        \\{"error":{"message":"  "}}
    ));
    try std.testing.expect(namesNoCause(alloc, "Bad Request"));
    try std.testing.expect(namesNoCause(alloc, " bad request\n"));
    try std.testing.expect(namesNoCause(alloc, "AI_APICallError: Bad Request"));
    try std.testing.expect(namesNoCause(alloc, ""));
    try std.testing.expect(!namesNoCause(alloc,
        \\{"error":{"message":"refused for the test"}}
    ));
    try std.testing.expect(!namesNoCause(alloc,
        \\{"error":{"message":"Bad Request: invalid tool schema"}}
    ));
    try std.testing.expect(!namesNoCause(alloc, "Bad Request: prompt has an unsupported part"));
    try std.testing.expect(!namesNoCause(alloc, "<html><body>400 Bad Request</body></html>"));
    try std.testing.expect(!namesNoCause(alloc, "\"Bad Request\""));
    try std.testing.expect(!namesNoCause(alloc,
        \\{"error":"Bad Request"}
    ));
}

test "namesOutOfCredits reads only credits and quota codes" {
    const alloc = std.testing.allocator;
    try std.testing.expect(namesOutOfCredits(alloc,
        \\{"error":{"code":"credit_card_required","message":"Buy credits to use AI Gateway."}}
    ));
    try std.testing.expect(namesOutOfCredits(alloc,
        \\{"error":{"message":"AI Gateway requires a positive credit balance.","type":"insufficient_funds"}}
    ));
    try std.testing.expect(namesOutOfCredits(alloc,
        \\{"error":{"type":"insufficient_quota","message":"You exceeded your current quota."}}
    ));
    try std.testing.expect(!namesOutOfCredits(alloc,
        \\{"error":{"code":"invalid_api_key","message":"Bad key."}}
    ));
    try std.testing.expect(!namesOutOfCredits(alloc, "credit_card_required"));
    try std.testing.expect(!namesOutOfCredits(alloc, ""));
}
