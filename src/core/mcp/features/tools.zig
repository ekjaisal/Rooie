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
const catalog_freshness = @import("../catalog_freshness.zig");
const json_number = @import("../json_number.zig");
const mcp_contract = @import("../mcp_contract.zig");
const mrtr = @import("../mrtr.zig");
const mem_utils = @import("../../shared/mem_utils.zig");
const sort_utils = @import("../../shared/sort_utils.zig");

const Allocator = std.mem.Allocator;

pub const Protocol = enum { legacy, modern };

pub const Limits = struct {
    max_pages: usize = 64,
    max_tools: usize = 2048,
    max_cursor_bytes: usize = 4096,
    max_name_bytes: usize = 256,
    max_title_bytes: usize = 4096,
    max_description_bytes: usize = 64 * 1024,
    max_icons: usize = 16,
    max_icon_sizes: usize = 16,
    max_metadata_bytes: usize = 128 * 1024,
    max_content_items: usize = 256,
    max_content_field_bytes: usize = 1024 * 1024,
    max_image_bytes: usize = @import("../../images/image_data.zig").max_encoded_image_bytes,
    max_input_requests: usize = 32,
    max_request_state_bytes: usize = 64 * 1024,
    max_schema_bytes: usize = 256 * 1024,
    max_argument_bytes: usize = 1024 * 1024,
};

pub const Error = error{
    InvalidEnvelope,
    ProtocolFailure,
    InvalidListResult,
    InvalidTool,
    DuplicateTool,
    DuplicateCursor,
    InconsistentCacheScope,
    PaginationLimitExceeded,
    ToolLimitExceeded,
    InvalidCallResult,
    UnsupportedResultType,
    InvalidContent,
    InvalidSchema,
    UnsupportedDialect,
    SchemaLimitExceeded,
    InstanceLimitExceeded,
    InvalidJson,
    InvalidInputRequired,
    MetadataLimitExceeded,
} || mrtr.Error || Allocator.Error || std.Io.Writer.Error;

pub const CacheScope = enum { private, public };

pub const Tool = struct {
    name: []u8,
    title: ?[]u8 = null,
    description: []u8,
    input_schema_json: []u8,
    output_schema_json: ?[]u8 = null,
    icons_json: ?[]u8 = null,
    annotations_json: ?[]u8 = null,
    metadata_json: ?[]u8 = null,
    pub fn deinit(self: *Tool, alloc: Allocator) void {
        alloc.free(self.name);
        if (self.title) |value| alloc.free(value);
        alloc.free(self.description);
        alloc.free(self.input_schema_json);
        if (self.output_schema_json) |value| alloc.free(value);
        if (self.icons_json) |value| alloc.free(value);
        if (self.annotations_json) |value| alloc.free(value);
        if (self.metadata_json) |value| alloc.free(value);
        self.* = undefined;
    }
};

pub const Page = struct {
    tools: []Tool,
    next_cursor: ?[]u8 = null,
    ttl_ms: u64 = 0,
    ttl_present: bool = false,
    cache_scope: CacheScope = .private,
    pub fn deinit(self: *Page, alloc: Allocator) void {
        for (self.tools) |*tool| tool.deinit(alloc);
        alloc.free(self.tools);
        if (self.next_cursor) |cursor| alloc.free(cursor);
        self.* = undefined;
    }
};

pub const Catalog = struct {
    tools: []Tool,
    fetched_at_ms: u64,
    expires_at_ms: u64,
    cache_scope: CacheScope,
    pub fn deinit(self: *Catalog, alloc: Allocator) void {
        for (self.tools) |*tool| tool.deinit(alloc);
        alloc.free(self.tools);
        self.* = undefined;
    }
};

