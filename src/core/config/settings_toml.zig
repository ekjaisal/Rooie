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

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const ParseError = Allocator.Error || error{
    InvalidToml,
    InvalidSettingsShape,
};

pub const Parsed = struct {
    arena: std.heap.ArenaAllocator,
    value: std.json.Value,
    pub fn deinit(self: *Parsed) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

const max_path_segments = 16;

const Statement = struct {
    path: []const []const u8,
    value_start: usize,
    value_end: usize,
    line_start: usize,
    line_end: usize,
    section_index: usize,
};

const Section = struct {
    path: []const []const u8,
    explicit: bool,
    header_start: ?usize,
    header_end: ?usize,
    section_end: usize,
};

const Document = struct {
    root: std.json.ObjectMap,
    statements: []Statement,
    sections: []Section,
};

const Parser = struct {
    arena: Allocator,
    source: []const u8,
    pos: usize = 0,
    root: std.json.ObjectMap = .empty,
    current: *std.json.ObjectMap = undefined,
    current_table_path: []const []const u8 = &.{},
    current_section_index: usize = 0,
    statements: std.ArrayList(Statement) = .empty,
    sections: std.ArrayList(Section) = .empty,
    fn peek(self: *const Parser) ?u8 {
        if (self.pos >= self.source.len) return null;
        return self.source[self.pos];
    }
    fn skipHorizontal(self: *Parser) void {
        while (self.pos < self.source.len) {
            switch (self.source[self.pos]) {
                ' ', '\t', '\r' => self.pos += 1,
                else => break,
            }
        }
    }
    fn skipTrivia(self: *Parser) void {
        while (self.pos < self.source.len) {
            switch (self.source[self.pos]) {
                ' ', '\t', '\r', '\n' => self.pos += 1,
                '#' => {
                    while (self.pos < self.source.len and self.source[self.pos] != '\n') self.pos += 1;
                },
                else => break,
            }
        }
    }
    fn skipArrayTrivia(self: *Parser) void {
        while (self.pos < self.source.len) {
            switch (self.source[self.pos]) {
                ' ', '\t', '\r', '\n' => self.pos += 1,
                '#' => {
                    while (self.pos < self.source.len and self.source[self.pos] != '\n') self.pos += 1;
                },
                else => break,
            }
        }
    }
    fn finishLine(self: *Parser) ParseError!void {
        self.skipHorizontal();
        if (self.pos < self.source.len and self.source[self.pos] == '#') {
            while (self.pos < self.source.len and self.source[self.pos] != '\n') self.pos += 1;
        }
        if (self.pos >= self.source.len) return;
        if (self.source[self.pos] != '\n') return error.InvalidToml;
        self.pos += 1;
    }
    fn parseKeySegment(self: *Parser) ParseError![]const u8 {
        self.skipHorizontal();
        const c = self.peek() orelse return error.InvalidToml;
        if (c == '"') return try self.parseBasicString();
        if (c == '\'') return try self.parseLiteralString();
        const start = self.pos;
        while (self.pos < self.source.len and isBareKeyByte(self.source[self.pos])) self.pos += 1;
        if (self.pos == start) return error.InvalidToml;
        return try self.arena.dupe(u8, self.source[start..self.pos]);
    }
    fn parseKeyPath(self: *Parser, segments: *[max_path_segments][]const u8, count: *usize, terminator: u8) ParseError!void {
        while (true) {
            self.skipHorizontal();
            if (count.* >= max_path_segments) return error.InvalidToml;
            segments[count.*] = try self.parseKeySegment();
            count.* += 1;
            self.skipHorizontal();
            const c = self.peek() orelse return error.InvalidToml;
            if (c == '.') {
                self.pos += 1;
                continue;
            }
            if (c == terminator) {
                self.pos += 1;
                return;
            }
            return error.InvalidToml;
        }
    }
    fn parseTableHeader(self: *Parser) ParseError!void {
        const header_start = lineStartOf(self.source, self.pos);
        self.pos += 1;
        if (self.peek() != null and self.peek().? == '[') return error.InvalidToml;
        var segments: [max_path_segments][]const u8 = undefined;
        var count: usize = 0;
        try self.parseKeyPath(&segments, &count, ']');
        try self.finishLine();
        const header_end = self.pos;
        self.sections.items[self.current_section_index].section_end = header_start;
        const path = try self.arena.alloc([]const u8, count);
        @memcpy(path, segments[0..count]);
        for (self.sections.items) |section| {
            if (section.explicit and pathsEqual(section.path, path)) return error.InvalidToml;
        }
        self.current = try ensureObjectPath(self.arena, &self.root, path);
        try self.sections.append(self.arena, .{
            .path = path,
            .explicit = true,
            .header_start = header_start,
            .header_end = header_end,
            .section_end = self.source.len,
        });
        self.current_section_index = self.sections.items.len - 1;
        self.current_table_path = path;
    }
    fn parseKeyValue(self: *Parser) ParseError!void {
        const line_start = lineStartOf(self.source, self.pos);
        var segments: [max_path_segments][]const u8 = undefined;
        var count: usize = 0;
        try self.parseKeyPath(&segments, &count, '=');
        self.skipHorizontal();
        const value_start = self.pos;
        const value = try self.parseValue();
        const value_end = self.pos;
        try self.finishLine();
        const line_end = self.pos;
        var target = self.current;
        for (segments[0 .. count - 1]) |segment| {
            if (target.getPtr(segment)) |existing| {
                if (existing.* != .object) return error.InvalidToml;
                target = &existing.object;
            } else {
                try target.put(self.arena, segment, .{ .object = .empty });
                target = &target.getPtr(segment).?.object;
            }
        }
        const leaf = segments[count - 1];
        if (target.contains(leaf)) return error.InvalidToml;
        try target.put(self.arena, leaf, value);
        const path = try self.arena.alloc([]const u8, self.current_table_path.len + count);
        @memcpy(path[0..self.current_table_path.len], self.current_table_path);
        @memcpy(path[self.current_table_path.len..], segments[0..count]);
        try self.statements.append(self.arena, .{
            .path = path,
            .value_start = value_start,
            .value_end = value_end,
            .line_start = line_start,
            .line_end = line_end,
            .section_index = self.current_section_index,
        });
    }
    fn parseValue(self: *Parser) ParseError!std.json.Value {
        const c = self.peek() orelse return error.InvalidToml;
        if (c == '"') return .{ .string = try self.parseBasicString() };
        if (c == '\'') return .{ .string = try self.parseLiteralString() };
        if (c == '[') return try self.parseArray();
        if (c == '{') return error.InvalidToml;
        if (self.consumeKeyword("true")) return .{ .bool = true };
        if (self.consumeKeyword("false")) return .{ .bool = false };
        const start = self.pos;
        if (c == '+' or c == '-') self.pos += 1;
        const digits_start = self.pos;
        while (self.pos < self.source.len and std.ascii.isDigit(self.source[self.pos])) self.pos += 1;
        if (self.pos == digits_start) return error.InvalidToml;
        const number = std.fmt.parseInt(i64, self.source[start..self.pos], 10) catch return error.InvalidToml;
        return .{ .integer = number };
    }
    fn parseArray(self: *Parser) ParseError!std.json.Value {
        self.pos += 1;
        var array = std.json.Array.init(self.arena);
        while (true) {
            self.skipArrayTrivia();
            const c = self.peek() orelse return error.InvalidToml;
            if (c == ']') {
                self.pos += 1;
                return .{ .array = array };
            }
            const item = try self.parseValue();
            try array.append(item);
            self.skipArrayTrivia();
            const next = self.peek() orelse return error.InvalidToml;
            if (next == ',') {
                self.pos += 1;
                continue;
            }
            if (next == ']') {
                self.pos += 1;
                return .{ .array = array };
            }
            return error.InvalidToml;
        }
    }
    fn consumeKeyword(self: *Parser, keyword: []const u8) bool {
        if (self.pos + keyword.len > self.source.len) return false;
        if (!std.mem.eql(u8, self.source[self.pos .. self.pos + keyword.len], keyword)) return false;
        self.pos += keyword.len;
        return true;
    }
    fn parseBasicString(self: *Parser) ParseError![]const u8 {
        self.pos += 1;
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.arena);
        while (self.pos < self.source.len) {
            const c = self.source[self.pos];
            if (c == '"') {
                self.pos += 1;
                return try out.toOwnedSlice(self.arena);
            }
            if (c == '\n' or c == '\r') return error.InvalidToml;
            if (c == '\\') {
                self.pos += 1;
                if (self.pos >= self.source.len) return error.InvalidToml;
                const escape = self.source[self.pos];
                self.pos += 1;
                switch (escape) {
                    '"' => try out.append(self.arena, '"'),
                    '\\' => try out.append(self.arena, '\\'),
                    'b' => try out.append(self.arena, 0x08),
                    't' => try out.append(self.arena, '\t'),
                    'n' => try out.append(self.arena, '\n'),
                    'f' => try out.append(self.arena, 0x0c),
                    'r' => try out.append(self.arena, '\r'),
                    'u', 'U' => {
                        const digits: usize = if (escape == 'u') 4 else 8;
                        if (self.pos + digits > self.source.len) return error.InvalidToml;
                        var codepoint: u32 = 0;
                        for (self.source[self.pos .. self.pos + digits]) |digit| {
                            const value = hexValue(digit) orelse return error.InvalidToml;
                            codepoint = codepoint * 16 + value;
                        }
                        self.pos += digits;
                        if (codepoint > 0x10FFFF or (codepoint >= 0xD800 and codepoint <= 0xDFFF)) return error.InvalidToml;
                        var encoded: [4]u8 = undefined;
                        const len = std.unicode.utf8Encode(@intCast(codepoint), &encoded) catch return error.InvalidToml;
                        try out.appendSlice(self.arena, encoded[0..len]);
                    },
                    else => return error.InvalidToml,
                }
                continue;
            }
            if (c < 0x20 and c != '\t') return error.InvalidToml;
            if (c == 0x7f) return error.InvalidToml;
            try out.append(self.arena, c);
            self.pos += 1;
        }
        return error.InvalidToml;
    }
    fn parseLiteralString(self: *Parser) ParseError![]const u8 {
        self.pos += 1;
        const start = self.pos;
        while (self.pos < self.source.len) : (self.pos += 1) {
            const c = self.source[self.pos];
            if (c == '\'') {
                const value = try self.arena.dupe(u8, self.source[start..self.pos]);
                self.pos += 1;
                return value;
            }
            if (c == '\n' or c == '\r') return error.InvalidToml;
        }
        return error.InvalidToml;
    }
    fn parseDocument(self: *Parser) ParseError!void {
        try self.sections.append(self.arena, .{
            .path = &.{},
            .explicit = false,
            .header_start = null,
            .header_end = null,
            .section_end = self.source.len,
        });
        while (true) {
            self.skipTrivia();
            if (self.pos >= self.source.len) return;
            if (self.source[self.pos] == '[') {
                try self.parseTableHeader();
            } else {
                try self.parseKeyValue();
            }
        }
    }
};

