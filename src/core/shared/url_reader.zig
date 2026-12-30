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
const text_utils = @import("secret_mask.zig");

pub const Url = struct {
    scheme: []const u8,
    has_user_info: bool,
    host: []const u8,
    port: ?[]const u8,
    host_and_port: []const u8,
    authority_end: usize,
    path: []const u8,
    query: ?[]const u8,
    fragment: ?[]const u8,
};

pub const Unreadable = enum {
    empty,
    control_byte,
    no_http_scheme,
    space_in_authority,
    backslash_in_authority,
    empty_host,
    ipv6_not_closed,
    ipv6_zone,
    bad_ipv6_byte,
    text_after_ipv6,
    percent_in_host,
    bad_host_byte,
    non_ascii_host,
    bad_port,
};

pub const Reading = union(enum) {
    url: Url,
    unreadable: Unreadable,
};

const trimmed_bytes = " \t\r\n";
const redacted_text = "[redacted]";
pub const unreadable_text = "[redacted URL]";
const max_port: u32 = 65535;

pub fn read(text: []const u8) Reading {
    const lead = text.len - std.mem.trimStart(u8, text, trimmed_bytes).len;
    const url = std.mem.trim(u8, text, trimmed_bytes);
    if (url.len == 0) return .{ .unreadable = .empty };
    for (url) |byte| {
        if (byte < 0x20 or byte == 0x7f) return .{ .unreadable = .control_byte };
    }
    const scheme = schemeOf(url) orelse return .{ .unreadable = .no_http_scheme };
    const authority_start = scheme.len + "://".len;
    const authority_end = std.mem.findAnyPos(u8, url, authority_start, "/?#") orelse url.len;
    const authority = url[authority_start..authority_end];
    if (std.mem.findAny(u8, authority, " \\")) |at| {
        return .{ .unreadable = if (authority[at] == ' ') .space_in_authority else .backslash_in_authority };
    }
    const user_info_end = std.mem.findScalarLast(u8, authority, '@');
    const host_and_port = if (user_info_end) |at| authority[at + 1 ..] else authority;
    const host_end = switch (hostEnd(host_and_port)) {
        .end => |end| end,
        .unreadable => |reason| return .{ .unreadable = reason },
    };
    const host = host_and_port[0..host_end];
    const after_host = host_and_port[host_end..];
    const port: ?[]const u8 = if (after_host.len == 0) null else after_host[1..];
    if (port) |digits| {
        if (!isPort(digits)) return .{ .unreadable = .bad_port };
    }
    const rest = url[authority_end..];
    const query_start = std.mem.findScalar(u8, rest, '?');
    const fragment_start = std.mem.findScalar(u8, rest, '#');
    const path_end = std.mem.findAny(u8, rest, "?#") orelse rest.len;
    const query: ?[]const u8 = if (query_start) |start| query: {
        if (fragment_start) |hash| {
            if (hash < start) break :query null;
        }
        break :query rest[start + 1 .. fragment_start orelse rest.len];
    } else null;
    return .{ .url = .{
        .scheme = scheme,
        .has_user_info = user_info_end != null,
        .host = host,
        .port = port,
        .host_and_port = host_and_port,
        .authority_end = lead + authority_end,
        .path = rest[0..path_end],
        .query = query,
        .fragment = if (fragment_start) |hash| rest[hash + 1 ..] else null,
    } };
}

pub fn writeDisplay(writer: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    return writeDisplayAt(writer, text, 0);
}

const max_nested_url_depth = 3;

