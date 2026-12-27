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

const max_providers = 32;
const max_models = 256;
pub const max_id_bytes = 64;
pub const max_model_bytes = 1024;
const max_url_bytes = 2048;
const max_env_bytes = 128;
const max_json_bytes = 1024 * 1024;

pub const ParseError = Allocator.Error || error{
    InvalidJson,
    DuplicateField,
    LimitExceeded,
    InvalidObject,
    UnknownField,
    MissingField,
    InvalidProviderId,
    InvalidProviderDisplayName,
    InvalidProtocol,
    InvalidBaseUrl,
    InsecureBaseUrl,
    InvalidAuth,
    InvalidEnvironmentName,
    InvalidSessionHeader,
    InvalidToolChoiceMode,
    InvalidModelId,
    InvalidModelMetadata,
};

pub const Protocol = enum { @"openai-chat-completions" };
pub const ToolChoiceMode = enum { omit, send };

pub const Auth = union(enum) {
    none,
    bearer: []const u8,
};

pub const ModelMetadata = struct {
    id: []const u8,
    display_name: ?[]const u8 = null,
    context_window: ?u32 = null,
    max_output_tokens: ?u32 = null,
    supports_tool_use: ?bool = null,
    supports_vision: ?bool = null,
    reasoning_efforts: []const []const u8 = &.{},
};

pub const Definition = struct {
    id: []const u8,
    protocol: Protocol,
    base_url: []const u8,
    auth: Auth,
    tool_choice_mode: ToolChoiceMode = .omit,
    reviewer_model: ?[]const u8 = null,
    display_name: ?[]const u8 = null,
    session_header: ?[]const u8 = null,
    model_metadata: []const ModelMetadata = &.{},
    pub fn displayName(self: Definition) []const u8 {
        return self.display_name orelse defaultDisplayName(self.id);
    }
    pub fn chat_url(self: Definition, alloc: Allocator) Allocator.Error![]u8 {
        return std.mem.concat(alloc, u8, &.{ self.base_url, "/chat/completions" });
    }
    pub fn model(self: Definition, id: []const u8) ?*const ModelMetadata {
        if (id.len > max_model_bytes) return null;
        for (self.model_metadata) |*metadata| {
            if (std.mem.eql(u8, metadata.id, id)) return metadata;
        }
        return null;
    }
    pub fn binding_identity(self: Definition) [32]u8 {
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        hash.update("rooie-configured-provider-v1");
        hash_part(&hash, self.id);
        hash_part(&hash, @tagName(self.protocol));
        hash_part(&hash, self.base_url);
        hash_part(&hash, @tagName(self.auth));
        switch (self.auth) {
            .none => {},
            .bearer => |env| hash_part(&hash, env),
        }
        if (self.session_header) |header| hash_part(&hash, header);
        return hash.finalResult();
    }
    fn deinit(self: Definition, alloc: Allocator) void {
        alloc.free(self.id);
        alloc.free(self.base_url);
        switch (self.auth) {
            .none => {},
            .bearer => |env| alloc.free(env),
        }
        if (self.reviewer_model) |id| alloc.free(id);
        if (self.display_name) |name| alloc.free(name);
        if (self.session_header) |header| alloc.free(header);
        for (self.model_metadata) |metadata| {
            alloc.free(metadata.id);
            if (metadata.display_name) |name| alloc.free(name);
            for (metadata.reasoning_efforts) |effort| alloc.free(effort);
            if (metadata.reasoning_efforts.len > 0) alloc.free(metadata.reasoning_efforts);
        }
        alloc.free(self.model_metadata);
    }
};