pub const CatalogBuilder = struct {
    tools: std.ArrayList(Tool) = .empty,
    cursors: std.StringHashMap(void),
    next_cursor: ?[]const u8 = null,
    protocol: Protocol,
    pages: usize = 0,
    first_received_at_ms: ?u64 = null,
    expires_at_ms: ?u64 = null,
    cache_scope: ?CacheScope = null,
    pub fn init(alloc: Allocator, protocol: Protocol) CatalogBuilder {
        return .{
            .cursors = std.StringHashMap(void).init(alloc),
            .protocol = protocol,
        };
    }
    pub fn deinit(self: *CatalogBuilder, alloc: Allocator) void {
        for (self.tools.items) |*tool| tool.deinit(alloc);
        self.tools.deinit(alloc);
        var iterator = self.cursors.keyIterator();
        while (iterator.next()) |cursor| alloc.free(cursor.*);
        self.cursors.deinit();
        self.* = undefined;
    }
    pub fn appendResponse(self: *CatalogBuilder, alloc: Allocator, response: []const u8, received_at_ms: u64, limits: Limits) Error!bool {
        var page = try parseListPage(alloc, response, self.protocol, limits);
        defer page.deinit(alloc);
        try self.appendPage(alloc, &page, received_at_ms, limits);
        return self.next_cursor == null;
    }
    pub fn appendPage(
        self: *CatalogBuilder,
        alloc: Allocator,
        page: *Page,
        received_at_ms: u64,
        limits: Limits,
    ) Error!void {
        self.pages = std.math.add(usize, self.pages, 1) catch
            return error.PaginationLimitExceeded;
        if (self.pages > limits.max_pages) return error.PaginationLimitExceeded;
        const total = std.math.add(usize, self.tools.items.len, page.tools.len) catch
            return error.ToolLimitExceeded;
        if (total > limits.max_tools) return error.ToolLimitExceeded;
        if (page.next_cursor) |cursor| {
            if (self.cursors.contains(cursor)) return error.DuplicateCursor;
        }
        if (self.cache_scope) |scope| {
            if (scope != page.cache_scope) return error.InconsistentCacheScope;
        } else {
            self.cache_scope = page.cache_scope;
        }
        if (self.first_received_at_ms == null) {
            self.first_received_at_ms = received_at_ms;
        }
        const page_expiry_ms = catalog_freshness.pageExpiry(
            switch (self.protocol) {
                .legacy => .legacy,
                .modern => .modern,
            },
            received_at_ms,
            page.ttl_present,
            page.ttl_ms,
        );
        self.expires_at_ms = catalog_freshness.earliestExpiry(
            self.expires_at_ms,
            page_expiry_ms,
        );
        for (page.tools, 0..) |tool, index| {
            for (self.tools.items) |existing| {
                if (std.mem.eql(u8, existing.name, tool.name)) return error.DuplicateTool;
            }
            for (page.tools[0..index]) |previous| {
                if (std.mem.eql(u8, previous.name, tool.name)) return error.DuplicateTool;
            }
        }
        try self.tools.ensureUnusedCapacity(alloc, page.tools.len);
        for (page.tools) |*tool| {
            self.tools.appendAssumeCapacity(tool.*);
            tool.* = undefined;
        }
        alloc.free(page.tools);
        page.tools = &.{};
        if (page.next_cursor) |cursor| {
            try self.cursors.put(cursor, {});
            self.next_cursor = cursor;
            page.next_cursor = null;
        } else self.next_cursor = null;
    }
    pub fn finish(self: *CatalogBuilder, alloc: Allocator) Error!Catalog {
        if (self.pages == 0) return error.InvalidListResult;
        sort_utils.sort(Tool, self.tools.items, {}, lessThanTool);
        return .{
            .tools = try self.tools.toOwnedSlice(alloc),
            .fetched_at_ms = self.first_received_at_ms.?,
            .expires_at_ms = self.expires_at_ms.?,
            .cache_scope = self.cache_scope orelse .private,
        };
    }
};

pub const ProtocolError = struct {
    code: i64,
    message: []u8,
    data_json: ?[]u8 = null,
    pub fn deinit(self: *ProtocolError, alloc: Allocator) void {
        alloc.free(self.message);
        if (self.data_json) |value| alloc.free(value);
        self.* = undefined;
    }
};

pub const InputRequest = mrtr.InputRequest;
pub const InputRequired = mrtr.InputRequired;

pub const CompleteResult = struct {
    result_json: []u8,
    is_error: bool,
    pub fn deinit(self: *CompleteResult, alloc: Allocator) void {
        alloc.free(self.result_json);
        self.* = undefined;
    }
};

pub const CallOutcome = union(enum) {
    complete: CompleteResult,
    input_required: InputRequired,
    protocol_failure: ProtocolError,
    pub fn deinit(self: *CallOutcome, alloc: Allocator) void {
        switch (self.*) {
            .complete => |*value| value.deinit(alloc),
            .input_required => |*value| value.deinit(alloc),
            .protocol_failure => |*value| value.deinit(alloc),
        }
        self.* = undefined;
    }
};