fn writeDisplayAt(writer: *std.Io.Writer, text: []const u8, depth: usize) std.Io.Writer.Error!void {
    const url = switch (read(text)) {
        .url => |url| url,
        .unreadable => return writer.writeAll(unreadable_text),
    };
    if (text_utils.hostHoldsKey(url.host_and_port)) return writer.writeAll(unreadable_text);
    try writer.writeAll(url.scheme);
    try writer.writeAll("://");
    if (url.has_user_info) try writer.writeAll(redacted_text ++ "@");
    try writer.writeAll(url.host);
    if (url.port) |port| {
        try writer.writeByte(':');
        try writer.writeAll(port);
    }
    const network_path = std.mem.startsWith(u8, url.path, "//");
    const nested_start = nestedUrlStart(url.path);
    const shown_path = url.path[0 .. nested_start orelse url.path.len];
    const hidden_start = if (depth == 0 and !network_path) null else credentialParameterValueStart(shown_path);
    if (network_path) {
        const user_info_after = std.mem.findScalar(u8, text[url.authority_end..], '@') != null;
        if (user_info_after or hidden_start != null or !networkPathAuthorityShows(url.path, nested_start)) {
            return writer.writeAll("/" ++ redacted_text);
        }
    }
    var segments = std.mem.splitScalar(u8, shown_path[0 .. hidden_start orelse shown_path.len], '/');
    var first = true;
    while (segments.next()) |segment| {
        if (!first) try writer.writeByte('/');
        first = false;
        try writer.writeAll(shownSegment(segment));
    }
    if (hidden_start != null) {
        try writer.writeAll(redacted_text);
    } else if (nested_start) |start| {
        try writeNestedUrl(writer, url.path[start..], depth);
    }
    if (url.query) |query| {
        try writer.writeByte('?');
        const fragment_has_at = if (url.fragment) |fragment| std.mem.findScalar(u8, fragment, '@') != null else false;
        try writePairs(writer, query, fragment_has_at, depth);
    }
    if (url.fragment) |fragment| {
        try writer.writeByte('#');
        try writePairs(writer, fragment, false, depth);
    }
}

fn networkPathAuthorityShows(path: []const u8, nested_start: ?usize) bool {
    const rest = path["//".len..];
    const authority = rest[0 .. std.mem.findScalar(u8, rest, '/') orelse rest.len];
    if (nested_start) |start| {
        if (start < "//".len + authority.len) return false;
    }
    const host_end = switch (hostEnd(authority)) {
        .end => |end| end,
        .unreadable => return false,
    };
    const after_host = authority[host_end..];
    if (after_host.len > 0 and !isPort(after_host[1..])) return false;
    return !text_utils.hostHoldsKey(authority);
}

fn credentialParameterValueStart(path: []const u8) ?usize {
    var key_start: ?usize = null;
    var name_start: ?usize = null;
    for (path, 0..) |byte, index| switch (byte) {
        '/' => {
            key_start = null;
            name_start = null;
        },
        ';' => {
            key_start = index + 1;
            name_start = null;
        },
        '%' => if (std.ascii.startsWithIgnoreCase(path[index..], "%3b")) {
            if (name_start == null) name_start = key_start;
            key_start = index + "%3b".len;
        },
        '=' => if (key_start) |start| {
            if (isCredentialKey(path[start..index])) return index + 1;
            if (name_start) |name| if (isCredentialKey(path[name..index])) return index + 1;
            key_start = index + 1;
            name_start = null;
        },
        else => {},
    };
    return null;
}

pub fn shownSegment(segment: []const u8) []const u8 {
    return if (text_utils.hasSecretTokenCutShort(segment)) redacted_text else segment;
}

pub fn displayAlloc(alloc: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    writeDisplay(&out.writer, text) catch return error.OutOfMemory;
    return out.toOwnedSlice() catch return error.OutOfMemory;
}

pub fn maskSecretsKeepingShownUrls(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var masked_from: usize = 0;
    var kept_any = false;
    var index: usize = 0;
    while (index < text.len) {
        const start = nextUrlStart(text, index) orelse break;
        const end = urlSpanEnd(text, start);
        const span = text[start..end];
        index = end;
        const shown = try displayAlloc(arena, span);
        const host_hidden = urlHostHoldsKey(span);
        if (!host_hidden and !std.mem.eql(u8, shown, span)) continue;
        const line_start = if (std.mem.findLastAny(u8, text[0..start], "\r\n")) |at| at + 1 else 0;
        if (text_utils.secretValueCovers(text[line_start..], start - line_start)) continue;
        try out.appendSlice(arena, try maskForDisplay(arena, text[masked_from..start]));
        try out.appendSlice(arena, if (host_hidden) try shownHidingKeyHosts(arena, span) else span);
        masked_from = end;
        kept_any = true;
    }
    if (!kept_any) return maskForDisplay(arena, text);
    try out.appendSlice(arena, try maskForDisplay(arena, text[masked_from..]));
    return out.toOwnedSlice(arena);
}

pub fn hideUrlsWithKeyHosts(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var copied: usize = 0;
    var index: usize = 0;
    while (index < text.len) {
        const start = nextUrlStart(text, index) orelse break;
        const end = urlSpanEnd(text, start);
        index = end;
        if (!urlHostHoldsKey(text[start..end])) continue;
        try out.appendSlice(arena, text[copied..start]);
        try out.appendSlice(arena, try shownHidingKeyHosts(arena, text[start..end]));
        copied = end;
    }
    if (copied == 0) return text;
    try out.appendSlice(arena, text[copied..]);
    return out.toOwnedSlice(arena);
}