fn lineStartOf(source: []const u8, pos: usize) usize {
    var index = pos;
    while (index > 0) {
        if (source[index - 1] == '\n') return index;
        index -= 1;
    }
    return 0;
}

fn isBareKeyByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '-';
}

fn hexValue(byte: u8) ?u32 {
    if (byte >= '0' and byte <= '9') return byte - '0';
    if (byte >= 'a' and byte <= 'f') return byte - 'a' + 10;
    if (byte >= 'A' and byte <= 'F') return byte - 'A' + 10;
    return null;
}

fn ensureObjectPath(arena: Allocator, root: *std.json.ObjectMap, segments: []const []const u8) ParseError!*std.json.ObjectMap {
    var current = root;
    for (segments) |segment| {
        if (current.getPtr(segment)) |existing| {
            if (existing.* != .object) return error.InvalidToml;
            current = &existing.object;
        } else {
            try current.put(arena, segment, .{ .object = .empty });
            current = &current.getPtr(segment).?.object;
        }
    }
    return current;
}

fn pathsEqual(lhs: []const []const u8, rhs: []const []const u8) bool {
    if (lhs.len != rhs.len) return false;
    for (lhs, rhs) |left, right| {
        if (!std.mem.eql(u8, left, right)) return false;
    }
    return true;
}

fn pathStartsWith(path: []const []const u8, prefix: []const []const u8) bool {
    if (path.len < prefix.len) return false;
    for (path[0..prefix.len], prefix) |left, right| {
        if (!std.mem.eql(u8, left, right)) return false;
    }
    return true;
}

fn requireString(value: std.json.Value) ParseError![]const u8 {
    if (value != .string) return error.InvalidSettingsShape;
    return value.string;
}

fn requireBool(value: std.json.Value) ParseError!bool {
    if (value != .bool) return error.InvalidSettingsShape;
    return value.bool;
}

fn requireInteger(value: std.json.Value) ParseError!i64 {
    if (value != .integer) return error.InvalidSettingsShape;
    return value.integer;
}

fn requireObject(value: std.json.Value) ParseError!std.json.ObjectMap {
    if (value != .object) return error.InvalidSettingsShape;
    return value.object;
}

