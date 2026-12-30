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

pub const redaction_marker = "[redacted]";

pub inline fn repeat(comptime text: []const u8, comptime count: usize) *const [text.len * count:0]u8 {
    return comptime blk: {
        var bytes: [text.len * count:0]u8 = @splat(0);
        for (0..count) |index| {
            @memcpy(bytes[index * text.len ..][0..text.len], text);
        }
        break :blk &bytes;
    };
}

pub fn maskLiteral(text: []u8, secret: []const u8) void {
    if (secret.len == 0) return;
    var rest = text;
    while (std.mem.find(u8, rest, secret)) |at| {
        @memset(rest[at..][0..secret.len], '*');
        rest = rest[at + secret.len ..];
    }
}

const SecretSpan = struct {
    prefix_end: usize,
    value_len: usize,
    kind: []const u8,
    quote: ?u8 = null,
};

const SecretSpans = struct {
    text: []const u8,
    at: usize = 0,

    fn next(self: *SecretSpans) ?SecretSpan {
        return self.nextBefore(self.text.len);
    }

    fn nextBefore(self: *SecretSpans, limit: usize) ?SecretSpan {
        const end = @min(limit, self.text.len);
        while (self.at < end) {
            if (findSecretSpan(self.text, self.at)) |span| {
                self.at = span.prefix_end + span.value_len;
                return span;
            }
            self.at += 1;
        }
        return null;
    }
};

pub fn maskSecrets(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    var spans: SecretSpans = .{ .text = text };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(arena);
    var written: usize = 0;
    var modified = false;
    while (spans.next()) |span| {
        modified = true;
        try out.appendSlice(arena, text[written..span.prefix_end]);
        try out.appendSlice(arena, redaction_marker);
        written = span.prefix_end + span.value_len;
    }
    if (!modified) return text;
    try out.appendSlice(arena, text[written..]);
    return out.toOwnedSlice(arena);
}

pub fn maskSecretsInto(out: []u8, text: []const u8) []const u8 {
    var spans: SecretSpans = .{ .text = text };
    var used: usize = 0;
    var written: usize = 0;
    while (used < out.len) {
        const limit = written + (out.len - used);
        const span = spans.nextBefore(limit) orelse {
            _ = copyPrefixInto(out, &used, text[written..]);
            break;
        };
        if (!copyPrefixInto(out, &used, text[written..span.prefix_end])) break;
        if (out.len - used < redaction_marker.len) break;
        @memcpy(out[used..][0..redaction_marker.len], redaction_marker);
        used += redaction_marker.len;
        written = span.prefix_end + span.value_len;
    }
    return out[0..used];
}

fn copyPrefixInto(out: []u8, used: *usize, bytes: []const u8) bool {
    const n = @min(bytes.len, out.len - used.*);
    @memcpy(out[used.*..][0..n], bytes[0..n]);
    used.* += n;
    return n == bytes.len;
}

pub fn secretValueCovers(text: []const u8, index: usize) bool {
    var spans: SecretSpans = .{ .text = text };
    while (spans.nextBefore(index + 1)) |span| {
        if (span.prefix_end <= index and index < span.prefix_end + span.value_len) return true;
    }
    return false;
}

pub fn maskSecretsCutShort(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    const masked = try maskSecrets(arena, text);
    return maskCutShortMarkers(arena, masked);
}

const max_cut_short_secret_len = 512;

fn findCutMarkerPos(text: []const u8, from: usize) ?usize {
    var pos = from;
    while (pos + 3 <= text.len) : (pos += 1) {
        if (text[pos] == '.' and text[pos + 1] == '.' and text[pos + 2] == '.') return pos;
        if (text[pos] == 0xE2 and text[pos + 1] == 0x80 and text[pos + 2] == 0xA6) return pos;
    }
    return null;
}

fn maskCutShortMarkers(arena: std.mem.Allocator, masked: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(arena);
    var copied: usize = 0;
    var last_marker_end: usize = 0;
    var changed = false;
    var at: usize = 0;
    while (findCutMarkerPos(masked, at)) |marker| {
        const floor = @max(last_marker_end, marker -| max_cut_short_secret_len);
        if (cutShortSecretStart(masked, floor, marker)) |start| {
            try out.appendSlice(arena, masked[copied..start]);
            try out.appendSlice(arena, redaction_marker);
            copied = marker;
            changed = true;
        }
        var marker_end = marker + 3;
        while (marker_end < masked.len and masked[marker_end] == '.') marker_end += 1;
        at = marker_end;
        last_marker_end = marker_end;
    }
    if (!changed) return masked;
    try out.appendSlice(arena, masked[copied..]);
    return out.toOwnedSlice(arena);
}

fn cutShortSecretStart(text: []const u8, floor: usize, end: usize) ?usize {
    var word_start = end;
    while (word_start > floor and !std.ascii.isWhitespace(text[word_start - 1])) word_start -= 1;
    if (std.mem.findLast(u8, text[word_start..end], "://")) |relative| {
        const credential_start = word_start + relative + 3;
        const authority = text[credential_start..end];
        if (std.mem.findAny(u8, authority, "/?#@") == null and std.mem.findScalar(u8, authority, ':') != null) return credential_start;
    }
    var run_start = end;
    while (run_start > floor and inSecretRun(text[run_start - 1])) run_start -= 1;
    if (run_start == end) return null;
    const bearer = "Bearer ";
    if (run_start >= floor + bearer.len and std.mem.eql(u8, text[run_start - bearer.len .. run_start], bearer)) return run_start;
    var earliest: ?usize = null;
    for (token_prefixes) |prefix| {
        var search = run_start;
        while (search < end) {
            const relative = std.mem.find(u8, text[search..end], prefix) orelse break;
            const at = search + relative;
            if (startsToken(text, at)) {
                if (earliest == null or at < earliest.?) earliest = at;
                break;
            }
            search = at + 1;
        }
    }
    return earliest;
}

pub fn hasSecretTokenCutShort(text: []const u8) bool {
    if (hasSecretToken(text)) return true;
    var at: usize = 0;
    var last_marker_end: usize = 0;
    while (findCutMarkerPos(text, at)) |marker| {
        const floor = @max(last_marker_end, marker -| max_cut_short_secret_len);
        if (cutShortSecretStart(text, floor, marker) != null) return true;
        var marker_end = marker + 3;
        while (marker_end < text.len and text[marker_end] == '.') marker_end += 1;
        at = marker_end;
        last_marker_end = marker_end;
    }
    return false;
}

