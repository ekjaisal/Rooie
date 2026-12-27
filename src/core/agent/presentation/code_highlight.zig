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
const shared_theme = @import("../../shared/theme.zig");
const languages = @import("code_highlight_languages.zig");

const Allocator = std.mem.Allocator;

pub const Theme = enum {
    dark,
    light,
};

const Palette = shared_theme.SyntaxPalette;

const dark_palette: Palette = shared_theme.rooie_dark.syntax;
const light_palette: Palette = shared_theme.rooie_light.syntax;

fn paletteForTheme(theme: Theme) Palette {
    const active = shared_theme.current();
    if (active.light == (theme == .light)) return active.syntax;
    return switch (theme) {
        .dark => dark_palette,
        .light => light_palette,
    };
}

pub fn highlight(
    alloc: Allocator,
    source: []const u8,
    profile: *const languages.Profile,
    theme: Theme,
    base: ?[]const u8,
) ![]u8 {
    var styled: std.ArrayList(u8) = .empty;
    errdefer styled.deinit(alloc);
    const palette = paletteForTheme(theme);
    if (base) |base_style| try styled.appendSlice(alloc, base_style);
    if (!palette.enabled) {
        try styled.appendSlice(alloc, source);
        return styled.toOwnedSlice(alloc);
    }
    var index: usize = 0;
    var command_position = profile.command_words;
    while (index < source.len) {
        const byte = source[index];
        if (byte == '\n') {
            try styled.append(alloc, '\n');
            command_position = profile.command_words;
            index += 1;
            continue;
        }
        if (blockCommentEnd(source, index, profile.block_comment)) |end| {
            try appendStyled(alloc, &styled, palette.comment_style, source[index..end], base);
            command_position = false;
            index = end;
            continue;
        }
        if (lineCommentEnd(source, index, profile.line_comments)) |end| {
            try appendStyled(alloc, &styled, palette.comment_style, source[index..end], base);
            command_position = false;
            index = end;
            continue;
        }
        if (isQuote(byte, profile.quotes)) {
            const end = quotedEnd(source, index);
            if (byte == '"' and profile.dollar_vars) {
                try appendDoubleQuoted(alloc, &styled, palette, source[index..end], base);
            } else {
                try appendStyled(alloc, &styled, palette.string_style, source[index..end], base);
            }
            command_position = false;
            index = end;
            continue;
        }
        if (isNumberStart(source, index)) {
            const end = numberEnd(source, index);
            if (profile.bare_numbers or fdContext(source, index, end)) {
                try appendStyled(alloc, &styled, palette.number_style, source[index..end], base);
            } else {
                try styled.appendSlice(alloc, source[index..end]);
            }
            command_position = false;
            index = end;
            continue;
        }
        if (profile.dollar_vars and byte == '$') {
            if (index + 1 < source.len and source[index + 1] == '(') {
                try appendStyled(alloc, &styled, palette.operator_style, "$(", base);
                command_position = true;
                index += 2;
                continue;
            }
            if (dollarVarEnd(source, index)) |end| {
                try appendStyled(alloc, &styled, palette.variable_style, source[index..end], base);
                command_position = false;
                index = end;
                continue;
            }
        }
        if (profile.dollar_vars and byte == '~' and tildeStart(source, index, profile.operators)) {
            try appendStyled(alloc, &styled, palette.variable_style, "~", base);
            command_position = false;
            index += 1;
            continue;
        }
        if (profile.dash_flags and byte == '-') {
            if (flagEnd(source, index, profile.operators)) |end| {
                try appendStyled(alloc, &styled, palette.number_style, source[index..end], base);
                command_position = false;
                index = end;
                continue;
            }
        }
        if (isOperatorChar(byte, profile.operators)) {
            const end = operatorRunEnd(source, index, profile.operators);
            const run = source[index..end];
            try appendStyled(alloc, &styled, palette.operator_style, run, base);
            command_position = std.mem.findScalar(u8, run, '<') == null and
                std.mem.findScalar(u8, run, '>') == null;
            index = end;
            continue;
        }
        if (profile.command_words and byte == '`') {
            try styled.append(alloc, byte);
            command_position = true;
            index += 1;
            continue;
        }
        if (isIdentifierStart(byte)) {
            const end = identifierEnd(source, index);
            const token = source[index..end];
            const after_separator = index > 0 and source[index - 1] == '/';
            var styled_word = false;
            if (profile.command_words) {
                if (command_position and !after_separator) {
                    const style = if (inList(token, &command_prefixes, .sensitive))
                        palette.keyword_style
                    else
                        palette.function_style;
                    try appendStyled(alloc, &styled, style, token, base);
                    styled_word = true;
                }
            } else if (!after_separator and (profile.keywords.len > 0 or profile.literals.len > 0)) {
                const token_hash = languages.packedWordHash(token);
                if (inPackedList(token, token_hash, profile.keywords, profile.keyword_case)) {
                    try appendStyled(alloc, &styled, palette.keyword_style, token, base);
                    styled_word = true;
                } else if (inPackedList(token, token_hash, profile.literals, profile.keyword_case)) {
                    try appendStyled(alloc, &styled, palette.number_style, token, base);
                    styled_word = true;
                }
            }
            if (!styled_word) try styled.appendSlice(alloc, token);
            if (profile.command_words) {
                command_position = styled_word and command_position and
                    inList(token, &command_prefixes, .sensitive);
            }
            index = end;
            continue;
        }
        try styled.append(alloc, byte);
        if (!std.ascii.isWhitespace(byte)) command_position = false;
        index += 1;
    }
    return styled.toOwnedSlice(alloc);
}