fn requireStringValue(value: std.json.Value) ParseError!std.json.Value {
    if (value != .array) return error.InvalidSettingsShape;
    for (value.array.items) |item| {
        if (item != .string) return error.InvalidSettingsShape;
    }
    return value;
}

fn translateModelOverride(arena: Allocator, value: std.json.Value) ParseError!std.json.ObjectMap {
    const input = try requireObject(value);
    var out: std.json.ObjectMap = .empty;
    var it = input.iterator();
    while (it.next()) |field| {
        const key = field.key_ptr.*;
        const field_value = field.value_ptr.*;
        if (std.mem.eql(u8, key, "display_name")) {
            const display_name = try requireString(field_value);
            if (display_name.len == 0) return error.InvalidSettingsShape;
            try out.put(arena, "display_name", .{ .string = display_name });
        } else if (std.mem.eql(u8, key, "context_window") or std.mem.eql(u8, key, "max_output_tokens")) {
            if (field_value != .integer) return error.InvalidSettingsShape;
            try out.put(arena, key, .{ .integer = field_value.integer });
        } else if (std.mem.eql(u8, key, "supports_tool_use") or std.mem.eql(u8, key, "supports_vision")) {
            if (field_value != .bool) return error.InvalidSettingsShape;
            try out.put(arena, key, .{ .bool = field_value.bool });
        } else if (std.mem.eql(u8, key, "reasoning_efforts")) {
            try out.put(arena, key, try requireStringValue(field_value));
        } else return error.InvalidSettingsShape;
    }
    return out;
}

fn translateProviders(
    arena: Allocator,
    providers_value: std.json.Value,
    models_defaults: *std.json.ObjectMap,
) ParseError!std.json.ObjectMap {
    const providers = try requireObject(providers_value);
    var providers_out: std.json.ObjectMap = .empty;
    var providers_it = providers.iterator();
    while (providers_it.next()) |provider_entry| {
        const provider_id = provider_entry.key_ptr.*;
        const definition = provider_entry.value_ptr.*;
        if (definition != .object) return error.InvalidSettingsShape;
        var provider_obj: std.json.ObjectMap = .empty;
        var protocol: []const u8 = "openai-chat-completions";
        var base_url: ?[]const u8 = null;
        var api_key_env: ?[]const u8 = null;
        var default_model: ?[]const u8 = null;
        var model_ids: std.ArrayList([]const u8) = .empty;
        var overrides_obj: ?std.json.ObjectMap = null;
        var field_it = definition.object.iterator();
        while (field_it.next()) |field| {
            const key = field.key_ptr.*;
            const value = field.value_ptr.*;
            if (std.mem.eql(u8, key, "display_name")) {
                try provider_obj.put(arena, "display_name", .{ .string = try requireString(value) });
            } else if (std.mem.eql(u8, key, "session_header")) {
                try provider_obj.put(arena, "session_header", .{ .string = try requireString(value) });
            } else if (std.mem.eql(u8, key, "protocol")) {
                protocol = try requireString(value);
            } else if (std.mem.eql(u8, key, "base_url")) {
                base_url = try requireString(value);
            } else if (std.mem.eql(u8, key, "api_key_env")) {
                api_key_env = try requireString(value);
            } else if (std.mem.eql(u8, key, "default_model")) {
                default_model = try requireString(value);
            } else if (std.mem.eql(u8, key, "tool_choice_mode")) {
                try provider_obj.put(arena, "tool_choice_mode", .{ .string = try requireString(value) });
            } else if (std.mem.eql(u8, key, "reviewer_model")) {
                try provider_obj.put(arena, "reviewer_model", .{ .string = try requireString(value) });
            } else if (std.mem.eql(u8, key, "models")) {
                if (value != .array) return error.InvalidSettingsShape;
                for (value.array.items) |item| {
                    if (item != .string or item.string.len == 0) return error.InvalidSettingsShape;
                    for (model_ids.items) |existing| {
                        if (std.mem.eql(u8, existing, item.string)) return error.InvalidSettingsShape;
                    }
                    try model_ids.append(arena, item.string);
                }
            } else if (std.mem.eql(u8, key, "model_overrides")) {
                const overrides = try requireObject(value);
                var translated: std.json.ObjectMap = .empty;
                var override_it = overrides.iterator();
                while (override_it.next()) |override_entry| {
                    const model_id = override_entry.key_ptr.*;
                    if (model_id.len == 0) return error.InvalidSettingsShape;
                    const override_obj = try translateModelOverride(arena, override_entry.value_ptr.*);
                    try translated.put(arena, model_id, .{ .object = override_obj });
                }
                overrides_obj = translated;
            } else return error.InvalidSettingsShape;
        }
        if (default_model) |model_id| {
            if (model_id.len == 0) return error.InvalidSettingsShape;
            var present = false;
            for (model_ids.items) |existing| {
                if (std.mem.eql(u8, existing, model_id)) {
                    present = true;
                    break;
                }
            }
            if (!present) try model_ids.append(arena, model_id);
        }
        var metadata: std.json.ObjectMap = .empty;
        for (model_ids.items) |model_id| {
            var model_obj: std.json.ObjectMap = .empty;
            if (overrides_obj) |overrides| {
                if (overrides.get(model_id)) |override_value| {
                    if (override_value != .object) return error.InvalidSettingsShape;
                    var override_it = override_value.object.iterator();
                    while (override_it.next()) |entry| {
                        try model_obj.put(arena, entry.key_ptr.*, entry.value_ptr.*);
                    }
                }
            }
            try metadata.put(arena, model_id, .{ .object = model_obj });
        }
        if (overrides_obj) |overrides| {
            var override_it = overrides.iterator();
            while (override_it.next()) |entry| {
                var declared = false;
                for (model_ids.items) |model_id| {
                    if (std.mem.eql(u8, model_id, entry.key_ptr.*)) {
                        declared = true;
                        break;
                    }
                }
                if (!declared) return error.InvalidSettingsShape;
            }
        }
        try provider_obj.put(arena, "protocol", .{ .string = protocol });
        try provider_obj.put(arena, "base_url", .{ .string = base_url orelse return error.InvalidSettingsShape });
        var auth: std.json.ObjectMap = .empty;
        if (api_key_env) |env| {
            try auth.put(arena, "type", .{ .string = "bearer" });
            try auth.put(arena, "env", .{ .string = env });
        } else {
            try auth.put(arena, "type", .{ .string = "none" });
        }
        try provider_obj.put(arena, "auth", .{ .object = auth });
        if (metadata.count() > 0) try provider_obj.put(arena, "model_metadata", .{ .object = metadata });
        try providers_out.put(arena, provider_id, .{ .object = provider_obj });
        if (default_model) |model_id| try models_defaults.put(arena, provider_id, .{ .string = model_id });
    }
    return providers_out;
}