pub fn maskForDisplayOwned(alloc: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    return alloc.dupe(u8, try maskForDisplay(arena_state.allocator(), text));
}

pub fn maskForDisplay(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    const hidden = try hideUrlsWithKeyHosts(arena, text);
    const masked = try text_utils.maskSecretsCutShort(arena, hidden);
    if (hidden.ptr != text.ptr and hidden.ptr != masked.ptr) arena.free(@constCast(hidden));
    return masked;
}

fn urlHostHoldsKey(span: []const u8) bool {
    var at: usize = 0;
    while (std.mem.findPos(u8, span, at, "//")) |slashes| {
        const rest = span[slashes + "//".len ..];
        const authority = rest[0 .. std.mem.findAny(u8, rest, "/?#") orelse rest.len];
        const host = if (std.mem.findScalarLast(u8, authority, '@')) |user_end| authority[user_end + 1 ..] else authority;
        if (text_utils.hostHoldsKey(host)) return true;
        at = slashes + "//".len;
    }
    return false;
}

fn shownHidingKeyHosts(arena: std.mem.Allocator, span: []const u8) std.mem.Allocator.Error![]const u8 {
    const shown = try displayAlloc(arena, span);
    return if (urlHostHoldsKey(shown)) unreadable_text else shown;
}

const url_span_ends = " \t\r\n\"'<>`";

fn urlSpanEnd(text: []const u8, start: usize) usize {
    var end = std.mem.findAnyPos(u8, text, start, url_span_ends) orelse text.len;
    while (end > start and text[end - 1] == '\\') end -= 1;
    return end;
}

fn nextUrlStart(text: []const u8, from: usize) ?usize {
    var index = from;
    while (index < text.len) : (index += 1) {
        if (schemeOf(text[index..]) != null) return index;
    }
    return null;
}

fn schemeOf(url: []const u8) ?[]const u8 {
    if (std.ascii.startsWithIgnoreCase(url, "https://")) return url[0.."https".len];
    if (std.ascii.startsWithIgnoreCase(url, "http://")) return url[0.."http".len];
    return null;
}

const HostEnd = union(enum) { end: usize, unreadable: Unreadable };

fn hostEnd(host_and_port: []const u8) HostEnd {
    if (host_and_port.len > 0 and host_and_port[0] == '[') {
        const close = std.mem.findScalar(u8, host_and_port, ']') orelse return .{ .unreadable = .ipv6_not_closed };
        const address = host_and_port[1..close];
        if (address.len == 0) return .{ .unreadable = .empty_host };
        for (address) |byte| {
            if (byte == '%') return .{ .unreadable = .ipv6_zone };
            if (!std.ascii.isHex(byte) and byte != ':' and byte != '.') return .{ .unreadable = .bad_ipv6_byte };
        }
        const end = close + 1;
        if (end < host_and_port.len and host_and_port[end] != ':') return .{ .unreadable = .text_after_ipv6 };
        return .{ .end = end };
    }
    const end = std.mem.findScalar(u8, host_and_port, ':') orelse host_and_port.len;
    if (end == 0) return .{ .unreadable = .empty_host };
    for (host_and_port[0..end]) |byte| {
        if (byte == '%') return .{ .unreadable = .percent_in_host };
        if (byte > 0x7f) return .{ .unreadable = .non_ascii_host };
        if (!isHostNameByte(byte)) return .{ .unreadable = .bad_host_byte };
    }
    return .{ .end = end };
}

fn isHostNameByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '.';
}

fn isPort(digits: []const u8) bool {
    var value: u32 = 0;
    for (digits) |byte| {
        if (!std.ascii.isDigit(byte)) return false;
        value = value * 10 + (byte - '0');
        if (value > max_port) return false;
    }
    return true;
}

fn writePairs(writer: *std.Io.Writer, pairs: []const u8, at_after: bool, depth: usize) std.Io.Writer.Error!void {
    var scan: PairsScan = .{ .last_at = std.mem.findScalarLast(u8, pairs, '@') orelse 0 };
    var start: usize = 0;
    while (true) {
        const end = segmentEnd(pairs, start, at_after, &scan);
        try writeSegment(writer, pairs[start..end], depth);
        if (end == pairs.len) return;
        try writer.writeByte('&');
        start = end + 1;
    }
}