pub fn parseListPage(
    alloc: Allocator,
    response: []const u8,
    protocol: Protocol,
    limits: Limits,
) Error!Page {
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, response, .{
        .parse_numbers = false,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidEnvelope,
    };
    defer parsed.deinit();
    mcp_contract.validateJsonRpcResponseEnvelope(parsed.value) catch
        return error.InvalidEnvelope;
    if (parsed.value.object.get("error") != null) return error.ProtocolFailure;
    const result = parsed.value.object.get("result") orelse return error.InvalidListResult;
    if (result != .object) return error.InvalidListResult;
    try requireCompleteResult(result, protocol);
    const tools_value = result.object.get("tools") orelse return error.InvalidListResult;
    if (tools_value != .array or tools_value.array.items.len > limits.max_tools) {
        return error.InvalidListResult;
    }
    const tools = try alloc.alloc(Tool, tools_value.array.items.len);
    var parsed_count: usize = 0;
    errdefer {
        for (tools[0..parsed_count]) |*tool| tool.deinit(alloc);
        alloc.free(tools);
    }
    for (tools_value.array.items, 0..) |value, index| {
        tools[index] = try parseTool(alloc, value, limits);
        parsed_count += 1;
    }
    var next_cursor: ?[]u8 = null;
    errdefer if (next_cursor) |value| mem_utils.free(alloc, value);
    if (result.object.get("nextCursor")) |cursor| {
        if (cursor != .string or cursor.string.len > limits.max_cursor_bytes) {
            return error.InvalidListResult;
        }
        next_cursor = try alloc.dupe(u8, cursor.string);
    }
    const ttl_value = result.object.get("ttlMs");
    const ttl_ms = if (ttl_value) |value|
        ttlMilliseconds(alloc, value) orelse return error.InvalidListResult
    else
        0;
    const cache_scope: CacheScope = if (result.object.get("cacheScope")) |value| blk: {
        if (value != .string) return error.InvalidListResult;
        if (std.mem.eql(u8, value.string, "public")) break :blk .public;
        if (std.mem.eql(u8, value.string, "private")) break :blk .private;
        return error.InvalidListResult;
    } else .private;
    return .{
        .tools = tools,
        .next_cursor = next_cursor,
        .ttl_ms = ttl_ms,
        .ttl_present = ttl_value != null,
        .cache_scope = cache_scope,
    };
}

pub fn parseCallOutcome(
    alloc: Allocator,
    response: []const u8,
    protocol: Protocol,
    output_schema_json: ?[]const u8,
    max_result_bytes: usize,
    limits: Limits,
) Error!CallOutcome {
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, response, .{
        .parse_numbers = false,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidEnvelope,
    };
    defer parsed.deinit();
    mcp_contract.validateJsonRpcResponseEnvelope(parsed.value) catch
        return error.InvalidEnvelope;
    if (parsed.value.object.get("error")) |protocol_error| {
        return .{ .protocol_failure = try parseProtocolError(alloc, protocol_error, limits) };
    }
    const result = parsed.value.object.get("result") orelse return error.InvalidCallResult;
    if (result != .object) return error.InvalidCallResult;
    const result_type = result.object.get("resultType");
    if (result_type) |value| {
        if (value != .string) return error.InvalidCallResult;
        if (std.mem.eql(u8, value.string, "input_required")) {
            if (protocol != .modern) return error.UnsupportedResultType;
            return .{ .input_required = try mrtr.parseInputRequired(
                alloc,
                result,
                mrtrLimits(limits),
            ) };
        }
        if (!std.mem.eql(u8, value.string, "complete")) return error.UnsupportedResultType;
    }
    const content = result.object.get("content") orelse return error.InvalidCallResult;
    if (content != .array or content.array.items.len > limits.max_content_items) {
        return error.InvalidContent;
    }
    for (content.array.items) |item| try validateContentItem(alloc, item, limits);
    const is_error = if (result.object.get("isError")) |value| blk: {
        if (value != .bool) return error.InvalidCallResult;
        break :blk value.bool;
    } else false;
    _ = output_schema_json;
    const serialization_limit = std.math.add(usize, max_result_bytes, 16 * 1024) catch
        return error.MetadataLimitExceeded;
    const result_json = try stringifyValueAlloc(alloc, result, serialization_limit);
    return .{ .complete = .{
        .result_json = result_json,
        .is_error = is_error,
    } };
}