pub const Registry = struct {
    definitions: []const Definition = &.{},
    pub fn parse(alloc: Allocator, providers: std.json.Value) ParseError!Registry {
        if (providers != .object) return error.InvalidObject;
        if (providers.object.count() > max_providers) return error.LimitExceeded;
        const definitions = try alloc.alloc(Definition, providers.object.count());
        var initialized: usize = 0;
        errdefer {
            for (definitions[0..initialized]) |definition| definition.deinit(alloc);
            alloc.free(definitions);
        }
        var iterator = providers.object.iterator();
        while (iterator.next()) |entry| {
            definitions[initialized] = try parse_definition(alloc, entry.key_ptr.*, entry.value_ptr.*);
            initialized += 1;
        }
        return .{ .definitions = definitions };
    }
    pub fn parse_json(alloc: Allocator, json: []const u8) ParseError!Registry {
        if (json.len > max_json_bytes) return error.LimitExceeded;
        var parsed = std.json.parseFromSlice(std.json.Value, alloc, json, .{
            .duplicate_field_behavior = .@"error",
            .max_value_len = max_url_bytes,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.DuplicateField => return error.DuplicateField,
            error.ValueTooLong => return error.LimitExceeded,
            else => return error.InvalidJson,
        };
        defer parsed.deinit();
        return parse(alloc, parsed.value);
    }
    pub fn deinit(self: *Registry, alloc: Allocator) void {
        for (self.definitions) |definition| definition.deinit(alloc);
        alloc.free(self.definitions);
        self.* = .{};
    }
    pub fn get(self: Registry, id: []const u8) ?*const Definition {
        if (id.len > max_id_bytes) return null;
        for (self.definitions) |*definition| {
            if (std.mem.eql(u8, definition.id, id)) return definition;
        }
        return null;
    }
};

fn parse_definition(alloc: Allocator, id: []const u8, value: std.json.Value) ParseError!Definition {
    try validate_id(id);
    try check_fields(value, &.{ "protocol", "base_url", "auth", "tool_choice_mode", "reviewer_model", "display_name", "session_header", "model_metadata" });
    const protocol = try required(value, "protocol");
    if (protocol != .string or !std.mem.eql(u8, protocol.string, "openai-chat-completions")) return error.InvalidProtocol;
    const url = try required(value, "base_url");
    if (url != .string) return error.InvalidBaseUrl;
    const normalized = try validate_url(url.string);
    const auth = try parse_auth(try required(value, "auth"));
    var mode: ToolChoiceMode = .omit;
    if (value.object.get("tool_choice_mode")) |choice| {
        if (choice != .string) return error.InvalidToolChoiceMode;
        mode = if (std.mem.eql(u8, choice.string, "omit")) .omit else if (std.mem.eql(u8, choice.string, "send")) .send else return error.InvalidToolChoiceMode;
    }
    var reviewer: ?[]const u8 = null;
    if (value.object.get("reviewer_model")) |model_value| {
        if (model_value != .string) return error.InvalidModelId;
        try validate_model_id(model_value.string);
        reviewer = model_value.string;
    }
    var display_name: ?[]const u8 = null;
    if (value.object.get("display_name")) |name_value| {
        if (name_value != .string) return error.InvalidProviderDisplayName;
        try validate_display_name(name_value.string);
        display_name = name_value.string;
    }
    var session_header: ?[]const u8 = null;
    if (value.object.get("session_header")) |header_value| {
        if (header_value != .string) return error.InvalidSessionHeader;
        try validate_header_name(header_value.string);
        session_header = header_value.string;
    }
    const owned_id = try alloc.dupe(u8, id);
    errdefer alloc.free(owned_id);
    const owned_url = try alloc.dupe(u8, normalized);
    errdefer alloc.free(owned_url);
    const owned_auth: Auth = switch (auth) {
        .none => .none,
        .bearer => |env| .{ .bearer = try alloc.dupe(u8, env) },
    };
    errdefer switch (owned_auth) {
        .none => {},
        .bearer => |env| alloc.free(env),
    };
    const owned_reviewer = if (reviewer) |model_id| try alloc.dupe(u8, model_id) else null;
    errdefer if (owned_reviewer) |model_id| alloc.free(model_id);
    const owned_display_name = if (display_name) |name| try alloc.dupe(u8, name) else null;
    errdefer if (owned_display_name) |name| alloc.free(name);
    const owned_session_header = if (session_header) |header| try alloc.dupe(u8, header) else null;
    errdefer if (owned_session_header) |header| alloc.free(header);
    return .{
        .id = owned_id,
        .protocol = .@"openai-chat-completions",
        .base_url = owned_url,
        .auth = owned_auth,
        .tool_choice_mode = mode,
        .reviewer_model = owned_reviewer,
        .display_name = owned_display_name,
        .session_header = owned_session_header,
        .model_metadata = if (value.object.get("model_metadata")) |metadata| try parse_metadata(alloc, metadata) else &.{},
    };
}

fn parse_auth(value: std.json.Value) ParseError!Auth {
    try check_fields(value, &.{ "type", "env" });
    const kind = try required(value, "type");
    if (kind != .string) return error.InvalidAuth;
    if (std.mem.eql(u8, kind.string, "none")) {
        if (value.object.contains("env")) return error.InvalidAuth;
        return .none;
    }
    if (!std.mem.eql(u8, kind.string, "bearer")) return error.InvalidAuth;
    const env = try required(value, "env");
    if (env != .string) return error.InvalidEnvironmentName;
    if (env.string.len > max_env_bytes) return error.LimitExceeded;
    if (env.string.len == 0 or (!std.ascii.isAlphabetic(env.string[0]) and env.string[0] != '_')) return error.InvalidEnvironmentName;
    for (env.string) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_') return error.InvalidEnvironmentName;
    }
    return .{ .bearer = env.string };
}