pub fn hasSecretToken(text: []const u8) bool {
    for (0..text.len) |start| {
        if (matchesAwsAccessKey(text, start) != null) return true;
        if (start + 3 < text.len and matchesInlineKey(text, start) != null) return true;
    }
    return false;
}

fn findSecretSpan(text: []const u8, start: usize) ?SecretSpan {
    if (findKnownSecretSpan(text, start)) |span| return span;
    const span = matchesPasswordOrCookie(text, start) orelse return null;
    return coverKnownSecrets(text, span);
}

fn findKnownSecretSpan(text: []const u8, start: usize) ?SecretSpan {
    if (matchesBasicAuthUrl(text, start)) |span| return span;
    if (start >= 2 and text[start - 1] == '/' and text[start - 2] == '/') {
        if (matchesKeyHost(text, start)) |span| return span;
    }
    if (matchesAwsAccessKey(text, start)) |span| return span;
    if (matchesSensitiveAssignment(text, start)) |span| return span;
    if (start + 3 < text.len) {
        if (matchesInlineKey(text, start)) |span| return span;
    }
    return null;
}

fn coverKnownSecrets(text: []const u8, span: SecretSpan) SecretSpan {
    var covered = span;
    var at = span.prefix_end;
    while (at < covered.prefix_end + covered.value_len) {
        const inner = findKnownSecretSpan(text, at) orelse {
            at += 1;
            continue;
        };
        const inner_end = inner.prefix_end + inner.value_len;
        if (inner_end > covered.prefix_end + covered.value_len) {
            covered.value_len = inner_end - covered.prefix_end;
            covered.quote = inner.quote;
        }
        at = @max(at + 1, inner_end);
    }
    return covered;
}

const TokenBody = enum { any, undotted, random, dotted_random };

const TokenShape = struct {
    prefix: []const u8,
    body: TokenBody = .any,
    min_bytes: usize,
    min_piece_bytes: usize = 0,
};

const inline_token_shapes = [_]TokenShape{
    .{ .prefix = "sk-", .body = .undotted, .min_bytes = 16 },
    .{ .prefix = "sk_live_", .body = .undotted, .min_bytes = 16 },
    .{ .prefix = "pk_live_", .body = .undotted, .min_bytes = 16 },
    .{ .prefix = "github_pat_", .body = .undotted, .min_bytes = 16 },
    .{ .prefix = "xoxb-", .body = .undotted, .min_bytes = 16 },
    .{ .prefix = "xoxp-", .body = .undotted, .min_bytes = 16 },
    .{ .prefix = "vck_", .body = .random, .min_bytes = 16 },
    .{ .prefix = "vca_", .body = .random, .min_bytes = 16 },
    .{ .prefix = "vcp_", .body = .random, .min_bytes = 16 },
    .{ .prefix = "vcr_", .body = .random, .min_bytes = 16 },
    .{ .prefix = "vci_", .body = .random, .min_bytes = 16 },
    .{ .prefix = "AIza", .body = .random, .min_bytes = 16 },
    .{ .prefix = "ya29.", .body = .dotted_random, .min_bytes = 16, .min_piece_bytes = 11 },
    .{ .prefix = "1//0", .body = .random, .min_bytes = 30 },
    .{ .prefix = "xai-", .body = .undotted, .min_bytes = 16 },
};

const bearer_prefix = "Bearer ";
const bearer_shape = TokenShape{ .prefix = bearer_prefix, .body = .any, .min_bytes = 16 };
const inline_key_prefixes = blk: {
    var prefixes: [inline_token_shapes.len + 1][]const u8 = undefined;
    for (&prefixes, 0..) |*prefix, index| {
        prefix.* = if (index < inline_token_shapes.len) inline_token_shapes[index].prefix else bearer_prefix;
    }
    break :blk prefixes;
};
const github_token_prefixes = [_][]const u8{ "ghp_", "gho_", "ghu_", "ghs_", "ghr_" };
const aws_key_prefixes = [_][]const u8{ "AKIA", "ASIA", "AIDA", "AGPA", "AROA", "ANPA" };
const token_prefixes = inline_key_prefixes ++ github_token_prefixes ++ aws_key_prefixes;

fn isTokenBodyChar(body: TokenBody, c: u8) bool {
    return switch (body) {
        .any => isTokenChar(c),
        .undotted => isTokenChar(c) and c != '.',
        .random => std.ascii.isAlphanumeric(c) or c == '_' or c == '-',
        .dotted_random => std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '.',
    };
}

fn looksRandom(body: []const u8) bool {
    for (body) |c| if (std.ascii.isUpper(c) or std.ascii.isDigit(c)) return true;
    return false;
}

fn longestPiece(text: []const u8, separator: u8) usize {
    var longest: usize = 0;
    var pieces = std.mem.splitScalar(u8, text, separator);
    while (pieces.next()) |piece| longest = @max(longest, piece.len);
    return longest;
}

fn tokenEnd(text: []const u8, start: usize, shape: TokenShape) ?usize {
    const body_start = start + shape.prefix.len;
    var end = body_start;
    while (end < text.len and isTokenBodyChar(shape.body, text[end])) : (end += 1) {}
    if (shape.body == .dotted_random) {
        while (end > body_start and text[end - 1] == '.') : (end -= 1) {}
    }
    const total = end - start;
    if (total < shape.min_bytes) return null;
    const body = text[body_start..end];
    const kept = switch (shape.body) {
        .any, .undotted => true,
        .random => looksRandom(body),
        .dotted_random => looksRandom(body) and longestPiece(body, '.') >= shape.min_piece_bytes,
    };
    return if (kept) end else null;
}