const command_prefixes = [_][]const u8{ "if", "then", "elif", "else", "while", "until", "do" };

fn fdContext(source: []const u8, start: usize, end: usize) bool {
    if (end < source.len and (source[end] == '>' or source[end] == '<')) return true;
    if (start > 0 and (source[start - 1] == '>' or source[start - 1] == '<')) return true;
    if (start > 1 and source[start - 1] == '&' and (source[start - 2] == '>' or source[start - 2] == '<')) return true;
    return false;
}

fn tildeStart(source: []const u8, index: usize, operators: []const u8) bool {
    if (index > 0) {
        const prev = source[index - 1];
        if (!std.ascii.isWhitespace(prev) and !isOperatorChar(prev, operators) and prev != '(' and prev != '`') return false;
    }
    const next = index + 1;
    return next < source.len and
        (source[next] == '/' or isIdentifierStart(source[next]) or std.ascii.isDigit(source[next]));
}

fn appendDoubleQuoted(alloc: Allocator, out: *std.ArrayList(u8), palette: Palette, text: []const u8, base: ?[]const u8) !void {
    const inner_end = text.len - 1;
    var chunk_start: usize = 0;
    var i: usize = 1;
    while (i < inner_end) {
        if (text[i] == '$' and (i == 0 or text[i - 1] != '\\')) {
            var var_end: ?usize = null;
            if (i + 1 < inner_end and text[i + 1] == '(') {
                var_end = i + 2;
            } else if (dollarVarEndWithin(text, i, inner_end)) |end| {
                var_end = end;
            }
            if (var_end) |end| {
                if (chunk_start < i) try appendStyled(alloc, out, palette.string_style, text[chunk_start..i], base);
                try appendStyled(alloc, out, palette.variable_style, text[i..end], base);
                i = end;
                chunk_start = end;
                continue;
            }
        }
        i += 1;
    }
    if (chunk_start < inner_end) try appendStyled(alloc, out, palette.string_style, text[chunk_start..inner_end], base);
    try appendStyled(alloc, out, palette.string_style, text[inner_end..], base);
}

fn appendStyled(alloc: Allocator, out: *std.ArrayList(u8), style: []const u8, text: []const u8, base: ?[]const u8) !void {
    try out.appendSlice(alloc, style);
    try out.appendSlice(alloc, text);
    try out.appendSlice(alloc, shared_theme.closingFor(style));
    if (base) |base_style| try out.appendSlice(alloc, base_style);
}