pub fn validateArguments(alloc: Allocator, arguments_json: []const u8, limits: Limits) Error!void {
    if (arguments_json.len > limits.max_argument_bytes) return error.InstanceLimitExceeded;
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, arguments_json, .{ .parse_numbers = false }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return error.InvalidJson;
    };
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidJson;
    var remaining: usize = 4096;
    checkValueBounds(parsed.value, 0, &remaining) catch return error.InstanceLimitExceeded;
}

fn checkValueBounds(value: std.json.Value, depth: usize, remaining: *usize) error{SchemaLimitExceeded}!void {
    if (depth > 64 or remaining.* == 0) return error.SchemaLimitExceeded;
    remaining.* -= 1;
    switch (value) {
        .array => |array| for (array.items) |item| {
            try checkValueBounds(item, depth + 1, remaining);
        },
        .object => |object| {
            var iterator = object.iterator();
            while (iterator.next()) |entry| try checkValueBounds(entry.value_ptr.*, depth + 1, remaining);
        },
        else => {},
    }
}

fn prepareSchema(schema: std.json.Value, object_root: bool) Error!void {
    if (schema != .object) return error.InvalidSchema;
    if (object_root) {
        const kind = schema.object.get("type") orelse return error.InvalidSchema;
        if (kind != .string or !std.mem.eql(u8, kind.string, "object")) return error.InvalidSchema;
    }
    if (schema.object.get("$schema")) |dialect| {
        if (dialect != .string) return error.InvalidSchema;
        const uri = std.mem.trimEnd(u8, dialect.string, "#");
        if (!std.mem.eql(u8, uri, "https://json-schema.org/draft/2020-12/schema") and
            !std.mem.eql(u8, uri, "http://json-schema.org/draft-07/schema")) return error.UnsupportedDialect;
    }
    var remaining: usize = 4096;
    try checkValueBounds(schema, 0, &remaining);
}

pub fn buildListRequest(
    alloc: Allocator,
    request_id: u64,
    protocol: Protocol,
    cursor: ?[]const u8,
    write_modern_metadata: *const fn (*std.Io.Writer) anyerror!void,
) ![]u8 {
    var output: std.Io.Writer.Allocating = .init(alloc);
    defer output.deinit();
    try output.writer.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
    try output.writer.print("{d}", .{request_id});
    try output.writer.writeAll(",\"method\":\"tools/list\",\"params\":{");
    var wrote_param = false;
    if (protocol == .modern) {
        try output.writer.writeAll("\"_meta\":");
        try write_modern_metadata(&output.writer);
        wrote_param = true;
    }
    if (cursor) |value| {
        if (wrote_param) try output.writer.writeByte(',');
        try output.writer.writeAll("\"cursor\":");
        try std.json.Stringify.value(value, .{}, &output.writer);
    }
    try output.writer.writeAll("}}");
    return try output.toOwnedSlice();
}

fn parseTool(alloc: Allocator, value: std.json.Value, limits: Limits) Error!Tool {
    if (value != .object) return error.InvalidTool;
    const name_value = value.object.get("name") orelse return error.InvalidTool;
    if (name_value != .string or name_value.string.len == 0 or name_value.string.len > limits.max_name_bytes) {
        return error.InvalidTool;
    }
    const description_value = value.object.get("description");
    if (description_value) |description| {
        if (description != .string or description.string.len > limits.max_description_bytes) return error.InvalidTool;
    }
    const title_value = value.object.get("title");
    if (title_value) |title| {
        if (title != .string or title.string.len > limits.max_title_bytes) return error.InvalidTool;
    }
    const input_schema = value.object.get("inputSchema") orelse return error.InvalidTool;
    try prepareSchema(input_schema, true);
    if (value.object.get("outputSchema")) |output_schema| {
        try prepareSchema(output_schema, false);
    }
    if (value.object.get("icons")) |icons| try validateIcons(icons, limits);
    if (value.object.get("annotations")) |annotations| try validateToolAnnotations(annotations, limits);
    if (value.object.get("_meta")) |metadata| if (metadata != .object) return error.InvalidTool;
    const name = try alloc.dupe(u8, name_value.string);
    errdefer mem_utils.free(alloc, name);
    const title = if (title_value) |title| try alloc.dupe(u8, title.string) else null;
    errdefer if (title) |owned| mem_utils.free(alloc, owned);
    const description = try alloc.dupe(u8, if (description_value) |description| description.string else "");
    errdefer mem_utils.free(alloc, description);
    const input_schema_json = try stringifyValueAlloc(alloc, input_schema, limits.max_schema_bytes);
    errdefer mem_utils.free(alloc, input_schema_json);
    const output_schema_json = if (value.object.get("outputSchema")) |output_schema|
        try stringifyValueAlloc(alloc, output_schema, limits.max_schema_bytes)
    else
        null;
    errdefer if (output_schema_json) |owned| mem_utils.free(alloc, owned);
    const icons_json = if (value.object.get("icons")) |icons|
        try stringifyValueAlloc(alloc, icons, limits.max_metadata_bytes)
    else
        null;
    errdefer if (icons_json) |owned| mem_utils.free(alloc, owned);
    const annotations_json = if (value.object.get("annotations")) |annotations|
        try stringifyValueAlloc(alloc, annotations, limits.max_metadata_bytes)
    else
        null;
    errdefer if (annotations_json) |owned| mem_utils.free(alloc, owned);
    const metadata_json = if (value.object.get("_meta")) |metadata|
        try stringifyValueAlloc(alloc, metadata, limits.max_metadata_bytes)
    else
        null;
    errdefer if (metadata_json) |owned| mem_utils.free(alloc, owned);
    return .{
        .name = name,
        .title = title,
        .description = description,
        .input_schema_json = input_schema_json,
        .output_schema_json = output_schema_json,
        .icons_json = icons_json,
        .annotations_json = annotations_json,
        .metadata_json = metadata_json,
    };
}