fn matchesInlineKey(text: []const u8, start: usize) ?SecretSpan {
    if (!startsToken(text, start)) return null;
    for (inline_token_shapes) |shape| {
        if (start + shape.prefix.len < text.len and std.mem.startsWith(u8, text[start..], shape.prefix)) {
            if (tokenEnd(text, start, shape)) |end| {
                return throughAssignment(text, .{ .prefix_end = start, .value_len = end - start, .kind = "token" });
            }
        }
    }
    if (start + bearer_shape.prefix.len < text.len and std.ascii.startsWithIgnoreCase(text[start..], bearer_shape.prefix)) {
        if (tokenEnd(text, start, bearer_shape)) |end| {
            return throughAssignment(text, .{ .prefix_end = start, .value_len = end - start, .kind = "token" });
        }
    }
    if (matchesGithubToken(text, start)) |span| return throughAssignment(text, span);
    return null;
}

fn throughAssignment(text: []const u8, token: SecretSpan) SecretSpan {
    const end = token.prefix_end + token.value_len;
    if (end >= text.len or text[end] != '=') return token;
    var key_start = end;
    while (key_start > token.prefix_end and isAssignmentKeyChar(text[key_start - 1])) key_start -= 1;
    const assignment = sensitiveAssignmentFrom(text, key_start) orelse return token;
    const value_end = assignment.prefix_end + assignment.value_len;
    if (value_end <= end) return token;
    return .{ .prefix_end = token.prefix_end, .value_len = value_end - token.prefix_end, .kind = token.kind, .quote = assignment.quote };
}

const github_token_bytes = 40;

fn matchesGithubToken(text: []const u8, start: usize) ?SecretSpan {
    if (start + github_token_bytes > text.len) return null;
    var found = false;
    for (github_token_prefixes) |prefix| {
        if (std.mem.startsWith(u8, text[start..], prefix)) {
            found = true;
            break;
        }
    }
    if (!found) return null;
    var end = start + 4;
    while (end < text.len and isTokenChar(text[end])) : (end += 1) {}
    if (end - (start + 4) < 36) return null;
    return .{ .prefix_end = start, .value_len = end - start, .kind = "github_token" };
}

const aws_access_key_bytes = 20;

fn matchesAwsAccessKey(text: []const u8, start: usize) ?SecretSpan {
    for (aws_key_prefixes) |prefix| {
        if (start + aws_access_key_bytes > text.len or !std.mem.startsWith(u8, text[start..], prefix)) continue;
        const candidate = text[start .. start + aws_access_key_bytes];
        for (candidate) |c| {
            if (!(std.ascii.isUpper(c) or std.ascii.isDigit(c))) return null;
        }
        if (!startsToken(text, start)) return null;
        if (start + aws_access_key_bytes < text.len and isTokenChar(text[start + aws_access_key_bytes])) return null;
        return throughAssignment(text, .{ .prefix_end = start, .value_len = aws_access_key_bytes, .kind = "aws_access_key" });
    }
    return null;
}

fn credentialUrlScheme(text: []const u8, at: usize) ?[]const u8 {
    for ([_][]const u8{ "https://", "http://" }) |scheme| {
        if (std.ascii.startsWithIgnoreCase(text[at..], scheme)) return scheme;
    }
    return null;
}

fn matchesBasicAuthUrl(text: []const u8, start: usize) ?SecretSpan {
    const prefix = credentialUrlScheme(text, start) orelse return null;
    const credential_start = start + prefix.len;
    var i = credential_start;
    var colon: ?usize = null;
    while (i < text.len and text[i] != '\n' and text[i] != '\r' and !std.ascii.isWhitespace(text[i])) : (i += 1) {
        if (text[i] == '/' or text[i] == '?' or text[i] == '#') return null;
        if (text[i] == ':' and colon == null) colon = i;
        if (text[i] == '@') {
            if (colon != null and i > credential_start) {
                return .{ .prefix_end = credential_start, .value_len = i - credential_start, .kind = "url_credentials" };
            }
            return null;
        }
    }
    return null;
}

fn isAuthorityByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c >= 0x80 or std.mem.findScalar(u8, "-._~:@%[]!$&+=", c) != null;
}

fn matchesKeyHost(text: []const u8, start: usize) ?SecretSpan {
    var end = start;
    while (end < text.len and isAuthorityByte(text[end])) end += 1;
    const authority = text[start..end];
    const host_start = if (std.mem.findScalarLast(u8, authority, '@')) |at| start + at + 1 else start;
    if (host_start == end or !hostHoldsKey(text[host_start..end])) return null;
    return .{ .prefix_end = start, .value_len = end - start, .kind = "url_host" };
}

pub fn hostHoldsKey(host: []const u8) bool {
    if (hostHoldsDottedKey(host)) return true;
    var start: usize = 0;
    for (host, 0..) |byte, at| {
        if (byte != '.' or at + 1 >= host.len or host[at + 1] == '.') continue;
        const end = if (at > 0 and host[at - 1] == '.') at + 1 else at;
        if (hostLabelHoldsKey(host[start..end])) return true;
        start = at + 1;
    }
    return hostLabelHoldsKey(host[start..]);
}

fn hostLabelHoldsKey(label: []const u8) bool {
    for (aws_key_prefixes) |prefix| {
        if (!std.ascii.startsWithIgnoreCase(label, prefix)) continue;
        const end = alphanumericEnd(label, 0);
        if (end == aws_access_key_bytes or startsCutMarker(label[end..])) return true;
    }
    for (github_token_prefixes) |prefix| {
        if (!std.ascii.startsWithIgnoreCase(label, prefix)) continue;
        const end = alphanumericEnd(label, prefix.len);
        if (end >= github_token_bytes or startsCutMarker(label[end..])) return true;
    }
    for (inline_token_shapes) |shape| {
        if (shape.body == .dotted_random or !std.ascii.startsWithIgnoreCase(label, shape.prefix)) continue;
        if (hostKeyEnds(label, 0, shape) != null) return true;
    }
    return false;
}

fn hostKeyEnds(text: []const u8, start: usize, shape: TokenShape) ?usize {
    var end = start + shape.prefix.len;
    while (end < text.len and isTokenBodyChar(shape.body, text[end])) end += 1;
    if (std.mem.find(u8, text[start + shape.prefix.len .. end], "...") != null or startsCutMarker(text[end..])) return end;
    var key_end = end;
    while (key_end > start + shape.prefix.len and text[key_end - 1] == '.') key_end -= 1;
    if (key_end - start < shape.min_bytes) return null;
    if (shape.body == .dotted_random and longestPiece(text[start + shape.prefix.len .. key_end], '.') < shape.min_piece_bytes) return null;
    return end;
}

