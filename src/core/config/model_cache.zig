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
const configured_provider = @import("configured_provider.zig");
const types = @import("../shared/types.zig");
const model_display = @import("model_display.zig");
const gateway_client = @import("../../gateway/client.zig");
const io_mod = @import("../shared/io.zig");
const profile_paths = @import("../shared/profile_paths.zig");

const Allocator = std.mem.Allocator;
const refresh_interval_ms: i64 = 24 * 60 * 60 * 1000;
const cache_metadata_version: i64 = 2;
const fetch_timeout_ms: i64 = 5000;
const max_cache_bytes: usize = 2 * 1024 * 1024;
const max_catalog_bytes: usize = 4 * 1024 * 1024;
const max_display_name_bytes: usize = 128;

pub const CacheModel = struct {
    display_name: ?[]const u8 = null,
    context_window: ?u32 = null,
    max_output_tokens: ?u32 = null,
    supports_tool_use: ?bool = null,
    supports_vision: ?bool = null,
    reasoning_efforts: []const []const u8 = &.{},
};

pub const EffectiveModel = struct {
    id: []const u8,
    display_name: []const u8,
    context_window: ?u32 = null,
    max_output_tokens: ?u32 = null,
    supports_tool_use: ?bool = null,
    supports_vision: ?bool = null,
    reasoning_efforts: []const []const u8 = &.{},
};

fn collectEffortList(arena: Allocator, value: std.json.Value) ?[]const []const u8 {
    if (value != .array or value.array.items.len > types.ReasoningEffort.max_options) return null;
    var out: std.ArrayList([]const u8) = .empty;
    for (value.array.items) |item| {
        const raw: []const u8 = switch (item) {
            .string => |text| text,
            .object => |object| stringField(object, "value") orelse continue,
            else => continue,
        };
        if (!configured_provider.valid_reasoning_effort_name(raw)) continue;
        var duplicate = false;
        for (out.items) |existing| {
            if (std.ascii.eqlIgnoreCase(existing, raw)) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;
        out.append(arena, raw) catch return null;
    }
    if (out.items.len == 0) return null;
    return out.toOwnedSlice(arena) catch null;
}

fn fallbackEffortList(arena: Allocator, wide: bool, include_none: bool) ?[]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const wide_base = [_][]const u8{ "max", "high", "medium", "low", "minimal" };
    const compact_base = [_][]const u8{ "low", "medium", "high" };
    if (wide) {
        for (wide_base) |effort| out.append(arena, effort) catch return null;
    } else {
        for (compact_base) |effort| out.append(arena, effort) catch return null;
    }
    if (include_none) out.append(arena, "none") catch return null;
    return out.toOwnedSlice(arena) catch null;
}

fn reasoningEffortsFromModel(arena: Allocator, source: std.json.ObjectMap) ?[]const []const u8 {
    if (source.get("reasoning")) |reasoning_value| {
        switch (reasoning_value) {
            .object => |reasoning_object| {
                if (reasoning_object.get("supported_efforts")) |efforts_value| {
                    if (efforts_value == .array) {
                        if (collectEffortList(arena, efforts_value)) |list| return list;
                        if (efforts_value.array.items.len == 0) return null;
                    }
                }
                const mandatory = boolField(reasoning_object, "mandatory") orelse false;
                return fallbackEffortList(arena, true, !mandatory);
            },
            .array => {
                if (collectEffortList(arena, reasoning_value)) |list| return list;
            },
            .bool => |enabled| if (enabled) return fallbackEffortList(arena, false, true),
            else => {},
        }
    }
    if (source.get("reasoning_efforts")) |efforts_value| {
        if (collectEffortList(arena, efforts_value)) |list| return list;
    }
    if (boolField(source, "supports_reasoning") orelse false) return fallbackEffortList(arena, false, true);
    if (nestedObject(source, "capabilities")) |capabilities| {
        if (boolField(capabilities, "reasoning") orelse false) return fallbackEffortList(arena, false, true);
    }
    if (source.get("supported_parameters")) |params| {
        if (stringArrayContains(params, "reasoning_effort") orelse false) return fallbackEffortList(arena, false, true);
    }
    return null;
}

fn readCacheBytes(arena: Allocator, home: []const u8) ?[]u8 {
    const path = profile_paths.modelCachePath(arena, home) catch return null;
    return std.Io.Dir.cwd().readFileAlloc(io_mod.getIo(), path, arena, .limited(max_cache_bytes)) catch return null;
}