fn translatePermission(arena: Allocator, value: std.json.Value) ParseError!std.json.Value {
    if (value == .string) return value;
    const permission_map = try requireObject(value);
    var out: std.json.ObjectMap = .empty;
    var it = permission_map.iterator();
    while (it.next()) |entry| {
        const entry_value = entry.value_ptr.*;
        if (entry_value == .string) {
            try out.put(arena, entry.key_ptr.*, entry_value);
        } else if (entry_value == .object) {
            var patterns: std.json.ObjectMap = .empty;
            var pattern_it = entry_value.object.iterator();
            while (pattern_it.next()) |pattern_entry| {
                if (pattern_entry.value_ptr.* != .string) return error.InvalidSettingsShape;
                try patterns.put(arena, pattern_entry.key_ptr.*, pattern_entry.value_ptr.*);
            }
            try out.put(arena, entry.key_ptr.*, .{ .object = patterns });
        } else return error.InvalidSettingsShape;
    }
    return .{ .object = out };
}

fn translateBoolTable(arena: Allocator, value: std.json.Value, keys: []const []const u8) ParseError!std.json.ObjectMap {
    const input = try requireObject(value);
    var out: std.json.ObjectMap = .empty;
    var it = input.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        var known = false;
        for (keys) |allowed| {
            if (std.mem.eql(u8, key, allowed)) {
                known = true;
                break;
            }
        }
        if (!known) return error.InvalidSettingsShape;
        _ = try requireBool(entry.value_ptr.*);
        try out.put(arena, key, entry.value_ptr.*);
    }
    return out;
}

fn translateContextLimits(arena: Allocator, value: std.json.Value) ParseError!std.json.ObjectMap {
    const input = try requireObject(value);
    var out: std.json.ObjectMap = .empty;
    var it = input.iterator();
    while (it.next()) |entry| {
        const entry_value = entry.value_ptr.*;
        if (entry_value != .integer and entry_value != .string) return error.InvalidSettingsShape;
        try out.put(arena, entry.key_ptr.*, entry_value);
    }
    return out;
}

fn translateWorkspaces(arena: Allocator, value: std.json.Value) ParseError!std.json.ObjectMap {
    const workspaces = try requireObject(value);
    var out: std.json.ObjectMap = .empty;
    var workspace_it = workspaces.iterator();
    while (workspace_it.next()) |workspace_entry| {
        if (workspace_entry.value_ptr.* != .object) return error.InvalidSettingsShape;
        var workspace_obj: std.json.ObjectMap = .empty;
        var field_it = workspace_entry.value_ptr.object.iterator();
        while (field_it.next()) |field| {
            const key = field.key_ptr.*;
            const field_value = field.value_ptr.*;
            if (std.mem.eql(u8, key, "permission")) {
                try workspace_obj.put(arena, "permission", try translatePermission(arena, field_value));
            } else if (std.mem.eql(u8, key, "status_line")) {
                try workspace_obj.put(arena, "statusLine", .{ .object = try translateBoolTable(arena, field_value, &.{ "context", "session", "workspace" }) });
            } else if (std.mem.eql(u8, key, "enabled_mcpjson_servers")) {
                try workspace_obj.put(arena, "enabledMcpjsonServers", try requireStringValue(field_value));
            } else if (std.mem.eql(u8, key, "disabled_mcpjson_servers")) {
                try workspace_obj.put(arena, "disabledMcpjsonServers", try requireStringValue(field_value));
            } else if (std.mem.eql(u8, key, "enable_all_project_mcp_servers")) {
                _ = try requireBool(field_value);
                try workspace_obj.put(arena, "enableAllProjectMcpServers", field_value);
            } else {
                try workspace_obj.put(arena, key, field_value);
            }
        }
        try out.put(arena, workspace_entry.key_ptr.*, .{ .object = workspace_obj });
    }
    return out;
}

fn translate(arena: Allocator, root: std.json.ObjectMap) ParseError!std.json.Value {
    var out: std.json.ObjectMap = .empty;
    var models_defaults: std.json.ObjectMap = .empty;
    var it = root.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const value = entry.value_ptr.*;
        if (std.mem.eql(u8, key, "providers")) {
            const providers = try translateProviders(arena, value, &models_defaults);
            try out.put(arena, "providers", .{ .object = providers });
        } else if (std.mem.eql(u8, key, "provider")) {
            try out.put(arena, key, .{ .string = try requireString(value) });
        } else if (std.mem.eql(u8, key, "permission_mode") or
            std.mem.eql(u8, key, "credential_source") or
            std.mem.eql(u8, key, "effort") or
            std.mem.eql(u8, key, "first_call_tool_choice") or
            std.mem.eql(u8, key, "review_model") or
            std.mem.eql(u8, key, "theme"))
        {
            try out.put(arena, key, .{ .string = try requireString(value) });
        } else if (std.mem.eql(u8, key, "yolo_acknowledged") or
            std.mem.eql(u8, key, "fast_mode") or
            std.mem.eql(u8, key, "ultrafast_mode") or
            std.mem.eql(u8, key, "fast_mode_model_bound") or
            std.mem.eql(u8, key, "slash_menu_categories") or
            std.mem.eql(u8, key, "collapse_tool_calls") or
            std.mem.eql(u8, key, "startup_scrollback") or
            std.mem.eql(u8, key, "session_titles") or
            std.mem.eql(u8, key, "auto_upgrade") or
            std.mem.eql(u8, key, "context"))
        {
            try out.put(arena, key, .{ .bool = try requireBool(value) });
        } else if (std.mem.eql(u8, key, "auto_compact_percent") or
            std.mem.eql(u8, key, "max_agent_steps") or
            std.mem.eql(u8, key, "max_tool_result_bytes"))
        {
            try out.put(arena, key, .{ .integer = try requireInteger(value) });
        } else if (std.mem.eql(u8, key, "skill_symlink_authorities") or
            std.mem.eql(u8, key, "additional_directories"))
        {
            try out.put(arena, key, try requireStringValue(value));
        } else if (std.mem.eql(u8, key, "context_limits")) {
            try out.put(arena, key, .{ .object = try translateContextLimits(arena, value) });
        } else if (std.mem.eql(u8, key, "prompt_history")) {
            try out.put(arena, key, .{ .object = try translateBoolTable(arena, value, &.{"enabled"}) });
        } else if (std.mem.eql(u8, key, "status_line")) {
            try out.put(arena, "statusLine", .{ .object = try translateBoolTable(arena, value, &.{ "context", "session", "workspace" }) });
        } else if (std.mem.eql(u8, key, "notifications")) {
            try out.put(arena, key, .{ .object = try translateBoolTable(arena, value, &.{ "turn_end", "attention_required", "max" }) });
        } else if (std.mem.eql(u8, key, "permission")) {
            try out.put(arena, key, try translatePermission(arena, value));
        } else if (std.mem.eql(u8, key, "workspaces")) {
            try out.put(arena, key, .{ .object = try translateWorkspaces(arena, value) });
        } else return error.InvalidSettingsShape;
    }
    if (models_defaults.count() > 0) try out.put(arena, "models", .{ .object = models_defaults });
    return .{ .object = out };
}