fn startsCutMarker(text: []const u8) bool {
    return std.mem.startsWith(u8, text, "...") or std.mem.startsWith(u8, text, "\u{2026}");
}

fn alphanumericEnd(text: []const u8, from: usize) usize {
    var end = from;
    while (end < text.len and std.ascii.isAlphanumeric(text[end])) end += 1;
    return end;
}

fn hostHoldsDottedKey(host: []const u8) bool {
    var read_to: usize = 0;
    for (0..host.len) |start| {
        if (start < read_to or (start > 0 and host[start - 1] != '.')) continue;
        for (inline_token_shapes) |shape| {
            if (shape.body != .dotted_random or !std.ascii.startsWithIgnoreCase(host[start..], shape.prefix)) continue;
            if (hostKeyEnds(host, start, shape) != null) return true;
            var end = start + shape.prefix.len;
            while (end < host.len and isTokenBodyChar(shape.body, host[end])) end += 1;
            read_to = @max(read_to, end);
        }
    }
    return false;
}

fn matchesSensitiveAssignment(text: []const u8, start: usize) ?SecretSpan {
    if (start > 0 and isAssignmentKeyChar(text[start - 1]) and !escapeSequenceEndsAt(text, start)) return null;
    return sensitiveAssignmentFrom(text, start);
}

fn sensitiveAssignmentFrom(text: []const u8, start: usize) ?SecretSpan {
    if (start >= text.len or !isAssignmentKeyChar(text[start])) return null;
    var eq = start;
    while (eq < text.len and isAssignmentKeyChar(text[eq])) : (eq += 1) {}
    if (eq == start or eq >= text.len or text[eq] != '=') return null;
    const key = text[start..eq];
    if (!isSecretKey(key)) return null;
    const value_start = eq + 1;
    if (secretAssignmentValueSpan(text, start, value_start)) |value| {
        return .{ .prefix_end = value.prefix_end, .value_len = value.value_len, .kind = "assignment", .quote = value.quote };
    }
    return null;
}

pub fn isSecretKey(key: []const u8) bool {
    for (secret_key_names) |name| {
        if (eqlIgnoreCase(key, name)) return true;
    }
    for (secret_key_parts) |part| {
        if (containsIgnoreCase(key, part)) return true;
    }
    return false;
}

const secret_key_names = [_][]const u8{ "passwd", "database_url" };
const secret_key_parts = [_][]const u8{ "password", "api_key", "apikey", "secret", "token", "private_key", "access_key" };

pub fn isCountKey(key: []const u8) bool {
    if (endsWithIgnoreCase(key, "tokens")) return true;
    if (key.len > "Count".len and std.mem.endsWith(u8, key, "Count")) return true;
    return endsWithIgnoreCase(key, "_count") or endsWithIgnoreCase(key, "-count");
}

pub fn hasSecretKeyPart(word: []const u8) bool {
    for (secret_key_words) |part| {
        if (containsIgnoreCase(word, part)) return true;
    }
    return false;
}

const secret_key_words = [_][]const u8{
    "passwd",
    "database_url",
    "database-url",
    "databaseurl",
    "password",
    "api_key",
    "api-key",
    "apikey",
    "secret",
    "token",
    "private_key",
    "private-key",
    "privatekey",
    "access_key",
    "access-key",
    "accesskey",
};

fn matchesPasswordOrCookie(text: []const u8, start: usize) ?SecretSpan {
    if (start > 0 and text[start - 1] == '\\') return null;
    switch (text[start]) {
        '-' => return matchesPasswordFlag(text, start) orelse matchesMysqlPassword(text, start),
        'c', 'C' => if (matchesCookieHeader(text, start)) |span| return span,
        else => {},
    }
    if (!isAssignmentKeyChar(text[start])) return null;
    if (start > 0 and isAssignmentKeyChar(text[start - 1]) and !followsLineGap(text, start)) return null;
    if (text[start] == 'p') {
        if (matchesNetrcPassword(text, start)) |span| return span;
    }
    return matchesPasswordField(text, start);
}

fn matchesPasswordFlag(text: []const u8, start: usize) ?SecretSpan {
    if (text[start] != '-') return null;
    if (start > 0 and !isWordGap(text[start - 1]) and !followsLineGap(text, start)) return null;
    for ([_][]const u8{ "--password", "--passwd" }) |flag| {
        if (!std.mem.startsWith(u8, text[start..], flag)) continue;
        var value_start = start + flag.len;
        if (value_start >= text.len or !isLineSpace(text[value_start])) return null;
        while (value_start < text.len and isLineSpace(text[value_start])) value_start += 1;
        if (value_start < text.len and text[value_start] == '-') return null;
        return wordValueSpan(text, value_start, "password_flag");
    }
    return null;
}

const mysql_client_prefixes = [_][]const u8{ "mysql", "mariadb" };

fn matchesMysqlPassword(text: []const u8, start: usize) ?SecretSpan {
    if (text[start] != '-') return null;
    if (start == 0 or !isLineSpace(text[start - 1])) return null;
    if (!std.mem.startsWith(u8, text[start..], "-p")) return null;
    const value_start = start + 2;
    if (value_start >= text.len or std.ascii.isWhitespace(text[value_start])) return null;
    const line_start = lineStartWithin(text, start) orelse return null;
    if (!lineRunsMysqlClient(text[line_start..start])) return null;
    return wordValueSpan(text, value_start, "mysql_password");
}

fn lineRunsMysqlClient(line: []const u8) bool {
    for (0..line.len) |at| {
        if (at > 0 and !(isWordGap(line[at - 1]) or line[at - 1] == '/')) continue;
        for (mysql_client_prefixes) |prefix| {
            if (std.mem.startsWith(u8, line[at..], prefix)) return true;
        }
    }
    return false;
}