const PairsScan = struct {
    authority_end: ?usize = null,
    at_sign: ?usize = null,
    last_at: usize = 0,
};

fn segmentEnd(pairs: []const u8, start: usize, at_after: bool, scan: *PairsScan) usize {
    var end = std.mem.findScalarPos(u8, pairs, start, '&') orelse return pairs.len;
    var search_start = start;
    while (true) {
        const scheme_end = search_start + (std.mem.findLast(u8, pairs[search_start..end], "://") orelse return end);
        const authority_start = scheme_end + "://".len;
        const authority_end = nextAnyCached(pairs, authority_start, "/?#", &scan.authority_end);
        if (authority_end <= end) return end;
        const at_sign = nextAnyCached(pairs, end, "@", &scan.at_sign);
        const nested_start = start + schemeStart(pairs[start..scheme_end]);
        const user_info_after = at_sign < pairs.len or at_after;
        if (!user_info_after and read(pairs[nested_start..end]) == .url) return end;
        const hides_whole = user_info_after and authority_end < pairs.len and read(pairs[nested_start .. authority_end + 1]) != .url;
        if (hides_whole and at_after) return pairs.len;
        const user_info_end = if (hides_whole)
            @max(authority_end, scan.last_at)
        else if (at_sign < pairs.len)
            @max(authority_end, at_sign)
        else
            authority_end;
        end = std.mem.findScalarPos(u8, pairs, user_info_end, '&') orelse return pairs.len;
        search_start = scheme_end + 1;
    }
}

fn nextAnyCached(text: []const u8, from: usize, bytes: []const u8, cache: *?usize) usize {
    if (cache.*) |known| {
        if (known >= from) return known;
    }
    const found = std.mem.findAnyPos(u8, text, from, bytes) orelse text.len;
    cache.* = found;
    return found;
}

fn writeSegment(writer: *std.Io.Writer, segment: []const u8, depth: usize) std.Io.Writer.Error!void {
    const nested_start = nestedUrlStart(segment);
    const head_len = nested_start orelse segment.len;
    if (redactedValueStart(segment, head_len)) |value_start| {
        try writer.writeAll(segment[0..value_start]);
        return writer.writeAll(redacted_text);
    }
    try writer.writeAll(segment[0..head_len]);
    if (nested_start) |start| try writeNestedUrl(writer, segment[start..], depth);
}

fn writeNestedUrl(writer: *std.Io.Writer, nested: []const u8, depth: usize) std.Io.Writer.Error!void {
    if (depth == max_nested_url_depth) return writer.writeAll(redacted_text);
    switch (read(nested)) {
        .unreadable => return writer.writeAll(redacted_text),
        .url => |url| if (text_utils.hostHoldsKey(url.host_and_port)) return writer.writeAll(redacted_text),
    }
    const url = std.mem.trimEnd(u8, nested, trimmed_bytes);
    try writeDisplayAt(writer, url, depth + 1);
    try writer.writeAll(nested[url.len..]);
}

fn nestedUrlStart(text: []const u8) ?usize {
    return schemeStart(text[0 .. std.mem.find(u8, text, "://") orelse return null]);
}

fn schemeStart(text: []const u8) usize {
    var start = text.len;
    while (start > 0 and std.ascii.isAlphanumeric(text[start - 1])) start -= 1;
    return start;
}

fn redactedValueStart(segment: []const u8, head_len: usize) ?usize {
    const first_equals = std.mem.findScalar(u8, segment, '=') orelse segment.len;
    if (text_utils.hasSecretTokenCutShort(segment[0..first_equals])) return 0;
    if (first_equals == segment.len) return null;
    if (text_utils.hasSecretTokenCutShort(segment[first_equals + 1 ..])) return @min(first_equals + 1, head_len);
    var key_start: usize = 0;
    var equals = first_equals;
    while (equals < head_len) {
        if (isCredentialKey(segment[key_start..equals])) return equals + 1;
        key_start = equals + 1;
        equals = std.mem.findScalarPos(u8, segment, key_start, '=') orelse return null;
    }
    return null;
}

const url_credential_key_parts = [_][]const u8{ "passwd", "signature", "authorization", "cookie", "credential" };
const url_credential_words = [_][]const u8{ "key", "sig" };
const max_compared_key_bytes = 256;

