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

fn mappedToken(token: []const u8) ?[]const u8 {
    const known = [_]struct { lower: []const u8, display: []const u8 }{
        .{ .lower = "deepseek", .display = "DeepSeek" },
        .{ .lower = "openai", .display = "OpenAI" },
        .{ .lower = "gpt", .display = "GPT" },
        .{ .lower = "glm", .display = "GLM" },
        .{ .lower = "qwen", .display = "Qwen" },
        .{ .lower = "llama", .display = "Llama" },
        .{ .lower = "claude", .display = "Claude" },
        .{ .lower = "gemini", .display = "Gemini" },
        .{ .lower = "mistral", .display = "Mistral" },
        .{ .lower = "grok", .display = "Grok" },
        .{ .lower = "kimi", .display = "Kimi" },
        .{ .lower = "minimax", .display = "MiniMax" },
        .{ .lower = "gemma", .display = "Gemma" },
        .{ .lower = "phi", .display = "Phi" },
        .{ .lower = "sonnet", .display = "Sonnet" },
        .{ .lower = "opus", .display = "Opus" },
        .{ .lower = "haiku", .display = "Haiku" },
        .{ .lower = "reasoning", .display = "Reasoning" },
        .{ .lower = "thinking", .display = "Thinking" },
        .{ .lower = "instruct", .display = "Instruct" },
        .{ .lower = "coder", .display = "Coder" },
        .{ .lower = "vision", .display = "Vision" },
        .{ .lower = "flash", .display = "Flash" },
        .{ .lower = "mini", .display = "Mini" },
        .{ .lower = "large", .display = "Large" },
        .{ .lower = "small", .display = "Small" },
        .{ .lower = "medium", .display = "Medium" },
        .{ .lower = "text", .display = "Text" },
        .{ .lower = "pro", .display = "Pro" },
        .{ .lower = "free", .display = "Free" },
        .{ .lower = "preview", .display = "Preview" },
        .{ .lower = "latest", .display = "Latest" },
        .{ .lower = "turbo", .display = "Turbo" },
        .{ .lower = "max", .display = "Max" },
        .{ .lower = "fast", .display = "Fast" },
        .{ .lower = "light", .display = "Light" },
        .{ .lower = "nano", .display = "Nano" },
        .{ .lower = "chat", .display = "Chat" },
        .{ .lower = "base", .display = "Base" },
    };
    for (known) |entry| {
        if (std.ascii.eqlIgnoreCase(token, entry.lower)) return entry.display;
    }
    return null;
}

fn modelBase(model_id: []const u8) []const u8 {
    var start: usize = 0;
    for (model_id, 0..) |byte, index| {
        if (byte == '/') start = index + 1;
    }
    return model_id[start..];
}

fn isSeparator(byte: u8) bool {
    return byte == '-' or byte == '_' or byte == ':' or byte == ' ' or byte == '\t';
}

pub fn displayNameInto(model_id: []const u8, out: []u8) []const u8 {
    const base = modelBase(model_id);
    if (base.len == 0) return model_id;
    var written: usize = 0;
    var index: usize = 0;
    var had_token = false;
    while (index < base.len) {
        while (index < base.len and isSeparator(base[index])) index += 1;
        if (index >= base.len) break;
        const start = index;
        while (index < base.len and !isSeparator(base[index])) index += 1;
        const token = base[start..index];
        if (had_token) {
            if (written >= out.len) return base;
            out[written] = ' ';
            written += 1;
        }
        had_token = true;
        if (mappedToken(token)) |display| {
            if (written + display.len > out.len) return base;
            @memcpy(out[written .. written + display.len], display);
            written += display.len;
            continue;
        }
        if (written + token.len > out.len) return base;
        @memcpy(out[written .. written + token.len], token);
        if (token.len > 0 and std.ascii.isLower(token[0])) {
            out[written] = std.ascii.toUpper(token[0]);
        }
        written += token.len;
    }
    if (written == 0) return base;
    return out[0..written];
}

pub fn displayNameAlloc(alloc: Allocator, model_id: []const u8) Allocator.Error![]u8 {
    const base = modelBase(model_id);
    const buffer = try alloc.alloc(u8, @max(model_id.len, base.len) + 1);
    defer alloc.free(buffer);
    const formatted = displayNameInto(model_id, buffer);
    return try alloc.dupe(u8, formatted);
}