fn matchesNetrcPassword(text: []const u8, start: usize) ?SecretSpan {
    if (text[start] != 'p') return null;
    if (start > 0 and !isLineSpace(text[start - 1]) and !followsLineGap(text, start)) return null;
    const keyword = "password";
    if (!std.mem.startsWith(u8, text[start..], keyword)) return null;
    var value_start = start + keyword.len;
    if (value_start >= text.len or !isLineSpace(text[value_start])) return null;
    while (value_start < text.len and isLineSpace(text[value_start])) value_start += 1;
    const span = wordValueSpan(text, value_start, "netrc_password") orelse return null;
    const segment = fieldSegment(text, start) orelse return null;
    const indent = indentEnd(text, segment.begin);
    if (indent > start) return null;
    const before = text[indent..start];
    if (before.len == 0) {
        const after = text[span.prefix_end + span.value_len .. @max(segment.end, span.prefix_end + span.value_len)];
        return if (std.mem.trim(u8, after, " \t").len == 0) span else null;
    }
    const is_entry = std.mem.startsWith(u8, before, "machine ") or std.mem.startsWith(u8, before, "default ");
    return if (is_entry and std.mem.find(u8, before, " login ") != null) span else null;
}

const FieldSegment = struct { begin: usize, end: usize, in_string: bool };

fn fieldSegment(text: []const u8, start: usize) ?FieldSegment {
    const line_start = lineStartWithin(text, start) orelse return null;
    const line_end = lineEndWithin(text, start) orelse return null;
    const open = openQuoteBefore(text, line_start, start);
    var end = start;
    while (end < line_end and !closesQuote(text, end, open)) end += 1;
    if (end < line_end) end -= @min(backslashRunBefore(text, end), end - start);
    if (open) |quote| return .{ .begin = quote.at + 1, .end = end, .in_string = true };
    return .{ .begin = line_start, .end = end, .in_string = false };
}

const OpenQuote = struct { at: usize, char: u8, backslashes: usize };

fn openQuoteBefore(text: []const u8, from: usize, to: usize) ?OpenQuote {
    var open: ?OpenQuote = null;
    for (from..to) |at| {
        if (text[at] == '\'' or text[at] == '"') open = .{ .at = at, .char = text[at], .backslashes = backslashRunBefore(text, at) };
    }
    return open;
}

fn unclosedQuoteBefore(text: []const u8, from: usize, to: usize) ?OpenQuote {
    var open: ?OpenQuote = null;
    var at = from;
    while (at < to) : (at += 1) {
        if (text[at] != '\'' and text[at] != '"') continue;
        const backslashes = backslashRunBefore(text, at);
        if (open) |quote| {
            if (text[at] == quote.char and backslashes == quote.backslashes) {
                open = null;
            }
        } else {
            open = .{ .at = at, .char = text[at], .backslashes = backslashes };
        }
    }
    return open;
}

fn closesQuote(text: []const u8, at: usize, open: ?OpenQuote) bool {
    if (text[at] != '\'' and text[at] != '"') return false;
    const backslashes = backslashRunBefore(text, at);
    const quote = open orelse return backslashes == 0;
    return (text[at] == quote.char and backslashes == quote.backslashes) or
        (quote.backslashes > 0 and backslashes == 0 and text[at] == '"');
}

fn backslashRunBefore(text: []const u8, at: usize) usize {
    var start = at;
    while (start > 0 and text[start - 1] == '\\') start -= 1;
    return at - start;
}

fn matchesCookieHeader(text: []const u8, start: usize) ?SecretSpan {
    const name = "cookie";
    if (std.ascii.toLower(text[start]) != 'c') return null;
    if (start > 0 and std.ascii.isAlphanumeric(text[start - 1]) and !followsLineGap(text, start)) return null;
    if (start + name.len > text.len or !eqlIgnoreCase(text[start..][0..name.len], name)) return null;
    var at = start + name.len;
    const json_key = at < text.len and text[at] == '"';
    if (json_key) at += 1;
    if (at >= text.len or text[at] != ':') return null;
    at += 1;
    while (at < text.len and isLineSpace(text[at])) at += 1;
    var quote: ?u8 = null;
    if (at < text.len and text[at] == '"') {
        quote = '"';
        at += 1;
    }
    if (json_key and quote == null) return null;
    var name_end = at;
    while (name_end < text.len and (isTokenChar(text[name_end]) or text[name_end] == '%')) name_end += 1;
    if (name_end == at or name_end >= text.len or text[name_end] != '=') return null;
    const open: ?OpenQuote = if (quote) |q|
        .{ .at = at - 1, .char = q, .backslashes = 0 }
    else if (lineStartWithin(text, start)) |line_start|
        unclosedQuoteBefore(text, line_start, start)
    else
        null;
    var end = name_end;
    while (end < text.len and text[end] != '\r' and lineBreakLen(text, end) == 0) : (end += 1) {
        if (open != null and closesQuote(text, end, open)) {
            end -= @min(backslashRunBefore(text, end), end - name_end);
            break;
        }
    }
    const value = std.mem.trimEnd(u8, text[at..end], " \t");
    return .{ .prefix_end = at, .value_len = value.len, .kind = "cookie", .quote = quote };
}

fn isSecretFieldName(key: []const u8) bool {
    if (isSecretKey(key) or hasSecretKeyPart(key)) return true;
    return eqlIgnoreCase(key, "authorization") or
        eqlIgnoreCase(key, "credential") or
        eqlIgnoreCase(key, "credentials");
}

const password_field_type_words = [_][]const u8{ "str", "string", "bool", "boolean", "int", "number", "bytes", "any", "null", "none", "true", "false" };
const min_bare_password_field_bytes = 4;