pub fn highlightDiff(
    alloc: Allocator,
    source: []const u8,
    theme: Theme,
    added: []const u8,
    removed: []const u8,
) ![]u8 {
    var styled: std.ArrayList(u8) = .empty;
    errdefer styled.deinit(alloc);
    const palette = paletteForTheme(theme);
    if (!palette.enabled) {
        try styled.appendSlice(alloc, source);
        return styled.toOwnedSlice(alloc);
    }
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        const style: ?[]const u8 = if (std.mem.startsWith(u8, line, "+++") or std.mem.startsWith(u8, line, "---"))
            palette.comment_style
        else if (std.mem.startsWith(u8, line, "+"))
            added
        else if (std.mem.startsWith(u8, line, "-"))
            removed
        else if (std.mem.startsWith(u8, line, "@@"))
            palette.keyword_style
        else if (std.mem.startsWith(u8, line, "diff ") or
            std.mem.startsWith(u8, line, "index ") or
            std.mem.startsWith(u8, line, "new file") or
            std.mem.startsWith(u8, line, "deleted file") or
            std.mem.startsWith(u8, line, "similarity") or
            std.mem.startsWith(u8, line, "rename "))
            palette.comment_style
        else
            null;
        if (style) |line_style| {
            try styled.appendSlice(alloc, line_style);
            try styled.appendSlice(alloc, line);
            try styled.appendSlice(alloc, shared_theme.closingFor(line_style));
        } else {
            try styled.appendSlice(alloc, line);
        }
        if (lines.peek() != null) try styled.append(alloc, '\n');
    }
    return styled.toOwnedSlice(alloc);
}

fn blockCommentEnd(source: []const u8, index: usize, block_comment: ?languages.BlockComment) ?usize {
    const comment = block_comment orelse return null;
    if (!std.mem.startsWith(u8, source[index..], comment.start)) return null;
    const content_start = index + comment.start.len;
    const close_start = std.mem.indexOfPos(u8, source, content_start, comment.end) orelse return source.len;
    return close_start + comment.end.len;
}

fn lineCommentEnd(source: []const u8, index: usize, prefixes: []const []const u8) ?usize {
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, source[index..], prefix)) return lineEnd(source, index);
    }
    return null;
}

fn lineEnd(source: []const u8, start: usize) usize {
    return std.mem.indexOfScalarPos(u8, source, start, '\n') orelse source.len;
}

fn isQuote(byte: u8, quotes: []const u8) bool {
    return std.mem.indexOfScalar(u8, quotes, byte) != null;
}

fn quotedEnd(source: []const u8, start: usize) usize {
    const quote = source[start];
    var index = start + 1;
    while (index < source.len) : (index += 1) {
        if (source[index] == '\n') return index;
        if (source[index] == '\\' and index + 1 < source.len) {
            index += 1;
            continue;
        }
        if (source[index] == quote) return index + 1;
    }
    return source.len;
}

fn isNumberStart(source: []const u8, index: usize) bool {
    if (!std.ascii.isDigit(source[index])) return false;
    if (index == 0) return true;
    const prev = source[index - 1];
    if (isIdentifierContinue(prev)) return false;
    if (prev == '-' and index >= 2 and isIdentifierContinue(source[index - 2])) return false;
    return true;
}

fn numberEnd(source: []const u8, start: usize) usize {
    var index = start;
    while (index < source.len and (std.ascii.isAlphanumeric(source[index]) or source[index] == '.' or source[index] == '_')) : (index += 1) {}
    return index;
}

fn isIdentifierStart(byte: u8) bool {
    return std.ascii.isAlphabetic(byte) or byte == '_' or byte == '$';
}

fn isOperatorChar(byte: u8, operators: []const u8) bool {
    return std.mem.findScalar(u8, operators, byte) != null;
}

fn operatorRunEnd(source: []const u8, start: usize, operators: []const u8) usize {
    var end = start;
    while (end < source.len and isOperatorChar(source[end], operators)) end += 1;
    return end;
}