fn parseProtocolError(alloc: Allocator, value: std.json.Value, limits: Limits) Error!ProtocolError {
    if (value != .object) return error.InvalidEnvelope;
    const code = value.object.get("code") orelse return error.InvalidEnvelope;
    const message = value.object.get("message") orelse return error.InvalidEnvelope;
    const parsed_code: i64 = switch (code) {
        .integer => |number| number,
        .number_string => |number| std.fmt.parseInt(i64, number, 10) catch
            return error.InvalidEnvelope,
        else => return error.InvalidEnvelope,
    };
    if (message != .string or message.string.len > limits.max_description_bytes) {
        return error.InvalidEnvelope;
    }
    const owned_message = try alloc.dupe(u8, message.string);
    errdefer mem_utils.free(alloc, owned_message);
    const data_json = if (value.object.get("data")) |data|
        try stringifyValueAlloc(alloc, data, limits.max_metadata_bytes)
    else
        null;
    return .{ .code = parsed_code, .message = owned_message, .data_json = data_json };
}

fn validateContentItem(alloc: Allocator, value: std.json.Value, limits: Limits) Error!void {
    if (value != .object) return error.InvalidContent;
    const type_value = value.object.get("type") orelse return error.InvalidContent;
    if (type_value != .string) return error.InvalidContent;
    if (value.object.get("annotations")) |annotations| try validateAnnotations(annotations, limits);
    if (value.object.get("_meta")) |metadata| {
        if (metadata != .object) return error.InvalidContent;
        _ = try boundedJsonLength(metadata, limits.max_metadata_bytes);
    }
    if (std.mem.eql(u8, type_value.string, "text")) {
        _ = try requireBoundedString(value.object, "text", limits.max_content_field_bytes);
        return;
    }
    if (std.mem.eql(u8, type_value.string, "image") or std.mem.eql(u8, type_value.string, "audio")) {
        const data = try requireBoundedString(value.object, "data", if (std.mem.eql(u8, type_value.string, "image")) limits.max_image_bytes else limits.max_content_field_bytes);
        _ = try requireBoundedString(value.object, "mimeType", limits.max_title_bytes);
        if (!try validBase64(alloc, data)) return error.InvalidContent;
        return;
    }
    if (std.mem.eql(u8, type_value.string, "resource_link")) {
        try validateResourceLink(alloc, value.object, limits);
        return;
    }
    if (std.mem.eql(u8, type_value.string, "resource")) {
        const resource = value.object.get("resource") orelse return error.InvalidContent;
        try validateEmbeddedResource(alloc, resource, limits);
        return;
    }
    return error.InvalidContent;
}

fn mrtrLimits(limits: Limits) mrtr.Limits {
    return .{
        .max_requests = limits.max_input_requests,
        .max_name_bytes = limits.max_name_bytes,
        .max_json_bytes = limits.max_metadata_bytes,
        .max_string_bytes = limits.max_request_state_bytes,
        .max_collection_items = limits.max_content_items,
    };
}