fn parse_metadata(alloc: Allocator, value: std.json.Value) ParseError![]const ModelMetadata {
    if (value != .object) return error.InvalidObject;
    if (value.object.count() > max_models) return error.LimitExceeded;
    const models = try alloc.alloc(ModelMetadata, value.object.count());
    var initialized: usize = 0;
    errdefer {
        for (models[0..initialized]) |metadata| {
            alloc.free(metadata.id);
            if (metadata.display_name) |name| alloc.free(name);
            for (metadata.reasoning_efforts) |effort| alloc.free(effort);
            if (metadata.reasoning_efforts.len > 0) alloc.free(metadata.reasoning_efforts);
        }
        alloc.free(models);
    }
    var iterator = value.object.iterator();
    while (iterator.next()) |entry| {
        try validate_model_id(entry.key_ptr.*);
        const metadata = entry.value_ptr.*;
        try check_fields(metadata, &.{ "display_name", "context_window", "max_output_tokens", "supports_tool_use", "supports_vision", "reasoning_efforts" });
        const context = try positive_limit(metadata.object.get("context_window"));
        const output = try positive_limit(metadata.object.get("max_output_tokens"));
        if (context != null and output != null and output.? >= context.?) return error.InvalidModelMetadata;
        const tools = try optional_bool(metadata.object.get("supports_tool_use"));
        const vision = try optional_bool(metadata.object.get("supports_vision"));
        const model_id = try alloc.dupe(u8, entry.key_ptr.*);
        errdefer alloc.free(model_id);
        var display_name: ?[]const u8 = null;
        if (metadata.object.get("display_name")) |name_value| {
            if (name_value != .string) return error.InvalidModelMetadata;
            try validate_model_display_name(name_value.string);
            display_name = try alloc.dupe(u8, name_value.string);
        }
        errdefer if (display_name) |name| alloc.free(name);
        const reasoning_efforts = if (metadata.object.get("reasoning_efforts")) |efforts_value|
            try parse_reasoning_efforts(alloc, efforts_value)
        else
            &.{};
        errdefer {
            for (reasoning_efforts) |effort| alloc.free(effort);
            if (reasoning_efforts.len > 0) alloc.free(reasoning_efforts);
        }
        models[initialized] = .{
            .id = model_id,
            .display_name = display_name,
            .context_window = context,
            .max_output_tokens = output,
            .supports_tool_use = tools,
            .supports_vision = vision,
            .reasoning_efforts = reasoning_efforts,
        };
        initialized += 1;
    }
    return models;
}

fn positive_limit(value: ?std.json.Value) ParseError!?u32 {
    const present = value orelse return null;
    if (present != .integer or present.integer <= 0 or present.integer > std.math.maxInt(u32)) return error.InvalidModelMetadata;
    return @intCast(present.integer);
}

fn optional_bool(value: ?std.json.Value) ParseError!?bool {
    const present = value orelse return null;
    if (present != .bool) return error.InvalidModelMetadata;
    return present.bool;
}

fn check_fields(value: std.json.Value, allowed: []const []const u8) ParseError!void {
    if (value != .object) return error.InvalidObject;
    if (value.object.count() > allowed.len) return error.UnknownField;
    for (value.object.keys()) |key| {
        for (allowed) |name| {
            if (std.mem.eql(u8, key, name)) break;
        } else return error.UnknownField;
    }
}

fn required(value: std.json.Value, name: []const u8) ParseError!std.json.Value {
    return value.object.get(name) orelse error.MissingField;
}

pub fn validate_id(id: []const u8) error{ LimitExceeded, InvalidProviderId }!void {
    if (id.len > max_id_bytes) return error.LimitExceeded;
    if (id.len == 0 or !std.ascii.isAlphabetic(id[0])) return error.InvalidProviderId;
    for (id) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') return error.InvalidProviderId;
    }
}

fn validate_header_name(name: []const u8) error{InvalidSessionHeader}!void {
    if (name.len == 0 or name.len > 64) return error.InvalidSessionHeader;
    for (name) |byte| {
        if (byte <= 0x20 or byte >= 0x7f) return error.InvalidSessionHeader;
        switch (byte) {
            '(', ')', '<', '>', '@', ',', ';', ':', '\\', '"', '/', '[', ']', '?', '=', '{', '}' => return error.InvalidSessionHeader,
            else => {},
        }
    }
}