fn loadCacheRoot(arena: Allocator, home: []const u8) ?std.json.Value {
    const bytes = readCacheBytes(arena, home) orelse return null;
    const root = std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{}) catch return null;
    if (root != .object) return null;
    return root;
}

fn stringField(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    if (value != .string) return null;
    return value.string;
}

fn providerEnvName(definition: *const configured_provider.Definition) ?[]const u8 {
    return switch (definition.auth) {
        .none => null,
        .bearer => |env| env,
    };
}

fn providerCacheEntry(
    cache_root: std.json.Value,
    provider_id: []const u8,
    base_url: []const u8,
    api_key_env: ?[]const u8,
) ?std.json.ObjectMap {
    if (cache_root != .object) return null;
    const providers = cache_root.object.get("providers") orelse return null;
    if (providers != .object) return null;
    const entry = providers.object.get(provider_id) orelse return null;
    if (entry != .object) return null;
    const cached_url = stringField(entry.object, "base_url") orelse return null;
    if (!std.mem.eql(u8, cached_url, base_url)) return null;
    const cached_env = stringField(entry.object, "api_key_env");
    if (api_key_env) |expected| {
        const cached = cached_env orelse return null;
        if (!std.mem.eql(u8, cached, expected)) return null;
    } else {
        if (entry.object.get("api_key_env") != null) {
            const value = entry.object.get("api_key_env").?;
            if (value != .null) return null;
        }
    }
    return entry.object;
}

fn entryModelObject(entry: std.json.ObjectMap, model_id: []const u8) ?std.json.ObjectMap {
    const models = entry.get("models") orelse return null;
    if (models != .object) return null;
    const model = models.object.get(model_id) orelse return null;
    if (model != .object) return null;
    return model.object;
}

fn positiveU32Field(object: std.json.ObjectMap, key: []const u8) ?u32 {
    const value = object.get(key) orelse return null;
    if (value != .integer) return null;
    if (value.integer <= 0 or value.integer > std.math.maxInt(u32)) return null;
    return @intCast(value.integer);
}

fn boolField(object: std.json.ObjectMap, key: []const u8) ?bool {
    const value = object.get(key) orelse return null;
    if (value != .bool) return null;
    return value.bool;
}

fn validDisplayName(text: []const u8) bool {
    if (text.len == 0 or text.len > max_display_name_bytes) return false;
    if (!std.unicode.utf8ValidateSlice(text)) return false;
    if (std.mem.trim(u8, text, " \t\r\n").len != text.len) return false;
    for (text) |byte| {
        if (byte < 0x20 or byte == 0x7f) return false;
    }
    return true;
}

fn parseCacheModel(arena: Allocator, object: std.json.ObjectMap) CacheModel {
    var result = CacheModel{};
    if (stringField(object, "display_name")) |name| {
        if (validDisplayName(name)) result.display_name = name;
    }
    result.context_window = positiveU32Field(object, "context_window");
    result.max_output_tokens = positiveU32Field(object, "max_output_tokens");
    if (result.context_window != null and result.max_output_tokens != null and result.max_output_tokens.? >= result.context_window.?) {
        result.max_output_tokens = null;
    }
    result.supports_tool_use = boolField(object, "supports_tool_use");
    result.supports_vision = boolField(object, "supports_vision");
    if (object.get("reasoning_efforts")) |efforts_value| {
        if (collectEffortList(arena, efforts_value)) |list| result.reasoning_efforts = list;
    }
    return result;
}