fn matchesPasswordField(text: []const u8, start: usize) ?SecretSpan {
    if (start > 0 and isAssignmentKeyChar(text[start - 1]) and !followsLineGap(text, start)) return null;
    if (!isAssignmentKeyChar(text[start])) return null;
    var key_end = start;
    while (key_end < text.len and isAssignmentKeyChar(text[key_end])) key_end += 1;
    if (key_end >= text.len or (text[key_end] != ':' and text[key_end] != '"' and text[key_end] != '\'')) return null;
    if (!isSecretFieldName(text[start..key_end])) return null;
    var at = key_end;
    const json_key = start > 0 and (text[start - 1] == '"' or text[start - 1] == '\'') and
        at < text.len and text[at] == text[start - 1];
    if (json_key) {
        at += 1;
        if (at >= text.len or text[at] != ':') return null;
        at += 1;
        while (at < text.len and isLineSpace(text[at])) at += 1;
        if (at >= text.len or (text[at] != '"' and text[at] != '\'')) return null;
        return wordValueSpan(text, at, "password_field");
    }
    const segment = fieldSegment(text, start) orelse return null;
    if (at >= text.len or text[at] != ':') return null;
    at += 1;
    if (at >= text.len or !isLineSpace(text[at])) return null;
    while (at < text.len and isLineSpace(text[at])) at += 1;
    if (segment.in_string and at >= segment.end) return null;
    const span = wordValueSpan(text, at, "password_field") orelse return null;
    if (span.quote != null or escapedQuoteAt(text, at)) return span;
    const value = text[span.prefix_end..][0..span.value_len];
    if (value.len < min_bare_password_field_bytes) return null;
    if (std.mem.findScalar(u8, "{$%<([", value[0]) != null) return null;
    const value_end = span.prefix_end + span.value_len;
    if (std.mem.trim(u8, text[value_end..@max(segment.end, value_end)], " \t").len != 0) return null;
    switch (value[value.len - 1]) {
        ',', ';', '{', '(', '[' => return null,
        else => {},
    }
    for (password_field_type_words) |word| {
        if (eqlIgnoreCase(value, word)) return null;
    }
    return span;
}

fn wordValueSpan(text: []const u8, value_start: usize, kind: []const u8) ?SecretSpan {
    if (value_start >= text.len) return null;
    if (escapedQuoteAt(text, value_start)) {
        var quote_at = value_start;
        while (text[quote_at] == '\\') quote_at += 1;
        const backslashes = quote_at - value_start;
        const quote = text[quote_at];
        const content_start = quote_at + 1;
        var end = content_start;
        while (end < text.len and text[end] != '\r' and lineBreakLen(text, end) == 0 and
            !(text[end] == quote and backslashRunBefore(text, end) == backslashes)) : (end += 1)
        {}
        const closed = end < text.len and text[end] == quote;
        const value_end = if (closed) end - backslashes else end - backslashRunBefore(text, end);
        if (value_end <= content_start) return null;
        return .{ .prefix_end = content_start, .value_len = value_end - content_start, .kind = kind };
    }
    const first = text[value_start];
    if (first == '\'' or first == '"') {
        const content_start = value_start + 1;
        var end = content_start;
        while (end < text.len and text[end] != '\r' and lineBreakLen(text, end) == 0 and text[end] != first) : (end += 1) {}
        if (end == content_start) return null;
        return .{ .prefix_end = content_start, .value_len = end - content_start, .kind = kind, .quote = first };
    }
    var end = value_start;
    while (end < text.len and !std.ascii.isWhitespace(text[end]) and text[end] != '"' and text[end] != '\'' and
        lineBreakLen(text, end) == 0 and !std.mem.startsWith(u8, text[end..], "\\r") and !escapedQuoteAt(text, end)) : (end += 1)
    {}
    if (end == value_start) return null;
    return .{ .prefix_end = value_start, .value_len = end - value_start, .kind = kind };
}

fn isLineSpace(c: u8) bool {
    return c == ' ' or c == '\t';
}

fn isWordGap(c: u8) bool {
    return std.ascii.isWhitespace(c) or c == '\'' or c == '"' or c == '(' or c == ';' or c == '&' or c == '|' or c == '`';
}

const max_field_line_bytes = 1024;

fn lineStartWithin(text: []const u8, index: usize) ?usize {
    const floor = index -| max_field_line_bytes;
    var at = index;
    while (at > floor and !followsLineBreak(text, at)) at -= 1;
    if (at == 0 or followsLineBreak(text, at)) return at;
    return null;
}

fn lineEndWithin(text: []const u8, index: usize) ?usize {
    const ceiling = @min(text.len, index + max_field_line_bytes);
    var end = index;
    while (end < ceiling and lineBreakLen(text, end) == 0) end += 1;
    if (end < ceiling or end == text.len or lineBreakLen(text, end) != 0) return end;
    return null;
}

fn lineBreakLen(text: []const u8, at: usize) usize {
    const rest = text[at..];
    if (std.mem.startsWith(u8, rest, "\n")) return 1;
    if (std.mem.startsWith(u8, rest, "\r\n")) return 2;
    if (std.mem.startsWith(u8, rest, "\\n")) return 2;
    if (std.mem.startsWith(u8, rest, "\\r\\n")) return 4;
    return 0;
}

fn indentEnd(text: []const u8, at: usize) usize {
    const rule = "\xe2\x94\x82";
    var end = at;
    while (end < text.len) {
        if (text[end] == ' ' or text[end] == '\t') {
            end += 1;
        } else if (std.mem.startsWith(u8, text[end..], "\\t")) {
            end += 2;
        } else if (std.mem.startsWith(u8, text[end..], rule)) {
            end += rule.len;
        } else break;
    }
    return end;
}

fn escapedQuoteAt(text: []const u8, at: usize) bool {
    if (at >= text.len or text[at] != '\\') return false;
    var end = at;
    while (end < text.len and text[end] == '\\') end += 1;
    return end > at and (end - at) % 2 == 1 and end < text.len and (text[end] == '"' or text[end] == '\'');
}

fn followsLineGap(text: []const u8, at: usize) bool {
    if (followsLineBreak(text, at)) return true;
    return at >= 2 and std.mem.eql(u8, text[at - 2 .. at], "\\t");
}

fn followsLineBreak(text: []const u8, at: usize) bool {
    if (at >= 1 and text[at - 1] == '\n') return true;
    return at >= 2 and std.mem.eql(u8, text[at - 2 .. at], "\\n");
}

const AssignmentValueSpan = struct { prefix_end: usize, value_len: usize, quote: ?u8 = null };

fn secretAssignmentValueSpan(text: []const u8, assignment_start: usize, value_start: usize) ?AssignmentValueSpan {
    const value = assignmentValueSpan(text, assignment_start, value_start) orelse return null;
    if (isPureSymbolicAssignment(text, assignment_start, value_start, value)) return null;
    return value;
}

