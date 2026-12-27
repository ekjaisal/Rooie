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
const builtin = @import("builtin");

pub const TerminalSupport = enum {
    unsupported,
    supported,
    pub fn isSupported(self: TerminalSupport) bool {
        return self == .supported;
    }
};

pub const Capabilities = struct {
    process_control: bool,
    url_open: bool,
    native_url_open: bool,
    terminal: TerminalSupport,
};

pub const UrlOpenError = std.mem.Allocator.Error;

pub const UrlOpener = struct {
    context: ?*anyopaque = null,
    open_fn: *const fn (
        ?*anyopaque,
        std.mem.Allocator,
        []const u8,
    ) UrlOpenError!bool,
    pub fn open(
        self: UrlOpener,
        alloc: std.mem.Allocator,
        url: []const u8,
    ) UrlOpenError!bool {
        return self.open_fn(self.context, alloc, url);
    }
};

pub const unavailable_url_opener: UrlOpener = .{
    .open_fn = unavailableUrlOpen,
};

fn unavailableUrlOpen(
    _: ?*anyopaque,
    _: std.mem.Allocator,
    _: []const u8,
) UrlOpenError!bool {
    return false;
}

pub const TerminalTitle = struct {
    context: ?*anyopaque = null,
    set_fn: *const fn (?*anyopaque, []const u8) void,
    clear_fn: *const fn (?*anyopaque) void,
    pub fn set(self: TerminalTitle, label: []const u8) void {
        self.set_fn(self.context, label);
    }
    pub fn clear(self: TerminalTitle) void {
        self.clear_fn(self.context);
    }
};

pub const unavailable_terminal_title: TerminalTitle = .{
    .set_fn = ignoreTerminalTitleSet,
    .clear_fn = ignoreTerminalTitleClear,
};

fn ignoreTerminalTitleSet(_: ?*anyopaque, _: []const u8) void {}

fn ignoreTerminalTitleClear(_: ?*anyopaque) void {}

pub const SecretStoreLoadError = std.mem.Allocator.Error || error{
    StoredKeyInsecure,
    StoredKeyUnreadable,
};

pub const SecretStoreWriteError = std.mem.Allocator.Error || error{
    StoredKeyWriteFailed,
};

pub const SecretStorePresence = enum {
    present,
    missing,
    unavailable,
};

pub const SecretStore = struct {
    context: ?*anyopaque = null,
    backend_label: []const u8,
    is_disabled_fn: *const fn (?*anyopaque) bool,
    presence_fn: *const fn (?*anyopaque) SecretStorePresence = unavailableSecretStorePresence,
    load_fn: *const fn (
        ?*anyopaque,
        std.mem.Allocator,
    ) SecretStoreLoadError!?[]u8,
    store_fn: *const fn (
        ?*anyopaque,
        std.mem.Allocator,
        []const u8,
    ) SecretStoreWriteError!void,
    store_interactive_fn: *const fn (
        ?*anyopaque,
    ) SecretStoreWriteError!bool,
    pub fn isDisabled(self: SecretStore) bool {
        return self.is_disabled_fn(self.context);
    }
    pub fn presence(self: SecretStore) SecretStorePresence {
        return self.presence_fn(self.context);
    }
    pub fn load(
        self: SecretStore,
        alloc: std.mem.Allocator,
    ) SecretStoreLoadError!?[]u8 {
        return self.load_fn(self.context, alloc);
    }
    pub fn store(
        self: SecretStore,
        alloc: std.mem.Allocator,
        value: []const u8,
    ) SecretStoreWriteError!void {
        return self.store_fn(self.context, alloc, value);
    }
    pub fn storeInteractive(
        self: SecretStore,
    ) SecretStoreWriteError!bool {
        return self.store_interactive_fn(self.context);
    }
};

pub const unavailable_secret_store: SecretStore = .{
    .backend_label = "configured credential store",
    .is_disabled_fn = unavailableSecretStoreIsDisabled,
    .presence_fn = missingSecretStorePresence,
    .load_fn = unavailableSecretStoreLoad,
    .store_fn = unavailableSecretStoreWrite,
    .store_interactive_fn = unavailableSecretStoreInteractiveWrite,
};

fn unavailableSecretStoreIsDisabled(_: ?*anyopaque) bool {
    return false;
}

fn unavailableSecretStorePresence(_: ?*anyopaque) SecretStorePresence {
    return .unavailable;
}

fn missingSecretStorePresence(_: ?*anyopaque) SecretStorePresence {
    return .missing;
}

fn unavailableSecretStoreLoad(
    _: ?*anyopaque,
    _: std.mem.Allocator,
) SecretStoreLoadError!?[]u8 {
    return null;
}

fn unavailableSecretStoreWrite(
    _: ?*anyopaque,
    _: std.mem.Allocator,
    _: []const u8,
) SecretStoreWriteError!void {
    return error.StoredKeyWriteFailed;
}

fn unavailableSecretStoreInteractiveWrite(
    _: ?*anyopaque,
) SecretStoreWriteError!bool {
    return false;
}

pub const ClipboardError = error{CopyFailed};

pub const unavailable_clipboard = Clipboard{
    .copy_fn = copyUnavailable,
};

fn copyUnavailable(_: ?*anyopaque, _: []const u8) ClipboardError!bool {
    return false;
}

fn copy_file_unavailable(_: ?*anyopaque, _: std.mem.Allocator, _: []const u8) ClipboardError!bool {
    return false;
}

pub const Clipboard = struct {
    context: ?*anyopaque = null,
    copy_fn: *const fn (
        ?*anyopaque,
        []const u8,
    ) ClipboardError!bool,
    copy_file_fn: *const fn (
        ?*anyopaque,
        std.mem.Allocator,
        []const u8,
    ) ClipboardError!bool = copy_file_unavailable,
    pub fn copy(
        self: Clipboard,
        text: []const u8,
    ) ClipboardError!bool {
        return self.copy_fn(self.context, text);
    }
    pub fn copy_file(
        self: Clipboard,
        alloc: std.mem.Allocator,
        path: []const u8,
    ) ClipboardError!bool {
        return self.copy_file_fn(self.context, alloc, path);
    }
};

pub fn current() Capabilities {
    return nativeForOs(builtin.os.tag);
}

pub fn terminalSupportForOs(os_tag: std.Target.Os.Tag) TerminalSupport {
    return if (os_tag == .macos or os_tag == .linux)
        .supported
    else
        .unsupported;
}

pub fn nativeForOs(os_tag: std.Target.Os.Tag) Capabilities {
    return .{
        .process_control = os_tag == .macos or os_tag == .linux or os_tag == .windows,
        .url_open = os_tag == .macos or os_tag == .linux or os_tag == .windows,
        .native_url_open = os_tag == .macos or os_tag == .windows,
        .terminal = terminalSupportForOs(os_tag),
    };
}

pub fn operatingSystemText(alloc: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    if (comptime builtin.os.tag == .windows) {
        return alloc.dupe(u8, @tagName(builtin.os.tag));
    }
    const uts = std.posix.uname();
    const sysname = std.mem.sliceTo(&uts.sysname, 0);
    const release = std.mem.sliceTo(&uts.release, 0);
    if (release.len == 0) return alloc.dupe(u8, sysname);
    return std.fmt.allocPrint(alloc, "{s} {s}", .{ sysname, release });
}