pub fn overlayRoot(arena: Allocator, root: *std.json.Value, home: ?[]const u8) void {
    const home_dir = home orelse return;
    if (root.* != .object) return;
    const providers_value = root.object.getPtr("providers") orelse return;
    if (providers_value.* != .object) return;
    const cache_root = loadCacheRoot(arena, home_dir) orelse return;
    var provider_it = providers_value.object.iterator();
    while (provider_it.next()) |provider_entry| {
        const provider_id = provider_entry.key_ptr.*;
        if (provider_entry.value_ptr.* != .object) continue;
        const definition = provider_entry.value_ptr.object;
        const base_url = stringField(definition, "base_url") orelse continue;
        const auth_value = definition.get("auth") orelse continue;
        if (auth_value != .object) continue;
        const auth_type = stringField(auth_value.object, "type") orelse continue;
        var api_key_env: ?[]const u8 = null;
        if (std.mem.eql(u8, auth_type, "bearer")) {
            api_key_env = stringField(auth_value.object, "env") orelse continue;
        } else if (!std.mem.eql(u8, auth_type, "none")) continue;
        const cache_entry = providerCacheEntry(cache_root, provider_id, base_url, api_key_env) orelse continue;
        const metadata_value = definition.getPtr("model_metadata") orelse continue;
        if (metadata_value.* != .object) continue;
        var model_it = metadata_value.object.iterator();
        while (model_it.next()) |model_entry| {
            if (model_entry.value_ptr.* != .object) continue;
            const model_id = model_entry.key_ptr.*;
            const cached_object = entryModelObject(cache_entry, model_id) orelse continue;
            const cached = parseCacheModel(arena, cached_object);
            var metadata = &model_entry.value_ptr.object;
            if (cached.display_name) |name| {
                if (!metadata.contains("display_name")) {
                    const owned = arena.dupe(u8, name) catch continue;
                    metadata.put(arena, "display_name", .{ .string = owned }) catch {};
                }
            }
            if (cached.context_window) |value| {
                if (!metadata.contains("context_window")) metadata.put(arena, "context_window", .{ .integer = value }) catch {};
            }
            if (cached.max_output_tokens) |value| {
                if (!metadata.contains("max_output_tokens")) metadata.put(arena, "max_output_tokens", .{ .integer = value }) catch {};
            }
            if (cached.supports_tool_use) |value| {
                if (!metadata.contains("supports_tool_use")) metadata.put(arena, "supports_tool_use", .{ .bool = value }) catch {};
            }
            if (cached.supports_vision) |value| {
                if (!metadata.contains("supports_vision")) metadata.put(arena, "supports_vision", .{ .bool = value }) catch {};
            }
            if (cached.reasoning_efforts.len > 0 and !metadata.contains("reasoning_efforts")) {
                var efforts_array = std.json.Array.init(arena);
                var complete = true;
                for (cached.reasoning_efforts) |effort| {
                    const owned = arena.dupe(u8, effort) catch |err| switch (err) {
                        error.OutOfMemory => {
                            complete = false;
                            break;
                        },
                    };
                    efforts_array.append(.{ .string = owned }) catch {
                        complete = false;
                        break;
                    };
                }
                if (complete) metadata.put(arena, "reasoning_efforts", .{ .array = efforts_array }) catch {};
            }
        }
    }
}

pub fn effectiveModels(arena: Allocator, definition: *const configured_provider.Definition) Allocator.Error![]EffectiveModel {
    const home = io_mod.getenv("HOME");
    const api_key_env = providerEnvName(definition);
    var cache_entry: ?std.json.ObjectMap = null;
    if (home) |home_dir| {
        if (loadCacheRoot(arena, home_dir)) |cache_root| {
            cache_entry = providerCacheEntry(cache_root, definition.id, definition.base_url, api_key_env);
        }
    }
    const result = try arena.alloc(EffectiveModel, definition.model_metadata.len);
    for (definition.model_metadata, 0..) |metadata, index| {
        var fields = CacheModel{};
        if (cache_entry) |entry| {
            if (entryModelObject(entry, metadata.id)) |cached_object| fields = parseCacheModel(arena, cached_object);
        }
        const display_name = if (metadata.display_name) |name|
            name
        else if (fields.display_name) |name|
            name
        else
            try model_display.displayNameAlloc(arena, metadata.id);
        const reasoning_efforts = if (metadata.reasoning_efforts.len > 0)
            metadata.reasoning_efforts
        else if (fields.reasoning_efforts.len > 0)
            fields.reasoning_efforts
        else
            &.{};
        result[index] = .{
            .id = metadata.id,
            .display_name = display_name,
            .context_window = metadata.context_window orelse fields.context_window,
            .max_output_tokens = metadata.max_output_tokens orelse fields.max_output_tokens,
            .supports_tool_use = metadata.supports_tool_use orelse fields.supports_tool_use,
            .supports_vision = metadata.supports_vision orelse fields.supports_vision,
            .reasoning_efforts = reasoning_efforts,
        };
    }
    return result;
}