pub fn validate_display_name(name: []const u8) error{InvalidProviderDisplayName}!void {
    if (name.len == 0 or name.len > 64) return error.InvalidProviderDisplayName;
    if (!std.unicode.utf8ValidateSlice(name)) return error.InvalidProviderDisplayName;
    if (std.mem.trim(u8, name, " \t\r\n").len != name.len) return error.InvalidProviderDisplayName;
    for (name) |byte| {
        if (byte < 0x20 or byte == 0x7f) return error.InvalidProviderDisplayName;
    }
}

fn defaultDisplayName(id: []const u8) []const u8 {
    const known = [_]struct { id: []const u8, name: []const u8 }{
        .{ .id = "openrouter", .name = "OpenRouter" },
        .{ .id = "openai", .name = "OpenAI" },
        .{ .id = "anthropic", .name = "Anthropic" },
        .{ .id = "deepseek", .name = "DeepSeek" },
        .{ .id = "google", .name = "Google" },
        .{ .id = "gemini", .name = "Gemini" },
        .{ .id = "mistral", .name = "Mistral" },
        .{ .id = "mistralai", .name = "Mistral" },
        .{ .id = "groq", .name = "Groq" },
        .{ .id = "xai", .name = "xAI" },
        .{ .id = "x-ai", .name = "xAI" },
        .{ .id = "ollama", .name = "Ollama" },
        .{ .id = "lmstudio", .name = "LM Studio" },
        .{ .id = "lm-studio", .name = "LM Studio" },
        .{ .id = "together", .name = "Together" },
        .{ .id = "fireworks", .name = "Fireworks" },
        .{ .id = "perplexity", .name = "Perplexity" },
        .{ .id = "azure", .name = "Azure" },
        .{ .id = "vllm", .name = "vLLM" },
    };
    for (known) |entry| {
        if (std.ascii.eqlIgnoreCase(id, entry.id)) return entry.name;
    }
    return id;
}

pub fn valid_reasoning_effort_name(raw: []const u8) bool {
    if (raw.len == 0 or raw.len > 64) return false;
    if (std.ascii.eqlIgnoreCase(raw, "auto") or
        std.ascii.eqlIgnoreCase(raw, "adaptive") or
        std.ascii.eqlIgnoreCase(raw, "default")) return false;
    for (raw) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '_' and byte != '.') return false;
    }
    return true;
}

fn parse_reasoning_efforts(alloc: Allocator, value: std.json.Value) ParseError![]const []const u8 {
    if (value != .array or value.array.items.len > 16) return error.InvalidModelMetadata;
    const items = try alloc.alloc([]const u8, value.array.items.len);
    var initialized: usize = 0;
    errdefer {
        for (items[0..initialized]) |item| alloc.free(item);
        alloc.free(items);
    }
    for (value.array.items) |entry| {
        if (entry != .string or !valid_reasoning_effort_name(entry.string)) return error.InvalidModelMetadata;
        for (items[0..initialized]) |existing| {
            if (std.ascii.eqlIgnoreCase(existing, entry.string)) return error.InvalidModelMetadata;
        }
        items[initialized] = try alloc.dupe(u8, entry.string);
        initialized += 1;
    }
    return items;
}

pub fn validate_model_display_name(name: []const u8) error{InvalidModelMetadata}!void {
    if (name.len == 0 or name.len > 128) return error.InvalidModelMetadata;
    if (!std.unicode.utf8ValidateSlice(name)) return error.InvalidModelMetadata;
    if (std.mem.trim(u8, name, " \t\r\n").len != name.len) return error.InvalidModelMetadata;
    for (name) |byte| {
        if (byte < 0x20 or byte == 0x7f) return error.InvalidModelMetadata;
    }
}

pub fn validate_model_id(id: []const u8) error{ LimitExceeded, InvalidModelId }!void {
    if (id.len > max_model_bytes) return error.LimitExceeded;
    if (id.len == 0 or !std.unicode.utf8ValidateSlice(id)) return error.InvalidModelId;
    if (std.mem.trim(u8, id, " \t\r\n").len != id.len) return error.InvalidModelId;
    for (id) |byte| {
        if (byte < 0x20 or byte == 0x7f) return error.InvalidModelId;
    }
}