fn isPureSymbolicAssignment(text: []const u8, assignment_start: usize, value_start: usize, value: AssignmentValueSpan) bool {
    if (text[value_start] == '\'') return false;
    if (!isPureShellVariableReference(text[value.prefix_end .. value.prefix_end + value.value_len])) return false;
    const value_end = value.prefix_end + value.value_len;
    const outer_double_quoted = assignment_start > 0 and text[assignment_start - 1] == '"';
    if (text[value_start] != '"' and !outer_double_quoted) {
        return value_end == text.len or isShellWordBoundary(text, value_end);
    }
    const closing_quote = value_end;
    if (closing_quote >= text.len or text[closing_quote] != '"') return false;
    const next = closing_quote + 1;
    return next == text.len or isShellWordBoundary(text, next);
}

fn isShellWordBoundary(text: []const u8, index: usize) bool {
    return switch (text[index]) {
        ' ', '\t', '\n', ';', '&', '|', ')' => true,
        '<', '>' => index + 1 == text.len or text[index + 1] != '(',
        else => false,
    };
}

fn isPureShellVariableReference(value: []const u8) bool {
    if (value.len < 2 or value[0] != '$') return false;
    if (value[1] == '{') {
        if (value.len < 4 or value[value.len - 1] != '}') return false;
        return isShellVariableName(value[2 .. value.len - 1]);
    }
    return isShellVariableName(value[1..]);
}

fn isShellVariableName(value: []const u8) bool {
    if (value.len == 0 or !(std.ascii.isAlphabetic(value[0]) or value[0] == '_')) return false;
    for (value[1..]) |byte| {
        if (!(std.ascii.isAlphanumeric(byte) or byte == '_')) return false;
    }
    return true;
}

fn assignmentValueSpan(text: []const u8, assignment_start: usize, value_start: usize) ?AssignmentValueSpan {
    if (value_start >= text.len) return null;
    if (escapedQuoteAt(text, value_start)) {
        var quote_at = value_start;
        while (text[quote_at] == '\\') quote_at += 1;
        const backslashes = quote_at - value_start;
        const quote = text[quote_at];
        const content_start = quote_at + 1;
        var end = content_start;
        while (end < text.len and text[end] != '\r' and lineBreakLen(text, end) == 0 and
            !(text[end] == quote and backslashRunBefore(text, end) == backslashes)) : (end += 1)
        {}
        const closed = end < text.len and text[end] == quote;
        const value_end = if (closed) end - backslashes else end - backslashRunBefore(text, end);
        if (value_end <= content_start) return null;
        return .{ .prefix_end = content_start, .value_len = value_end - content_start, .quote = quote };
    }
    if (text[value_start] == '"' or text[value_start] == '\'') {
        const quote = text[value_start];
        const content_start = value_start + 1;
        var end = content_start;
        while (end < text.len and text[end] != '\n' and text[end] != '\r' and text[end] != quote) : (end += 1) {}
        const value_len = end - content_start;
        if (value_len >= 1) return .{ .prefix_end = content_start, .value_len = value_len, .quote = quote };
        return null;
    }
    if (assignment_start > 0 and text[assignment_start - 1] == '"') {
        var end = value_start;
        while (end < text.len and text[end] != '\n' and text[end] != '\r' and text[end] != '"') : (end += 1) {}
        const value_len = end - value_start;
        if (value_len >= 1) return .{ .prefix_end = value_start, .value_len = value_len, .quote = '"' };
        return null;
    }
    var end = value_start;
    while (end < text.len and text[end] != '\n' and text[end] != '\r' and !std.ascii.isWhitespace(text[end]) and text[end] != '"' and text[end] != '\'') : (end += 1) {}
    if (end == value_start) return null;
    return .{ .prefix_end = value_start, .value_len = end - value_start };
}

fn inSecretRun(c: u8) bool {
    if (c >= 0x80 or std.ascii.isWhitespace(c)) return false;
    return switch (c) {
        '"', '\'', '`', '\\', ',', ';', '(', ')', '[', ']', '{', '}', '<', '>', '|' => false,
        else => true,
    };
}

fn startsToken(text: []const u8, start: usize) bool {
    if (start == 0 or !isTokenChar(text[start - 1])) return true;
    return escapeSequenceEndsAt(text, start);
}

fn escapeSequenceEndsAt(text: []const u8, end: usize) bool {
    if (end < 2) return false;
    const final = text[end - 1];
    if (final < 0x30 or final > 0x7e) return false;
    var at = end - 1;
    while (at > 0 and text[at - 1] >= 0x20 and text[at - 1] <= 0x2f) at -= 1;
    if (at > 0 and text[at - 1] == 0x1b) return true;
    if (at > 1 and text[at - 1] == '[' and text[at - 2] == 0x1b) return true;
    if (at > 1 and text[at - 1] == 0x9b and text[at - 2] == 0xc2) return true;
    if (final >= 0x40) {
        at = end - 1;
        while (at > 0 and text[at - 1] >= 0x20 and text[at - 1] <= 0x3f) at -= 1;
        if (at > 1 and text[at - 1] == '[' and text[at - 2] == 0x1b) return true;
        if (at > 1 and text[at - 1] == 0x9b and text[at - 2] == 0xc2) return true;
    }
    return false;
}

fn isAssignmentKeyChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isTokenChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.';
}

fn eqlIgnoreCase(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        if (std.ascii.toLower(ca) != std.ascii.toLower(cb)) return false;
    }
    return true;
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    const last_start = haystack.len - needle.len;
    var i: usize = 0;
    while (i <= last_start) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

fn endsWithIgnoreCase(text: []const u8, suffix: []const u8) bool {
    if (suffix.len > text.len) return false;
    return std.ascii.eqlIgnoreCase(text[text.len - suffix.len ..], suffix);
}