pub fn displayNameAlloc(alloc: Allocator, definition: *const configured_provider.Definition, model_id: []const u8) Allocator.Error![]u8 {
    if (definition.model(model_id)) |metadata| {
        if (metadata.display_name) |name| return try alloc.dupe(u8, name);
    }
    if (io_mod.getenv("HOME")) |home_dir| {
        var temp_state = std.heap.ArenaAllocator.init(alloc);
        defer temp_state.deinit();
        const temp = temp_state.allocator();
        if (loadCacheRoot(temp, home_dir)) |cache_root| {
            if (providerCacheEntry(cache_root, definition.id, definition.base_url, providerEnvName(definition))) |entry| {
                if (entryModelObject(entry, model_id)) |cached_object| {
                    const cached = parseCacheModel(temp, cached_object);
                    if (cached.display_name) |name| return try alloc.dupe(u8, name);
                }
            }
        }
    }
    return try model_display.displayNameAlloc(alloc, model_id);
}

pub fn displayNameHeuristic(alloc: Allocator, model_id: []const u8) Allocator.Error![]u8 {
    return try model_display.displayNameAlloc(alloc, model_id);
}

const FetchResponse = struct {
    body: []u8,
    pub fn deinit(self: *FetchResponse, alloc: Allocator) void {
        alloc.free(self.body);
        self.* = undefined;
    }
};

const ProviderModelsFetch = struct {
    alloc: Allocator,
    url: []const u8,
    auth_header: ?[]const u8,
    pub fn run(self: *@This()) !FetchResponse {
        var client: std.http.Client = .{ .allocator = self.alloc, .io = io_mod.getIo() };
        defer client.deinit();
        var headers: std.http.Client.Request.Headers = .{
            .user_agent = .{ .override = gateway_client.user_agent },
            .accept_encoding = .omit,
        };
        if (self.auth_header) |header| {
            headers.authorization = .{ .override = header };
        }
        const buffer = try self.alloc.alloc(u8, max_catalog_bytes + 1);
        var writer = std.Io.Writer.fixed(buffer);
        const extra_headers = [_]std.http.Header{
            .{ .name = "accept", .value = "application/json" },
            .{ .name = "HTTP-Referer", .value = "https://rooie.jaisal.in" },
            .{ .name = "X-Title", .value = "Rooie" },
        };
        const result = client.fetch(.{
            .location = .{ .url = self.url },
            .method = .GET,
            .headers = headers,
            .extra_headers = &extra_headers,
            .response_writer = &writer,
            .redirect_behavior = .unhandled,
        }) catch |err| switch (err) {
            error.WriteFailed => return error.CatalogTooLarge,
            else => return err,
        };
        if (result.status != .ok) return error.HttpStatus;
        const body = writer.buffered();
        return .{ .body = try self.alloc.dupe(u8, body) };
    }
};

fn stringArrayContains(value: std.json.Value, needle: []const u8) ?bool {
    if (value != .array) return null;
    for (value.array.items) |item| {
        if (item != .string) continue;
        if (std.ascii.eqlIgnoreCase(item.string, needle)) return true;
    }
    return false;
}

fn firstPositiveU32(object: std.json.ObjectMap, keys: []const []const u8) ?u32 {
    for (keys) |key| {
        if (positiveU32Field(object, key)) |value| return value;
    }
    return null;
}

fn nestedObject(object: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    const value = object.get(key) orelse return null;
    if (value != .object) return null;
    return value.object;
}

fn cleanProviderName(arena: Allocator, raw: []const u8) ?[]const u8 {
    var trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return null;
    if (std.mem.findScalar(u8, trimmed, ':')) |colon| {
        if (colon > 0 and colon + 1 < trimmed.len) {
            const remainder = std.mem.trim(u8, trimmed[colon + 1 ..], " \t\r\n");
            if (remainder.len > 0) trimmed = remainder;
        }
    }
    if (!validDisplayName(trimmed)) return null;
    return arena.dupe(u8, trimmed) catch null;
}