fn stripBom(source: []const u8) []const u8 {
    if (std.mem.startsWith(u8, source, "\xef\xbb\xbf")) return source[3..];
    return source;
}

fn parseStructure(arena: Allocator, source: []const u8) ParseError!Document {
    var parser: Parser = .{
        .arena = arena,
        .source = stripBom(source),
    };
    parser.current = &parser.root;
    try parser.parseDocument();
    return .{
        .root = parser.root,
        .statements = parser.statements.items,
        .sections = parser.sections.items,
    };
}

pub fn parse(backing: Allocator, source: []const u8) ParseError!Parsed {
    var arena_state = std.heap.ArenaAllocator.init(backing);
    errdefer arena_state.deinit();
    const arena = arena_state.allocator();
    const doc = try parseStructure(arena, source);
    const value = try translate(arena, doc.root);
    return .{ .arena = arena_state, .value = value };
}

pub fn parseInto(arena: Allocator, source: []const u8) ParseError!std.json.Value {
    const doc = try parseStructure(arena, source);
    return translate(arena, doc.root);
}

pub fn equalValues(lhs: std.json.Value, rhs: std.json.Value) bool {
    if (std.meta.activeTag(lhs) != std.meta.activeTag(rhs)) return false;
    return switch (lhs) {
        .null => true,
        .bool => |left| left == rhs.bool,
        .integer => |left| left == rhs.integer,
        .float => |left| left == rhs.float,
        .number_string => |left| std.mem.eql(u8, left, rhs.number_string),
        .string => |left| std.mem.eql(u8, left, rhs.string),
        .array => |left| blk: {
            const right = rhs.array;
            if (left.items.len != right.items.len) break :blk false;
            for (left.items, right.items) |left_item, right_item| {
                if (!equalValues(left_item, right_item)) break :blk false;
            }
            break :blk true;
        },
        .object => |left| blk: {
            const right = rhs.object;
            if (left.count() != right.count()) break :blk false;
            var it = left.iterator();
            while (it.next()) |entry| {
                const right_value = right.get(entry.key_ptr.*) orelse break :blk false;
                if (!equalValues(entry.value_ptr.*, right_value)) break :blk false;
            }
            break :blk true;
        },
    };
}

const SurfaceOp = union(enum) {
    set: struct {
        path: []const []const u8,
        value: std.json.Value,
    },
    remove: struct {
        path: []const []const u8,
    },
};

fn mapTopSurfaceKey(key: []const u8) []const u8 {
    if (std.mem.eql(u8, key, "statusLine")) return "status_line";
    return key;
}

fn mapWorkspaceSurfaceKey(key: []const u8) []const u8 {
    if (std.mem.eql(u8, key, "statusLine")) return "status_line";
    if (std.mem.eql(u8, key, "enabledMcpjsonServers")) return "enabled_mcpjson_servers";
    if (std.mem.eql(u8, key, "disabledMcpjsonServers")) return "disabled_mcpjson_servers";
    if (std.mem.eql(u8, key, "enableAllProjectMcpServers")) return "enable_all_project_mcp_servers";
    return key;
}

fn mapSurfaceSegment(parent: []const []const u8, key: []const u8) []const u8 {
    if (parent.len == 0) return mapTopSurfaceKey(key);
    if (parent.len == 2 and std.mem.eql(u8, parent[0], "workspaces")) return mapWorkspaceSurfaceKey(key);
    return key;
}

fn appendSurfaceSegment(
    arena: Allocator,
    parent: []const []const u8,
    internal_key: []const u8,
) Allocator.Error![]const []const u8 {
    const result = try arena.alloc([]const u8, parent.len + 1);
    @memcpy(result[0..parent.len], parent);
    result[parent.len] = mapSurfaceSegment(parent, internal_key);
    return result;
}

fn singletonSurfacePath(arena: Allocator, key: []const u8) Allocator.Error![]const []const u8 {
    const result = try arena.alloc([]const u8, 1);
    result[0] = mapTopSurfaceKey(key);
    return result;
}

fn diffValue(
    arena: Allocator,
    path: []const []const u8,
    old_value: ?std.json.Value,
    new_value: ?std.json.Value,
    ops: *std.ArrayList(SurfaceOp),
) ParseError!void {
    if (old_value != null and new_value != null and equalValues(old_value.?, new_value.?)) return;
    if (old_value != null and new_value == null) {
        try ops.append(arena, .{ .remove = .{ .path = path } });
        return;
    }
    if (old_value == null) {
        const value = new_value.?;
        if (value == .object) {
            if (value.object.count() == 0) {
                try ops.append(arena, .{ .set = .{ .path = path, .value = value } });
                return;
            }
            var it = value.object.iterator();
            while (it.next()) |entry| {
                const child_path = try appendSurfaceSegment(arena, path, entry.key_ptr.*);
                try diffValue(arena, child_path, null, entry.value_ptr.*, ops);
            }
            return;
        }
        if (value == .null) return error.InvalidSettingsShape;
        try ops.append(arena, .{ .set = .{ .path = path, .value = value } });
        return;
    }
    const old = old_value.?;
    const new = new_value.?;
    if (old == .object and new == .object) {
        var new_it = new.object.iterator();
        while (new_it.next()) |entry| {
            const child_path = try appendSurfaceSegment(arena, path, entry.key_ptr.*);
            const old_child = old.object.get(entry.key_ptr.*);
            try diffValue(arena, child_path, old_child, entry.value_ptr.*, ops);
        }
        var old_it = old.object.iterator();
        while (old_it.next()) |entry| {
            if (new.object.contains(entry.key_ptr.*)) continue;
            const child_path = try appendSurfaceSegment(arena, path, entry.key_ptr.*);
            try diffValue(arena, child_path, entry.value_ptr.*, null, ops);
        }
        if (new.object.count() == 0 and old.object.count() > 0) {
            try ops.append(arena, .{ .set = .{ .path = path, .value = new } });
        }
        return;
    }
    if (old == .object or new == .object) {
        try ops.append(arena, .{ .remove = .{ .path = path } });
        if (new == .object) {
            if (new.object.count() == 0) {
                try ops.append(arena, .{ .set = .{ .path = path, .value = new } });
            } else {
                var new_it = new.object.iterator();
                while (new_it.next()) |entry| {
                    const child_path = try appendSurfaceSegment(arena, path, entry.key_ptr.*);
                    try diffValue(arena, child_path, null, entry.value_ptr.*, ops);
                }
            }
        } else {
            if (new == .null) return error.InvalidSettingsShape;
            try ops.append(arena, .{ .set = .{ .path = path, .value = new } });
        }
        return;
    }
    if (old == .array and new == .array) {
        try ops.append(arena, .{ .set = .{ .path = path, .value = new } });
        return;
    }
    if (old == .array or new == .array) {
        try ops.append(arena, .{ .set = .{ .path = path, .value = new } });
        return;
    }
    try ops.append(arena, .{ .set = .{ .path = path, .value = new } });
}