fn validateResourceLink(alloc: Allocator, object: std.json.ObjectMap, limits: Limits) Error!void {
    _ = try requireBoundedString(object, "uri", limits.max_content_field_bytes);
    _ = try requireBoundedString(object, "name", limits.max_title_bytes);
    try optionalBoundedString(object, "title", limits.max_title_bytes);
    try optionalBoundedString(object, "description", limits.max_description_bytes);
    try optionalBoundedString(object, "mimeType", limits.max_title_bytes);
    if (object.get("icons")) |icons| try validateIcons(icons, limits);
    if (object.get("size")) |size| _ = nonNegativeU64(alloc, size) orelse return error.InvalidContent;
}

fn validateEmbeddedResource(alloc: Allocator, value: std.json.Value, limits: Limits) Error!void {
    if (value != .object) return error.InvalidContent;
    _ = try requireBoundedString(value.object, "uri", limits.max_content_field_bytes);
    try optionalBoundedString(value.object, "mimeType", limits.max_title_bytes);
    if (value.object.get("_meta")) |metadata| {
        if (metadata != .object) return error.InvalidContent;
        _ = try boundedJsonLength(metadata, limits.max_metadata_bytes);
    }
    const text = value.object.get("text");
    const blob = value.object.get("blob");
    if ((text == null) == (blob == null)) return error.InvalidContent;
    if (text) |content| {
        if (content != .string or content.string.len > limits.max_content_field_bytes) {
            return error.InvalidContent;
        }
    }
    if (blob) |content| {
        if (content != .string or content.string.len > limits.max_content_field_bytes or
            !try validBase64(alloc, content.string))
        {
            return error.InvalidContent;
        }
    }
}

fn validateIcons(value: std.json.Value, limits: Limits) Error!void {
    if (value != .array or value.array.items.len > limits.max_icons) return error.InvalidTool;
    for (value.array.items) |icon| {
        if (icon != .object) return error.InvalidTool;
        _ = requireBoundedString(icon.object, "src", limits.max_content_field_bytes) catch return error.InvalidTool;
        optionalBoundedString(icon.object, "mimeType", limits.max_title_bytes) catch return error.InvalidTool;
        if (icon.object.get("sizes")) |sizes| {
            if (sizes != .array or sizes.array.items.len > limits.max_icon_sizes) return error.InvalidTool;
            for (sizes.array.items) |size| {
                if (size != .string or size.string.len > limits.max_title_bytes) return error.InvalidTool;
            }
        }
        if (icon.object.get("theme")) |theme| {
            if (theme != .string or
                (!std.mem.eql(u8, theme.string, "light") and !std.mem.eql(u8, theme.string, "dark")))
            {
                return error.InvalidTool;
            }
        }
    }
}

fn validateToolAnnotations(value: std.json.Value, limits: Limits) Error!void {
    if (value != .object) return error.InvalidTool;
    optionalBoundedString(value.object, "title", limits.max_title_bytes) catch return error.InvalidTool;
    const booleans = [_][]const u8{ "readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint" };
    for (booleans) |name| if (value.object.get(name)) |hint| if (hint != .bool) return error.InvalidTool;
    _ = try boundedJsonLength(value, limits.max_metadata_bytes);
}

fn validateAnnotations(value: std.json.Value, limits: Limits) Error!void {
    if (value != .object) return error.InvalidContent;
    if (value.object.get("audience")) |audience| {
        if (audience != .array or audience.array.items.len > 2) return error.InvalidContent;
        for (audience.array.items) |role| {
            if (role != .string or
                (!std.mem.eql(u8, role.string, "user") and !std.mem.eql(u8, role.string, "assistant")))
            {
                return error.InvalidContent;
            }
        }
    }
    if (value.object.get("priority")) |priority| {
        const number = jsonNumber(priority) orelse return error.InvalidContent;
        if (number < 0 or number > 1) return error.InvalidContent;
    }
    try optionalBoundedString(value.object, "lastModified", limits.max_title_bytes);
    _ = try boundedJsonLength(value, limits.max_metadata_bytes);
}

fn requireCompleteResult(result: std.json.Value, protocol: Protocol) Error!void {
    _ = protocol;
    if (result.object.get("resultType")) |value| {
        if (value != .string or !std.mem.eql(u8, value.string, "complete")) {
            return error.UnsupportedResultType;
        }
    }
}