fn parseDiscoveredModel(
    arena: Allocator,
    model_id: []const u8,
    source: std.json.ObjectMap,
    out: *std.json.ObjectMap,
) Allocator.Error!void {
    const raw_name = stringField(source, "name") orelse stringField(source, "display_name");
    if (raw_name) |name| {
        if (cleanProviderName(arena, name)) |cleaned| {
            if (!std.mem.eql(u8, cleaned, model_id)) {
                out.put(arena, "display_name", .{ .string = cleaned }) catch {};
            }
        }
    }
    const top_provider = nestedObject(source, "top_provider");
    const context = firstPositiveU32(source, &.{ "context_length", "context_window", "context" }) orelse
        if (top_provider) |top| firstPositiveU32(top, &.{ "context_length", "context_window" }) else null;
    const max_output = firstPositiveU32(source, &.{ "max_output_tokens", "max_completion_tokens" }) orelse
        if (top_provider) |top| firstPositiveU32(top, &.{ "max_completion_tokens", "max_output_tokens" }) else null;
    if (context) |value| out.put(arena, "context_window", .{ .integer = value }) catch {};
    if (max_output) |value| {
        if (context == null or value < context.?) {
            out.put(arena, "max_output_tokens", .{ .integer = value }) catch {};
        }
    }
    if (source.get("supported_parameters")) |params| {
        if (stringArrayContains(params, "tools")) |has_tools| {
            out.put(arena, "supports_tool_use", .{ .bool = has_tools }) catch {};
        }
    } else if (boolField(source, "supports_tool_use") orelse boolField(source, "tools")) |tools| {
        out.put(arena, "supports_tool_use", .{ .bool = tools }) catch {};
    } else if (nestedObject(source, "capabilities")) |capabilities| {
        if (boolField(capabilities, "tools")) |tools| out.put(arena, "supports_tool_use", .{ .bool = tools }) catch {};
    }
    var vision: ?bool = null;
    if (nestedObject(source, "architecture")) |architecture| {
        if (architecture.get("input_modalities")) |modalities| {
            if (stringArrayContains(modalities, "image")) |has_image| vision = has_image;
        }
        if (vision == null) {
            if (stringField(architecture, "modality")) |modality| {
                vision = std.mem.find(u8, modality, "image") != null;
            }
        }
    }
    if (vision == null) {
        if (source.get("input_modalities")) |modalities| {
            if (stringArrayContains(modalities, "image")) |has_image| vision = has_image;
        }
    }
    if (vision == null) {
        if (source.get("modalities")) |modalities| {
            if (stringArrayContains(modalities, "image")) |has_image| vision = has_image;
        }
    }
    if (vision == null) {
        if (boolField(source, "supports_vision")) |flag| vision = flag;
    }
    if (vision == null) {
        if (nestedObject(source, "capabilities")) |capabilities| {
            if (boolField(capabilities, "vision")) |flag| vision = flag;
        }
    }
    if (vision) |flag| out.put(arena, "supports_vision", .{ .bool = flag }) catch {};
    if (reasoningEffortsFromModel(arena, source)) |efforts| {
        var array = std.json.Array.init(arena);
        for (efforts) |effort| array.append(.{ .string = effort }) catch {};
        out.put(arena, "reasoning_efforts", .{ .array = array }) catch {};
    }
}

fn discoverModels(
    arena: Allocator,
    definition: *const configured_provider.Definition,
) !std.json.ObjectMap {
    const url = try std.fmt.allocPrint(arena, "{s}/models", .{definition.base_url});
    var auth_header: ?[]u8 = null;
    defer if (auth_header) |header| @memset(header, 0);
    if (definition.auth == .bearer) {
        const token = io_mod.getenv(definition.auth.bearer) orelse return error.MissingCredential;
        auth_header = try std.fmt.allocPrint(arena, "Bearer {s}", .{token});
    }
    const deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{
        .clock = .awake,
        .raw = .fromMilliseconds(fetch_timeout_ms),
    });
    var cancel_flag = std.atomic.Value(bool).init(false);
    var operation = ProviderModelsFetch{
        .alloc = arena,
        .url = url,
        .auth_header = auth_header,
    };
    var response = gateway_client.runBoundedHttpOperation(FetchResponse, arena, &cancel_flag, deadline, &operation) catch return error.FetchFailed;
    defer response.deinit(arena);
    const root = std.json.parseFromSliceLeaky(std.json.Value, arena, response.body, .{}) catch return error.InvalidResponse;
    const list_value = if (root == .object)
        root.object.get("data") orelse root.object.get("models") orelse return error.InvalidResponse
    else if (root == .array)
        root
    else
        return error.InvalidResponse;
    if (list_value != .array) return error.InvalidResponse;
    var discovered: std.json.ObjectMap = .empty;
    for (definition.model_metadata) |metadata| {
        var model_object: std.json.ObjectMap = .empty;
        for (list_value.array.items) |item| {
            if (item != .object) continue;
            const id = stringField(item.object, "id") orelse continue;
            if (!std.mem.eql(u8, id, metadata.id)) continue;
            try parseDiscoveredModel(arena, metadata.id, item.object, &model_object);
            break;
        }
        try discovered.put(arena, metadata.id, .{ .object = model_object });
    }
    return discovered;
}