fn providerModelSurfacePath(arena: Allocator, provider_id: []const u8) Allocator.Error![]const []const u8 {
    const result = try arena.alloc([]const u8, 3);
    result[0] = "providers";
    result[1] = provider_id;
    result[2] = "default_model";
    return result;
}

fn diffModels(
    arena: Allocator,
    old_value: ?std.json.Value,
    new_value: ?std.json.Value,
    ops: *std.ArrayList(SurfaceOp),
) ParseError!void {
    const old_map: ?std.json.ObjectMap = if (old_value) |value| blk: {
        if (value != .object) return error.InvalidSettingsShape;
        break :blk value.object;
    } else null;
    const new_map: ?std.json.ObjectMap = if (new_value) |value| blk: {
        if (value != .object) return error.InvalidSettingsShape;
        break :blk value.object;
    } else null;
    if (new_map) |values| {
        var it = values.iterator();
        while (it.next()) |entry| {
            const old_entry = if (old_map) |old_values| old_values.get(entry.key_ptr.*) else null;
            if (old_entry != null and equalValues(old_entry.?, entry.value_ptr.*)) continue;
            const path = try providerModelSurfacePath(arena, entry.key_ptr.*);
            try diffValue(arena, path, old_entry, entry.value_ptr.*, ops);
        }
    }
    if (old_map) |values| {
        var it = values.iterator();
        while (it.next()) |entry| {
            if (new_map) |new_values| {
                if (new_values.contains(entry.key_ptr.*)) continue;
            }
            const path = try providerModelSurfacePath(arena, entry.key_ptr.*);
            try diffValue(arena, path, entry.value_ptr.*, null, ops);
        }
    }
}

fn diffRoot(
    arena: Allocator,
    old_root: std.json.Value,
    new_root: std.json.Value,
    ops: *std.ArrayList(SurfaceOp),
) ParseError!void {
    if (old_root != .object or new_root != .object) return error.InvalidSettingsShape;
    const old_providers = old_root.object.get("providers");
    const new_providers = new_root.object.get("providers");
    if (old_providers != null or new_providers != null) {
        if (old_providers == null or new_providers == null) return error.InvalidSettingsShape;
        if (!equalValues(old_providers.?, new_providers.?)) return error.InvalidSettingsShape;
    }
    var new_it = new_root.object.iterator();
    while (new_it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (std.mem.eql(u8, key, "providers")) continue;
        if (std.mem.eql(u8, key, "models")) {
            try diffModels(arena, old_root.object.get("models"), entry.value_ptr.*, ops);
            continue;
        }
        const path = try singletonSurfacePath(arena, key);
        const old_entry = old_root.object.get(key);
        if (old_entry != null) {
            try diffValue(arena, path, old_entry, entry.value_ptr.*, ops);
        } else {
            try diffValue(arena, path, null, entry.value_ptr.*, ops);
        }
    }
    var old_it = old_root.object.iterator();
    while (old_it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (std.mem.eql(u8, key, "providers")) continue;
        if (new_root.object.contains(key)) continue;
        if (std.mem.eql(u8, key, "models")) {
            try diffModels(arena, entry.value_ptr.*, null, ops);
            continue;
        }
        const path = try singletonSurfacePath(arena, key);
        try diffValue(arena, path, entry.value_ptr.*, null, ops);
    }
}

fn encodedKeySegmentNeedsQuote(segment: []const u8) bool {
    if (segment.len == 0) return true;
    for (segment) |byte| {
        if (!isBareKeyByte(byte)) return true;
    }
    return false;
}

fn appendEncodedBasicString(arena: Allocator, out: *std.ArrayList(u8), text: []const u8) ParseError!void {
    try out.append(arena, '"');
    for (text) |byte| {
        switch (byte) {
            '"' => try out.appendSlice(arena, "\\\""),
            '\\' => try out.appendSlice(arena, "\\\\"),
            0x08 => try out.appendSlice(arena, "\\b"),
            '\t' => try out.appendSlice(arena, "\\t"),
            '\n' => try out.appendSlice(arena, "\\n"),
            0x0c => try out.appendSlice(arena, "\\f"),
            '\r' => try out.appendSlice(arena, "\\r"),
            else => {
                if (byte < 0x20 or byte == 0x7f) {
                    var buffer: [8]u8 = undefined;
                    const escape = std.fmt.bufPrint(&buffer, "\\u{x:0>4}", .{byte}) catch unreachable;
                    try out.appendSlice(arena, escape);
                } else {
                    try out.append(arena, byte);
                }
            },
        }
    }
    try out.append(arena, '"');
}

fn appendEncodedKeySegment(arena: Allocator, out: *std.ArrayList(u8), segment: []const u8) ParseError!void {
    if (encodedKeySegmentNeedsQuote(segment)) {
        try appendEncodedBasicString(arena, out, segment);
    } else {
        try out.appendSlice(arena, segment);
    }
}

fn appendEncodedKeyPath(arena: Allocator, out: *std.ArrayList(u8), segments: []const []const u8) ParseError!void {
    for (segments, 0..) |segment, index| {
        if (index > 0) try out.append(arena, '.');
        try appendEncodedKeySegment(arena, out, segment);
    }
}

fn appendEncodedValue(arena: Allocator, out: *std.ArrayList(u8), value: std.json.Value) ParseError!void {
    switch (value) {
        .string => |text| try appendEncodedBasicString(arena, out, text),
        .bool => |boolean| try out.appendSlice(arena, if (boolean) "true" else "false"),
        .integer => |integer| {
            var buffer: [32]u8 = undefined;
            const text = std.fmt.bufPrint(&buffer, "{d}", .{integer}) catch unreachable;
            try out.appendSlice(arena, text);
        },
        .array => |array| {
            try out.append(arena, '[');
            for (array.items, 0..) |item, index| {
                if (index > 0) try out.appendSlice(arena, ", ");
                try appendEncodedValue(arena, out, item);
            }
            try out.append(arena, ']');
        },
        else => return error.InvalidSettingsShape,
    }
}