test "maskSecrets masks secret named fields and quoted values" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { input: []const u8, secret: []const u8 }{
        .{ .input = "{\"password\":\"opaque-pass-value\",\"max_tokens\":4096}", .secret = "opaque-pass-value" },
        .{ .input = "token: opaque-token-value\n", .secret = "opaque-token-value" },
        .{ .input = "api_key=\"quoted secret value\"", .secret = "quoted secret value" },
        .{ .input = "Cookie: access_token=\"opaqueTokenValue123\"", .secret = "opaqueTokenValue123" },
        .{ .input = "\\tpassword: hunter2", .secret = "hunter2" },
        .{ .input = "{\"error\":\"bad params\\n\\tpassword: hunter2\"}", .secret = "hunter2" },
        .{ .input = "machine h.example login alice password netrcSecret", .secret = "netrcSecret" },
    };
    for (cases) |case| {
        const masked = try maskSecrets(arena, case.input);
        try std.testing.expect(std.mem.find(u8, masked, case.secret) == null);
        try std.testing.expect(std.mem.find(u8, masked, redaction_marker) != null);
    }
    const json = "{\"password\":\"opaque-pass-value\",\"max_tokens\":4096}";
    const masked_json = try maskSecrets(arena, json);
    try std.testing.expect(std.mem.find(u8, masked_json, "4096") != null);
    try std.testing.expect(try std.json.validate(arena, masked_json));
}

test "maskSecrets keeps escaped quotes and cookie values whole" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const token = "opaqueTokenValue123";
    const cases = [_][]const u8{
        "Cookie: access_token=\"" ++ token ++ "\"",
        "< Set-Cookie: session_token=\"" ++ token ++ " x\"; Path=/; HttpOnly",
        "{\"output\":\"> Cookie: access_token=\\\"" ++ token ++ "\\\"\\nok\"}",
        "curl -H 'Cookie: access_token=\"" ++ token ++ "\"' https://example.com",
    };
    for (cases) |input| {
        const masked = try maskSecrets(arena, input);
        try std.testing.expect(std.mem.find(u8, masked, token) == null);
        try std.testing.expect(std.mem.find(u8, masked, redaction_marker) != null);
    }
    const json = "{\"output\":\"> Cookie: access_token=\\\"" ++ token ++ "\\\"\\nok\"}";
    try std.testing.expect(try std.json.validate(arena, try maskSecrets(arena, json)));
}

test "maskSecrets masks escaped quoted values cut before their closing quote" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const inputs = [_][]const u8{
        \\{"command":"psql --password \"opaqueSid123
        ,
        \\{"command":"printf \"password: \\\"opaqueSid123
        ,
        \\{"command":"echo \"machine h login u password \\\"opaqueSid123\\
        ,
    };
    for (inputs) |input| {
        const masked = try maskSecrets(arena, input);
        try std.testing.expect(std.mem.find(u8, masked, "opaqueSid123") == null);
    }
}

test "maskSecrets does not fail on escape and quote combinations" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const pieces = [_][]const u8{ "\\t", "\\n", "\\", "\"", "'", " ", "\n", "password", ":", "=", "-p", "--password ", "mysql ", "machine ", " login ", "cookie: ", "a=b", "x" };
    var text_buf: [128]u8 = undefined;
    var out_buf: [256]u8 = undefined;
    var picks: [4]usize = @splat(0);
    while (true) {
        var len: usize = 0;
        for (picks) |pick| {
            @memcpy(text_buf[len..][0..pieces[pick].len], pieces[pick]);
            len += pieces[pick].len;
        }
        const text = text_buf[0..len];
        const masked = try maskSecrets(arena, text);
        const into = maskSecretsInto(&out_buf, text);
        try std.testing.expect(std.mem.startsWith(u8, masked, into));
        _ = arena_state.reset(.retain_capacity);
        var digit: usize = 0;
        while (digit < picks.len) : (digit += 1) {
            picks[digit] += 1;
            if (picks[digit] < pieces.len) break;
            picks[digit] = 0;
        }
        if (digit == picks.len) break;
    }
}

test "maskSecrets masks cut short tokens and ANSI styled tokens" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const short_token = "key ghp_" ++ repeat("A", 12) ++ "...";
    const masked = try maskSecretsCutShort(arena, short_token);
    try std.testing.expect(std.mem.find(u8, masked, "AAAA") == null);
    try std.testing.expect(std.mem.find(u8, masked, redaction_marker) != null);
    const unicode_cut = try maskSecretsCutShort(arena, "sk-proj-abc\u{2026}");
    try std.testing.expect(std.mem.find(u8, unicode_cut, "abc") == null);
    const styled = "prefix \x1b[31mghp_" ++ repeat("B", 36) ++ "\x1b[0m suffix";
    const masked_styled = try maskSecrets(arena, styled);
    try std.testing.expect(std.mem.find(u8, masked_styled, "BBBB") == null);
    try std.testing.expect(std.mem.find(u8, masked_styled, redaction_marker) != null);
    const bearer_cut = try maskSecretsCutShort(arena, "Bearer abcdef...");
    try std.testing.expect(std.mem.find(u8, bearer_cut, "abcdef") == null);
}

test "maskSecretsInto never writes a secret prefix at the buffer boundary" {
    const input = "context API_KEY=SuperSecretBoundaryValue end";
    var out: [64]u8 = undefined;
    for (0..out.len + 1) |limit| {
        const written = maskSecretsInto(out[0..limit], input);
        try std.testing.expect(std.mem.find(u8, written, "SuperSecret") == null);
        try std.testing.expect(std.mem.find(u8, written, "Super") == null);
        const full = try maskSecrets(std.testing.allocator, input);
        defer std.testing.allocator.free(full);
        try std.testing.expect(std.mem.startsWith(u8, full, written));
    }
}

test "secret key and count rules preserve useful diagnostics" {
    for ([_][]const u8{ "max_tokens", "token_count", "token-count", "tokenCount", "INPUT_TOKEN_COUNT" }) |key| {
        try std.testing.expect(isCountKey(key));
    }
    for ([_][]const u8{ "account", "account_pin", "token", "secretcount", "Count" }) |key| {
        try std.testing.expect(!isCountKey(key));
    }
    for ([_][]const u8{ "password", "api_key", "access_token", "db_passwd", "DATABASE_URL", "x-api-key", "privateKey" }) |key| {
        try std.testing.expect(isSecretKey(key) or hasSecretKeyPart(key));
    }
    for ([_][]const u8{ "name", "owner", "region", "api", "key" }) |key| {
        try std.testing.expect(!isSecretKey(key) and !hasSecretKeyPart(key));
    }
}