fn dollarVarEnd(source: []const u8, start: usize) ?usize {
    return dollarVarEndWithin(source, start, source.len);
}

fn dollarVarEndWithin(source: []const u8, start: usize, limit: usize) ?usize {
    const next = start + 1;
    if (next >= limit) return null;
    const b = source[next];
    if (b == '{') {
        const close = std.mem.findScalarPos(u8, source, next + 1, '}') orelse return null;
        return if (close < limit) close + 1 else null;
    }
    if (std.ascii.isAlphabetic(b) or b == '_') {
        var end = next;
        while (end < limit and isIdentifierContinue(source[end])) end += 1;
        return end;
    }
    if (std.ascii.isDigit(b) or std.mem.findScalar(u8, "?#@*!$", b) != null) return next + 1;
    return null;
}

fn flagEnd(source: []const u8, start: usize, operators: []const u8) ?usize {
    if (start > 0) {
        const prev = source[start - 1];
        if (!std.ascii.isWhitespace(prev) and !isOperatorChar(prev, operators)) return null;
    }
    const next = start + 1;
    if (next >= source.len) return null;
    const b = source[next];
    if (!std.ascii.isAlphanumeric(b) and b != '-') return null;
    var end = next;
    while (end < source.len and (std.ascii.isAlphanumeric(source[end]) or source[end] == '-')) end += 1;
    return end;
}

fn isIdentifierContinue(byte: u8) bool {
    return isIdentifierStart(byte) or std.ascii.isDigit(byte);
}

fn identifierEnd(source: []const u8, start: usize) usize {
    var index = start + 1;
    while (index < source.len and isIdentifierContinue(source[index])) : (index += 1) {}
    return index;
}

fn inList(token: []const u8, options: []const []const u8, keyword_case: languages.KeywordCase) bool {
    for (options) |option| {
        const matches = switch (keyword_case) {
            .sensitive => std.mem.eql(u8, token, option),
            .ascii_insensitive => std.ascii.eqlIgnoreCase(token, option),
        };
        if (matches) return true;
    }
    return false;
}

fn inPackedList(token: []const u8, target_hash: u32, options: []const u8, keyword_case: languages.KeywordCase) bool {
    var offset: usize = 0;
    while (offset < options.len) {
        const hash = std.mem.readInt(u32, options[offset..][0..@sizeOf(u32)], .little);
        offset += @sizeOf(u32);
        const len = options[offset];
        offset += 1;
        const end = offset + len;
        const option = options[offset..end];
        if (hash == target_hash) {
            const matches = switch (keyword_case) {
                .sensitive => std.mem.eql(u8, token, option),
                .ascii_insensitive => std.ascii.eqlIgnoreCase(token, option),
            };
            if (matches) return true;
        }
        offset = end;
    }
    return false;
}

fn ansiSequenceEnd(text: []const u8, start: usize) usize {
    if (start + 2 > text.len or text[start] != 0x1b or text[start + 1] != '[') return start;
    var index = start + 2;
    while (index < text.len) : (index += 1) {
        if (text[index] >= '@' and text[index] <= '~') return index + 1;
    }
    return start;
}

fn stripAnsi(alloc: std.mem.Allocator, text: []const u8) ![]u8 {
    var plain: std.ArrayList(u8) = .empty;
    errdefer plain.deinit(alloc);
    var index: usize = 0;
    while (index < text.len) {
        if (text[index] == 0x1b) {
            const end = ansiSequenceEnd(text, index);
            if (end > index) {
                index = end;
                continue;
            }
        }
        try plain.append(alloc, text[index]);
        index += 1;
    }
    return plain.toOwnedSlice(alloc);
}

fn count(text: []const u8, needle: []const u8) usize {
    var result: usize = 0;
    var start: usize = 0;
    while (std.mem.indexOfPos(u8, text, start, needle)) |index| {
        result += 1;
        start = index + needle.len;
    }
    return result;
}