fn encodeValue(arena: Allocator, value: std.json.Value) ParseError![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try appendEncodedValue(arena, &out, value);
    return out.items;
}

fn renderAssignment(arena: Allocator, key_path: []const []const u8, encoded_value: []const u8) ParseError![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try appendEncodedKeyPath(arena, &out, key_path);
    try out.appendSlice(arena, " = ");
    try out.appendSlice(arena, encoded_value);
    try out.append(arena, '\n');
    return out.items;
}

fn renderTableHeader(arena: Allocator, path: []const []const u8) ParseError![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(arena, '[');
    try appendEncodedKeyPath(arena, &out, path);
    try out.append(arena, ']');
    return out.items;
}

const Range = struct {
    start: usize,
    end: usize,
};

fn rangeLessThan(_: void, lhs: Range, rhs: Range) bool {
    if (lhs.start != rhs.start) return lhs.start < rhs.start;
    return lhs.end < rhs.end;
}

fn collectRemoveRanges(
    arena: Allocator,
    doc: Document,
    path: []const []const u8,
    ranges: *std.ArrayList(Range),
) Allocator.Error!void {
    for (doc.statements) |statement| {
        if (!pathStartsWith(statement.path, path)) continue;
        try ranges.append(arena, .{ .start = statement.line_start, .end = statement.line_end });
    }
    for (doc.sections) |section| {
        if (!section.explicit) continue;
        if (!pathStartsWith(section.path, path)) continue;
        const header_start = section.header_start.?;
        const header_end = section.header_end.?;
        if (header_end > header_start) {
            try ranges.append(arena, .{ .start = header_start, .end = header_end });
        }
    }
}

fn precedingCommentBlockStart(source: []const u8, line_start: usize) usize {
    var position = line_start;
    while (position > 0) {
        if (source[position - 1] != '\n') break;
        var end = position - 1;
        if (end > 0 and source[end - 1] == '\r') end -= 1;
        var start = end;
        while (start > 0 and source[start - 1] != '\n') start -= 1;
        const trimmed = std.mem.trim(u8, source[start..end], " \t\r");
        if (trimmed.len == 0) break;
        if (trimmed[0] != '#') break;
        position = start;
    }
    return position;
}

fn sectionInsertPos(source: []const u8, doc: Document, section_index: usize) usize {
    var last_end: ?usize = null;
    for (doc.statements) |statement| {
        if (statement.section_index == section_index) last_end = statement.line_end;
    }
    if (last_end) |end| return end;
    const section = doc.sections[section_index];
    if (section.explicit) return section.header_end.?;
    if (doc.sections.len > 1) {
        if (doc.sections[1].header_start) |header_start| return precedingCommentBlockStart(source, header_start);
    }
    return source.len;
}

fn parentDefinedByDotted(doc: Document, parent: []const []const u8) bool {
    for (doc.statements) |statement| {
        if (!pathStartsWith(statement.path, parent)) continue;
        if (statement.section_index >= doc.sections.len) continue;
        const section_path = doc.sections[statement.section_index].path;
        if (section_path.len < parent.len) return true;
    }
    return false;
}

const Edit = struct {
    start: usize,
    end: usize,
    order: usize,
    text: []const u8,
};

fn editLessThan(_: void, lhs: Edit, rhs: Edit) bool {
    if (lhs.start != rhs.start) return lhs.start < rhs.start;
    if (lhs.end != rhs.end) return lhs.end < rhs.end;
    return lhs.order < rhs.order;
}

const PendingSection = struct {
    path_len: usize,
    sequence: usize,
    header: []const u8,
    body: std.ArrayList(u8),
};

fn planSet(
    arena: Allocator,
    source: []const u8,
    doc: Document,
    path: []const []const u8,
    value: std.json.Value,
    edits: *std.ArrayList(Edit),
    order_counter: *usize,
    pending: *std.ArrayList(PendingSection),
) ParseError!void {
    if (path.len == 0) return error.InvalidSettingsShape;
    if (value == .object or value == .null) return error.InvalidSettingsShape;
    const encoded = try encodeValue(arena, value);
    for (doc.statements) |statement| {
        if (!pathsEqual(statement.path, path)) continue;
        try edits.append(arena, .{
            .start = statement.value_start,
            .end = statement.value_end,
            .order = order_counter.*,
            .text = encoded,
        });
        order_counter.* += 1;
        return;
    }
    const parent = path[0 .. path.len - 1];
    if (parent.len == 0) {
        const position = sectionInsertPos(source, doc, 0);
        var text = try renderAssignment(arena, path[path.len - 1 ..], encoded);
        if (position < source.len and source[position] != '\n' and source[position] != '\r') {
            var separated: std.ArrayList(u8) = .empty;
            try separated.appendSlice(arena, text);
            try separated.append(arena, '\n');
            text = separated.items;
        }
        try edits.append(arena, .{
            .start = position,
            .end = position,
            .order = order_counter.*,
            .text = text,
        });
        order_counter.* += 1;
        return;
    }
    for (doc.sections, 0..) |section, section_index| {
        if (!section.explicit) continue;
        if (!pathsEqual(section.path, parent)) continue;
        const position = sectionInsertPos(source, doc, section_index);
        const text = try renderAssignment(arena, path[parent.len..], encoded);
        try edits.append(arena, .{
            .start = position,
            .end = position,
            .order = order_counter.*,
            .text = text,
        });
        order_counter.* += 1;
        return;
    }
    if (parentDefinedByDotted(doc, parent)) {
        var best_index: usize = 0;
        var best_len: usize = 0;
        for (doc.sections, 0..) |section, section_index| {
            if (section.path.len > parent.len) continue;
            if (!pathStartsWith(parent, section.path)) continue;
            if (section.path.len >= best_len) {
                best_index = section_index;
                best_len = section.path.len;
            }
        }
        const best_path = doc.sections[best_index].path;
        const position = sectionInsertPos(source, doc, best_index);
        const text = try renderAssignment(arena, path[best_path.len..], encoded);
        try edits.append(arena, .{
            .start = position,
            .end = position,
            .order = order_counter.*,
            .text = text,
        });
        order_counter.* += 1;
        return;
    }
    const header = try renderTableHeader(arena, parent);
    const assignment = try renderAssignment(arena, path[parent.len..], encoded);
    for (pending.items) |*block| {
        if (!std.mem.eql(u8, block.header, header)) continue;
        try block.body.appendSlice(arena, assignment);
        return;
    }
    var body: std.ArrayList(u8) = .empty;
    try body.appendSlice(arena, assignment);
    try pending.append(arena, .{
        .path_len = parent.len,
        .sequence = pending.items.len,
        .header = header,
        .body = body,
    });
}