fn isCredentialKey(raw_key: []const u8) bool {
    var buffer: [max_compared_key_bytes]u8 = undefined;
    const key = percentDecodedLower(raw_key, &buffer) orelse return true;
    if (text_utils.isSecretKey(key) or text_utils.isSecretKey(lastRun(key, isAssignmentNameByte))) return true;
    const word = lastRun(key, std.ascii.isAlphanumeric);
    for (url_credential_words) |exact| {
        if (std.mem.eql(u8, word, exact)) return true;
    }
    for (url_credential_key_parts) |part| {
        if (std.mem.find(u8, key, part) != null) return true;
    }
    return false;
}

fn isAssignmentNameByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

fn lastRun(text: []const u8, comptime inRun: fn (u8) bool) []const u8 {
    var end = text.len;
    while (end > 0 and !inRun(text[end - 1])) end -= 1;
    var start = end;
    while (start > 0 and inRun(text[start - 1])) start -= 1;
    return text[start..end];
}

fn percentDecodedLower(text: []const u8, buffer: []u8) ?[]const u8 {
    var len: usize = 0;
    var index: usize = 0;
    while (index < text.len) : (len += 1) {
        if (len == buffer.len) return null;
        var byte = text[index];
        index += 1;
        if (byte == '%') {
            if (hexByte(text[index..])) |decoded| {
                byte = decoded;
                index += 2;
            }
        }
        buffer[len] = std.ascii.toLower(byte);
    }
    return buffer[0..len];
}

fn hexByte(text: []const u8) ?u8 {
    if (text.len < 2) return null;
    const high = std.fmt.charToDigit(text[0], 16) catch return null;
    const low = std.fmt.charToDigit(text[1], 16) catch return null;
    return high * 16 + low;
}

fn expectDisplay(expected: []const u8, text: []const u8) !void {
    const shown = try displayAlloc(std.testing.allocator, text);
    defer std.testing.allocator.free(shown);
    try std.testing.expectEqualStrings(expected, shown);
}

test "url_reader hides user info, credential values and nested URLs" {
    try expectDisplay("https://[redacted]@example.com:8080/p?q=zig&token=[redacted]#access_token=[redacted]&x=1", "https://user:pass@example.com:8080/p?q=zig&token=secret#access_token=sec2&x=1");
    try expectDisplay("https://example.com/p?a=[redacted]", "https://example.com/p?a=https://a.com;b=https://user:tok_test_ADV1@b.com/y");
    try expectDisplay("https://example.com/p?list=[redacted]", "https://example.com/p?list=https://a.com,https://user:tok_test_ADV2@b.com/y");
    try expectDisplay("https://example.com/p?next=https://[redacted]@other.com/x&q=zig", "https://example.com/p?next=https://user:tok_test_N1@other.com/x&q=zig");
    try expectDisplay("https://example.com/p?a=https://a.com/x;token=[redacted]&q=zig", "https://example.com/p?a=https://a.com/x;token=tok_test_P8/y&q=zig");
    try expectDisplay("[redacted URL]", "https://a.com;b=https://user:tok_test_ADV7@b.com/y");
    try expectDisplay("[redacted URL]", "https://sk-proj-abcdefghijklmnop.example.com/x");
    try expectDisplay("https://api.example.com/v1/[redacted]", "https://api.example.com/v1/ghp_" ++ text_utils.repeat("A", 36));
}

test "url_reader maskForDisplay masks free text, key hosts and assignments" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { input: []const u8, secret: []const u8 }{
        .{ .input = "NEXT=https://example.com/p?token=tok_test_SECRET&b=1", .secret = "tok_test_SECRET" },
        .{ .input = "curl https://user:pw@host:tok_test_N1/x", .secret = "pw" },
        .{ .input = "open https://sk-proj-abcdefghijklmnop.example.com/x", .secret = "sk-proj-abcdefghijklmnop" },
        .{ .input = "join https://a.com;b=https://user:tok_test_ADV@b.com/y", .secret = "tok_test_ADV" },
        .{ .input = "password: hunter2", .secret = "hunter2" },
    };
    for (cases) |case| {
        const masked = try maskForDisplay(arena, case.input);
        try std.testing.expect(std.mem.find(u8, masked, case.secret) == null);
    }
    const benign = "Fetching https://sk-docs.example.com/v1";
    try std.testing.expectEqualStrings(benign, try maskForDisplay(arena, benign));
}

test "url_reader rejects control bytes and invalid hosts" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writeDisplay(&out.writer, "https://example.com/\x1b[31mx");
    try std.testing.expectEqualStrings(unreadable_text, out.written());
}