fn validate_url(url: []const u8) ParseError![]const u8 {
    if (url.len > max_url_bytes) return error.LimitExceeded;
    for (url) |byte| {
        if (byte <= 0x20 or byte >= 0x7f or byte == '\\') return error.InvalidBaseUrl;
    }
    const uri = std.Uri.parse(url) catch return error.InvalidBaseUrl;
    if (uri.user != null or uri.password != null or uri.query != null or uri.fragment != null) return error.InvalidBaseUrl;
    const host = (uri.host orelse return error.InvalidBaseUrl).percent_encoded;
    if (host.len == 0) return error.InvalidBaseUrl;
    const rest = url[uri.scheme.len + 1 ..];
    if (!std.mem.startsWith(u8, rest, "//")) return error.InvalidBaseUrl;
    const authority = rest[2 .. 2 + (std.mem.findScalar(u8, rest[2..], '/') orelse rest.len - 2)];
    if (!std.mem.startsWith(u8, authority, host)) return error.InvalidBaseUrl;
    const port = authority[host.len..];
    if (port.len != 0) {
        if (port[0] != ':' or port.len < 2 or port.len > 6) return error.InvalidBaseUrl;
        for (port[1..]) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidBaseUrl;
        const number = std.fmt.parseInt(u16, port[1..], 10) catch return error.InvalidBaseUrl;
        if (number == 0) return error.InvalidBaseUrl;
    }
    if (host[0] == '[') {
        if (host.len < 3 or host[host.len - 1] != ']') return error.InvalidBaseUrl;
        _ = std.Io.net.Ip6Address.parse(host[1 .. host.len - 1], 0) catch return error.InvalidBaseUrl;
    } else {
        if (host.len > 253) return error.InvalidBaseUrl;
        var labels = std.mem.splitScalar(u8, host, '.');
        while (labels.next()) |label| {
            if (label.len == 0 or label.len > 63 or label[0] == '-' or label[label.len - 1] == '-') return error.InvalidBaseUrl;
            for (label) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '-') return error.InvalidBaseUrl;
        }
    }
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "https")) {
        if (!std.ascii.eqlIgnoreCase(uri.scheme, "http")) return error.InsecureBaseUrl;
        if (!std.mem.eql(u8, host, "127.0.0.1") and !std.mem.eql(u8, host, "[::1]") and !std.ascii.eqlIgnoreCase(host, "localhost")) return error.InsecureBaseUrl;
    }
    const path = uri.path.percent_encoded;
    var index: usize = 0;
    while (index < path.len) : (index += 1) {
        const byte = path[index];
        if (byte == '%') {
            if (path.len - index < 3) return error.InvalidBaseUrl;
            const decoded = std.fmt.parseInt(u8, path[index + 1 ..][0..2], 16) catch return error.InvalidBaseUrl;
            if (!std.ascii.isHex(path[index + 1]) or !std.ascii.isHex(path[index + 2]) or decoded < 0x20 or decoded == 0x7f) return error.InvalidBaseUrl;
            index += 2;
        } else if (!std.ascii.isAlphanumeric(byte) and std.mem.findScalar(u8, "/-._~!$&'()*+,;=:@", byte) == null) return error.InvalidBaseUrl;
    }
    return if (std.mem.endsWith(u8, url, "/")) url[0 .. url.len - 1] else url;
}

fn hash_part(hash: *std.crypto.hash.sha2.Sha256, part: []const u8) void {
    var length: [8]u8 = undefined;
    std.mem.writeInt(u64, &length, @intCast(part.len), .big);
    hash.update(&length);
    hash.update(part);
}

const test_json =
    \\{"local":{"protocol":"openai-chat-completions","base_url":"http://localhost:11434/v1/","auth":{"type":"none"}},
    \\"router":{"protocol":"openai-chat-completions","base_url":"https://openrouter.ai/api/v1","auth":{"type":"bearer","env":"OPENROUTER_API_KEY"},"tool_choice_mode":"send","reviewer_model":"openai/review","model_metadata":{"openai/gpt-4.1":{"context_window":8192,"max_output_tokens":1024,"supports_tool_use":true,"supports_vision":false},"unknown":{}}}}
;

fn test_allocations(alloc: Allocator) !void {
    var registry = try Registry.parse_json(alloc, test_json);
    defer registry.deinit(alloc);
    const definition = registry.get("router").?;
    const chat = try definition.chat_url(alloc);
    defer alloc.free(chat);
    _ = definition.binding_identity();
}

const test_required_fields = "\"protocol\":\"openai-chat-completions\",\"base_url\":\"https://example.com/v1\",\"auth\":{\"type\":\"none\"}";

fn test_invalid_allocations(alloc: Allocator) !void {
    const json = "{\"first\":{" ++ test_required_fields ++ "},\"second\":{" ++ test_required_fields ++ ",\"model_metadata\":{\"valid\":{},\"invalid\":{\"max_output_tokens\":0}}}}";
    var registry = Registry.parse_json(alloc, json) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidModelMetadata => return,
        else => return err,
    };
    defer registry.deinit(alloc);
    return error.TestUnexpectedResult;
}