fn planEmptyTable(
    arena: Allocator,
    doc: Document,
    path: []const []const u8,
    pending: *std.ArrayList(PendingSection),
) ParseError!void {
    if (path.len == 0) return error.InvalidSettingsShape;
    for (doc.sections) |section| {
        if (section.explicit and pathsEqual(section.path, path)) return;
    }
    const header = try renderTableHeader(arena, path);
    for (pending.items) |block| {
        if (std.mem.eql(u8, block.header, header)) return;
    }
    const body: std.ArrayList(u8) = .empty;
    try pending.append(arena, .{
        .path_len = path.len,
        .sequence = pending.items.len,
        .header = header,
        .body = body,
    });
}

fn pendingLessThan(_: void, lhs: PendingSection, rhs: PendingSection) bool {
    if (lhs.path_len != rhs.path_len) return lhs.path_len < rhs.path_len;
    return lhs.sequence < rhs.sequence;
}

pub fn update(
    backing: Allocator,
    source_with_bom: []const u8,
    old_root: std.json.Value,
    new_root: std.json.Value,
) ParseError![]u8 {
    const has_bom = std.mem.startsWith(u8, source_with_bom, "\xef\xbb\xbf");
    const source = if (has_bom) source_with_bom[3..] else source_with_bom;
    var temp_state = std.heap.ArenaAllocator.init(backing);
    defer temp_state.deinit();
    const arena = temp_state.allocator();
    const doc = try parseStructure(arena, source);
    var ops: std.ArrayList(SurfaceOp) = .empty;
    try diffRoot(arena, old_root, new_root, &ops);
    var ranges: std.ArrayList(Range) = .empty;
    var edits: std.ArrayList(Edit) = .empty;
    var order_counter: usize = 0;
    for (ops.items) |op| {
        switch (op) {
            .remove => |remove| try collectRemoveRanges(arena, doc, remove.path, &ranges),
            .set => {},
        }
    }
    if (ranges.items.len > 0) {
        std.mem.sort(Range, ranges.items, {}, rangeLessThan);
        var merged: std.ArrayList(Range) = .empty;
        for (ranges.items) |range| {
            if (range.end <= range.start) continue;
            if (merged.items.len > 0) {
                const last = &merged.items[merged.items.len - 1];
                if (range.start <= last.end) {
                    if (range.end > last.end) last.end = range.end;
                    continue;
                }
            }
            try merged.append(arena, range);
        }
        for (merged.items) |range| {
            try edits.append(arena, .{
                .start = range.start,
                .end = range.end,
                .order = order_counter,
                .text = "",
            });
            order_counter += 1;
        }
    }
    var pending: std.ArrayList(PendingSection) = .empty;
    for (ops.items) |op| {
        switch (op) {
            .set => |set| if (set.value == .object and set.value.object.count() == 0)
                try planEmptyTable(arena, doc, set.path, &pending)
            else
                try planSet(arena, source, doc, set.path, set.value, &edits, &order_counter, &pending),
            .remove => {},
        }
    }
    if (pending.items.len > 0) {
        std.mem.sort(PendingSection, pending.items, {}, pendingLessThan);
        var suffix: std.ArrayList(u8) = .empty;
        if (source.len > 0) try suffix.append(arena, '\n');
        for (pending.items, 0..) |block, index| {
            if (index > 0) try suffix.append(arena, '\n');
            try suffix.appendSlice(arena, block.header);
            try suffix.append(arena, '\n');
            try suffix.appendSlice(arena, block.body.items);
        }
        try edits.append(arena, .{
            .start = source.len,
            .end = source.len,
            .order = order_counter,
            .text = suffix.items,
        });
        order_counter += 1;
    }
    std.mem.sort(Edit, edits.items, {}, editLessThan);
    var out: std.ArrayList(u8) = .empty;
    const bom_len: usize = if (has_bom) 3 else 0;
    if (has_bom) try out.appendSlice(backing, "\xef\xbb\xbf");
    var cursor: usize = 0;
    for (edits.items) |edit| {
        if (edit.start < cursor or edit.end < edit.start or edit.end > source.len) return error.InvalidToml;
        try out.appendSlice(backing, source[cursor..edit.start]);
        if (edit.start == edit.end and out.items.len > bom_len and out.items[out.items.len - 1] != '\n') {
            try out.append(backing, '\n');
        }
        try out.appendSlice(backing, edit.text);
        cursor = edit.end;
    }
    try out.appendSlice(backing, source[cursor..]);
    return out.toOwnedSlice(backing);
}

pub const template =
    \\# ==============================================================================
    \\# Rooie Setup File
    \\# ==============================================================================
    \\#
    \\# Rooie talks to any OpenAI-compatible Chat Completions endpoint.
    \\# Uncomment and edit only the blocks you need; omitted settings use defaults.
    \\#
    \\# Set environment variables named by api_key_env before starting Rooie.
    \\
    \\# ==============================================================================
    \\# Quick Start
    \\# ==============================================================================
    \\#
    \\# provider = "my-provider"             # default provider
    \\#
    \\# [providers.my-provider]
    \\# display_name = "My Provider"
    \\# base_url = "https://api.example.com/v1"
    \\# api_key_env = "MY_PROVIDER_API_KEY"
    \\# default_model = "example-model"
    \\# models = ["example-model", "example-model-light"]
    \\
    \\# ==============================================================================
    \\# Permissions
    \\# ==============================================================================
    \\#
    \\# [permission]
    \\# "*" = "ask"                           # fallback action for other tools
    \\# read = "allow"                        # allow file reads without asking
    \\#
    \\# [permission.bash]
    \\# "git status*" = "allow"               # allow matching bash commands
    \\
    \\# ==============================================================================
    \\# Appearance and Interaction
    \\# ==============================================================================
    \\#
    \\# [status_line]
    \\# context = false                       # show context usage in status line
    \\# session = false                       # show session title in status line
    \\# workspace = false                     # show workspace path and Git branch
    \\
    \\# ==============================================================================
    \\# Notifications (Desktop/Terminal Sound Cues)
    \\# ==============================================================================
    \\#
    \\# [notifications]
    \\# turn_end = true              # cue when a turn ends (default: true)
    \\# attention_required = true    # cue when input is needed (default: true)
    \\# max = false                  # soft activity cues (default: false)
    \\
    \\# ==============================================================================
    \\# History and Updates
    \\# ==============================================================================
    \\#
    \\# [prompt_history]
    \\# enabled = true               # save accepted prompts and slash commands
    \\#
    \\# auto_upgrade = false         # download and install updates in background
    \\
;