fn cacheEntryFresh(
    entry: std.json.ObjectMap,
    now_ms: i64,
    definition: *const configured_provider.Definition,
) bool {
    const version = entry.get("metadata_version") orelse return false;
    if (version != .integer or version.integer < cache_metadata_version) return false;
    const stamp = blk: {
        if (entry.get("fetched_at_ms")) |fetched| {
            if (fetched == .integer) break :blk fetched.integer;
        }
        if (entry.get("attempted_at_ms")) |attempted| {
            if (attempted == .integer) break :blk attempted.integer;
        }
        return false;
    };
    if (stamp < 0 or stamp > now_ms) return false;
    if (now_ms - stamp >= refresh_interval_ms) return false;
    const models = entry.get("models") orelse return true;
    if (models != .object) return false;
    for (definition.model_metadata) |metadata| {
        if (!models.object.contains(metadata.id)) return false;
    }
    return true;
}

pub fn refreshProvider(alloc: Allocator, definition: *const configured_provider.Definition, force: bool) void {
    if (definition.model_metadata.len == 0) return;
    const home = io_mod.getenv("HOME") orelse return;
    if (definition.auth == .bearer and io_mod.getenv(definition.auth.bearer) == null) return;
    var temp_state = std.heap.ArenaAllocator.init(alloc);
    defer temp_state.deinit();
    const arena = temp_state.allocator();
    const now_ms = io_mod.milliTimestamp();
    const api_key_env = providerEnvName(definition);
    var root: std.json.Value = blk: {
        if (loadCacheRoot(arena, home)) |existing| break :blk existing;
        var fresh: std.json.ObjectMap = .empty;
        fresh.put(arena, "version", .{ .integer = cache_metadata_version }) catch return;
        fresh.put(arena, "providers", .{ .object = .empty }) catch return;
        break :blk .{ .object = fresh };
    };
    if (root != .object) return;
    root.object.put(arena, "version", .{ .integer = cache_metadata_version }) catch return;
    const providers_value = root.object.getPtr("providers") orelse blk: {
        root.object.put(arena, "providers", .{ .object = .empty }) catch return;
        break :blk root.object.getPtr("providers").?;
    };
    if (providers_value.* != .object) {
        providers_value.* = .{ .object = .empty };
    }
    if (!force) {
        if (providerCacheEntry(root, definition.id, definition.base_url, api_key_env)) |entry| {
            if (cacheEntryFresh(entry, now_ms, definition)) return;
        }
    }
    const discovered = discoverModels(arena, definition) catch null;
    var provider_object: std.json.ObjectMap = .empty;
    provider_object.put(arena, "metadata_version", .{ .integer = cache_metadata_version }) catch return;
    provider_object.put(arena, "base_url", .{ .string = arena.dupe(u8, definition.base_url) catch return }) catch return;
    if (api_key_env) |env| {
        provider_object.put(arena, "api_key_env", .{ .string = arena.dupe(u8, env) catch return }) catch return;
    }
    if (discovered) |models| {
        provider_object.put(arena, "fetched_at_ms", .{ .integer = now_ms }) catch return;
        provider_object.put(arena, "models", .{ .object = models }) catch return;
    } else {
        provider_object.put(arena, "attempted_at_ms", .{ .integer = now_ms }) catch return;
    }
    providers_value.object.put(arena, definition.id, .{ .object = provider_object }) catch return;
    var out: std.Io.Writer.Allocating = .init(arena);
    std.json.Stringify.value(root, .{}, &out.writer) catch return;
    const cache_dir = profile_paths.modelCacheDir(arena, home) catch return;
    io_mod.makeDirRecursive(cache_dir) catch return;
    const path = profile_paths.modelCachePath(arena, home) catch return;
    io_mod.writeFileAtomic(arena, path, out.writer.buffered()) catch return;
}

pub fn refreshDefinition(alloc: Allocator, definition: *const configured_provider.Definition, force: bool) void {
    refreshProvider(alloc, definition, force);
}

pub fn refreshRegistry(alloc: Allocator, registry: *const configured_provider.Registry, force: bool) void {
    for (registry.definitions) |*definition| refreshProvider(alloc, definition, force);
}