fn requireBoundedString(object: std.json.ObjectMap, name: []const u8, max_bytes: usize) Error![]const u8 {
    const value = object.get(name) orelse return error.InvalidContent;
    if (value != .string or value.string.len > max_bytes) return error.InvalidContent;
    return value.string;
}

fn optionalBoundedString(object: std.json.ObjectMap, name: []const u8, max_bytes: usize) Error!void {
    if (object.get(name)) |value| {
        if (value != .string or value.string.len > max_bytes) return error.InvalidContent;
    }
}

fn boundedJsonLength(value: std.json.Value, max_bytes: usize) Error!usize {
    var counter: std.Io.Writer.Discarding = .init(&.{});
    std.json.Stringify.value(value, .{}, &counter.writer) catch return error.MetadataLimitExceeded;
    if (counter.fullCount() > max_bytes) return error.MetadataLimitExceeded;
    return @intCast(counter.fullCount());
}

fn stringifyValueAlloc(alloc: Allocator, value: std.json.Value, max_bytes: usize) Error![]u8 {
    var output: std.Io.Writer.Allocating = .init(alloc);
    defer output.deinit();
    std.json.Stringify.value(value, .{}, &output.writer) catch |err| switch (err) {
        error.WriteFailed => return error.OutOfMemory,
    };
    if (output.writer.buffered().len > max_bytes) return error.MetadataLimitExceeded;
    return try output.toOwnedSlice();
}

fn validBase64(alloc: Allocator, value: []const u8) Error!bool {
    const decoded_len = std.base64.standard.Decoder.calcSizeForSlice(value) catch return false;
    const decoded = try alloc.alloc(u8, decoded_len);
    defer alloc.free(decoded);
    std.base64.standard.Decoder.decode(decoded, value) catch return false;
    return true;
}

fn nonNegativeU64(alloc: Allocator, value: std.json.Value) ?u64 {
    const parsed = json_number.fromValue(alloc, value, .{}) catch return null;
    if (parsed == null) return null;
    var number = parsed.?;
    defer number.deinit(alloc);
    const result = number.toNonNegativeUsize() orelse return null;
    return std.math.cast(u64, result);
}

fn ttlMilliseconds(alloc: Allocator, value: std.json.Value) ?u64 {
    const parsed = json_number.fromValue(alloc, value, .{}) catch return null;
    if (parsed == null) return null;
    var number = parsed.?;
    defer number.deinit(alloc);
    if (number.negative) return 0;
    const result = number.toNonNegativeUsize() orelse return null;
    return std.math.cast(u64, result);
}

fn jsonNumber(value: std.json.Value) ?f64 {
    return switch (value) {
        .integer => |number| @floatFromInt(number),
        .float => |number| if (std.math.isFinite(number)) number else null,
        .number_string => |number| std.fmt.parseFloat(f64, number) catch null,
        else => null,
    };
}

fn lessThanTool(_: void, left: Tool, right: Tool) bool {
    return std.mem.order(u8, left.name, right.name) == .lt;
}

fn noopMetadata(_: *std.Io.Writer) anyerror!void {}

fn checkToolParsingAllocationFailures(alloc: Allocator) !void {
    var page = try parseListPage(
        alloc,
        \\{"jsonrpc":"2.0","id":1,"result":{"tools":[{"name":"echo","title":"Echo","description":"Echo input","icons":[{"src":"data:image/png;base64,AA=="}],"annotations":{"readOnlyHint":true},"inputSchema":{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]},"outputSchema":{"type":"object"},"_meta":{"vendor":"test"}}]}}
    ,
        .modern,
        .{},
    );
    defer page.deinit(alloc);
    var outcome = try parseCallOutcome(
        alloc,
        \\{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"image","data":"AA==","mimeType":"image/png"}],"structuredContent":{}}}
    ,
        .modern,
        page.tools[0].output_schema_json,
        64 * 1024,
        .{},
    );
    defer outcome.deinit(alloc);
}

fn fuzzListPageParser(_: void, smith: *std.testing.Smith) !void {
    var input_buffer: [4096]u8 = undefined;
    const input_len = std.math.cast(usize, smith.slice(&input_buffer)) orelse return;
    if (parseListPage(
        std.testing.allocator,
        input_buffer[0..input_len],
        .modern,
        .{},
    )) |page_value| {
        var page = page_value;
        page.deinit(std.testing.allocator);
    } else |_| {}
}
