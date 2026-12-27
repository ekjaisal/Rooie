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
const contracts = @import("contracts.zig");
const command_environment = @import("../execution/command_environment.zig");
const io_mod = @import("../shared/io.zig");

const Allocator = std.mem.Allocator;

pub const ResolveError = error{
    MissingLoginShell,
    RelativeShellPath,
    UnsupportedShell,
};

pub const Profile = command_environment.Profile;
pub const Environment = command_environment.Environment;

pub const ShellKind = enum { bash, zsh, powershell, cmd };

pub fn shellKind(path: []const u8) ?ShellKind {
    const basename = std.fs.path.basename(path);
    if (std.mem.eql(u8, basename, "bash")) return .bash;
    if (std.mem.eql(u8, basename, "zsh")) return .zsh;
    if (comptime builtin.os.tag == .windows) {
        if (std.ascii.eqlIgnoreCase(basename, "powershell.exe") or
            std.ascii.eqlIgnoreCase(basename, "powershell") or
            std.ascii.eqlIgnoreCase(basename, "pwsh.exe") or
            std.ascii.eqlIgnoreCase(basename, "pwsh")) return .powershell;
        if (std.ascii.eqlIgnoreCase(basename, "cmd.exe") or
            std.ascii.eqlIgnoreCase(basename, "cmd")) return .cmd;
    }
    return null;
}

fn fallbackLoginShell() []const u8 {
    return if (builtin.os.tag == .macos) "/bin/zsh" else "/bin/bash";
}

fn supportedLoginShell(configured_login_shell: ?[]const u8) ResolveError![]const u8 {
    const path = configured_login_shell orelse return error.MissingLoginShell;
    if (!std.fs.path.isAbsolute(path)) return error.RelativeShellPath;
    if (shellKind(path) != null) return path;
    if (comptime builtin.os.tag == .windows) return error.UnsupportedShell;
    return fallbackLoginShell();
}

pub const Invocation = struct {
    path: []const u8,
    kind: ShellKind = .bash,
    values: [12][]const u8 = @splat(""),
    len: usize = 0,
    pub fn argv(self: *const Invocation) []const []const u8 {
        return self.values[0..self.len];
    }
    fn append(self: *Invocation, value: []const u8) void {
        self.values[self.len] = value;
        self.len += 1;
    }
    pub fn setCommand(self: *Invocation, command: []const u8) void {
        switch (self.kind) {
            .bash, .zsh => self.append("-c"),
            .powershell => self.append("-Command"),
            .cmd => self.append("/c"),
        }
        self.append(command);
    }
};

pub fn resolve(
    configured_login_shell: ?[]const u8,
    shell: contracts.ShellSpec,
) ResolveError!Invocation {
    const Selection = struct {
        path: []const u8,
        clean_start: bool,
    };
    const selection: Selection = switch (shell) {
        .user_login => .{
            .path = try supportedLoginShell(configured_login_shell),
            .clean_start = false,
        },
        .executable => |value| .{
            .path = value.path,
            .clean_start = value.clean_start,
        },
    };
    if (!std.fs.path.isAbsolute(selection.path)) {
        return error.RelativeShellPath;
    }
    const kind = shellKind(selection.path) orelse return error.UnsupportedShell;
    var result = Invocation{ .path = selection.path, .kind = kind };
    result.append(selection.path);
    switch (kind) {
        .bash => {
            if (selection.clean_start) {
                result.append("--noprofile");
                result.append("--norc");
            } else {
                result.append("--login");
            }
            result.append("-i");
        },
        .zsh => {
            if (selection.clean_start) {
                result.append("-f");
            } else {
                result.append("-l");
            }
            result.append("-i");
        },
        .powershell => {
            result.append("-NoLogo");
            if (selection.clean_start) result.append("-NoProfile");
            result.append("-NonInteractive");
        },
        .cmd => {
            if (selection.clean_start) result.append("/d");
            result.append("/q");
        },
    }
    return result;
}

pub fn configuredLoginShellInto(buffer: []u8) ?[]const u8 {
    if (comptime builtin.os.tag == .windows) return windowsLoginShellInto(buffer);
    if (comptime !builtin.link_libc) {
        return null;
    }
    var entry: std.c.passwd = undefined;
    var scratch: [4096]u8 = undefined;
    var found: ?*std.c.passwd = null;
    if (std.c.getpwuid_r(
        std.c.getuid(),
        &entry,
        &scratch,
        scratch.len,
        &found,
    ) != 0) return null;
    const record = found orelse return null;
    const shell_ptr = record.shell orelse return null;
    const shell = std.mem.span(shell_ptr);
    return copyPathInto(buffer, shell);
}

fn copyPathInto(buffer: []u8, value: []const u8) ?[]const u8 {
    if (value.len == 0 or value.len > buffer.len) return null;
    @memcpy(buffer[0..value.len], value);
    return buffer[0..value.len];
}

fn windowsLoginShellInto(buffer: []u8) ?[]const u8 {
    if (io_mod.getenv("ROOIE_SHELL")) |value| {
        if (std.fs.path.isAbsolute(value) and shellKind(value) != null) {
            return copyPathInto(buffer, value);
        }
    }
    if (io_mod.getenv("SystemRoot") orelse io_mod.getenv("WINDIR")) |root| {
        if (root.len > 0 and std.fs.path.isAbsolute(root)) {
            var candidate_buffer: [4096]u8 = undefined;
            if (std.fmt.bufPrint(
                &candidate_buffer,
                "{s}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe",
                .{std.mem.trimEnd(u8, root, "/\\")},
            )) |candidate| {
                if (std.Io.Dir.cwd().statFile(io_mod.getIo(), candidate, .{ .follow_symlinks = true })) |_| {
                    return copyPathInto(buffer, candidate);
                } else |_| {}
            } else |_| {}
        }
    }
    if (io_mod.getenv("ComSpec")) |comspec| {
        if (std.fs.path.isAbsolute(comspec) and shellKind(comspec) != null) {
            return copyPathInto(buffer, comspec);
        }
    }
    return copyPathInto(buffer, "C:\\Windows\\System32\\cmd.exe");
}

pub fn environment(
    alloc: Allocator,
    configured_login_shell: ?[]const u8,
    profile: ?Profile,
) (ResolveError || Allocator.Error)!Environment {
    const selected = profile orelse .user;
    const path = try supportedLoginShell(configured_login_shell);
    _ = try resolve(null, switch (selected) {
        .clean => .{ .executable = .{ .path = path, .clean_start = true } },
        .user => .{ .executable = .{ .path = path } },
    });
    return switch (selected) {
        .clean => .{ .clean = try alloc.dupe(u8, path) },
        .user => .{ .user = try alloc.dupe(u8, path) },
    };
}

pub fn environmentForShellSpec(
    alloc: Allocator,
    configured_login_shell: ?[]const u8,
    shell: contracts.ShellSpec,
) (ResolveError || Allocator.Error)!Environment {
    const invocation = try resolve(configured_login_shell, shell);
    return switch (shell) {
        .user_login => .{ .user = try alloc.dupe(u8, invocation.path) },
        .executable => |value| if (value.clean_start)
            .{ .clean = try alloc.dupe(u8, invocation.path) }
        else
            .{ .user = try alloc.dupe(u8, invocation.path) },
    };
}

pub fn profileShell(
    alloc: Allocator,
    configured_login_shell: ?[]const u8,
    profile: Profile,
) (ResolveError || Allocator.Error)!contracts.ShellSpec {
    return switch (profile) {
        .clean => blk: {
            const path = try supportedLoginShell(configured_login_shell);
            _ = try resolve(null, .{ .executable = .{ .path = path, .clean_start = true } });
            break :blk .{ .executable = .{
                .path = try alloc.dupe(u8, path),
                .clean_start = true,
            } };
        },
        .user => blk: {
            const configured = configured_login_shell orelse
                break :blk .user_login;
            const path = try supportedLoginShell(configured);
            if (std.mem.eql(u8, path, configured)) break :blk .user_login;
            break :blk .{ .executable = .{
                .path = try alloc.dupe(u8, path),
            } };
        },
    };
}

const captured_zsh_user_prelude = "\\builtin trap - TERM; ";

pub fn capturedInvocation(
    alloc: Allocator,
    environment_value: Environment,
    command: []const u8,
) (ResolveError || Allocator.Error)!Invocation {
    switch (environment_value) {
        .legacy, .workspace_clean => return error.UnsupportedShell,
        .clean => |path| {
            var invocation = try resolve(null, .{ .executable = .{
                .path = path,
                .clean_start = true,
            } });
            if (invocation.kind == .bash or invocation.kind == .zsh) removeInteractiveFlag(&invocation);
            invocation.setCommand(command);
            return invocation;
        },
        .user => |path| {
            var invocation = try resolve(path, .user_login);
            const kind = shellKind(path) orelse return error.UnsupportedShell;
            if (kind == .bash) {
                removeInteractiveFlag(&invocation);
                invocation.append("-O");
                invocation.append("expand_aliases");
            }
            const effective_command = if (kind == .zsh)
                try std.mem.concat(alloc, u8, &.{ captured_zsh_user_prelude, command })
            else
                command;
            invocation.setCommand(effective_command);
            return invocation;
        },
    }
}

pub const snapshot_replay_failure_prefix = "rooie-shell-snapshot-replay-failed:";

pub fn snapshotInvocation(
    alloc: Allocator,
    shell_path: []const u8,
    failure_marker: []const u8,
) (ResolveError || Allocator.Error)!Invocation {
    const kind = shellKind(shell_path) orelse return error.UnsupportedShell;
    var invocation = Invocation{ .path = shell_path, .kind = kind };
    invocation.append(shell_path);
    switch (kind) {
        .zsh => invocation.append("-f"),
        .bash => {
            invocation.append("--noprofile");
            invocation.append("--norc");
            invocation.append("-O");
            invocation.append("expand_aliases");
        },
        .powershell, .cmd => return error.UnsupportedShell,
    }
    var bootstrap: std.ArrayList(u8) = .empty;
    errdefer bootstrap.deinit(alloc);
    try bootstrap.appendSlice(
        alloc,
        "\\builtin source /dev/fd/0; __rooie_snapshot_status=$?; " ++
            "if [[ -z ${__rooie_snapshot_restored-} ]]; then \\builtin printf '%s' ",
    );
    try appendShellWord(&bootstrap, alloc, failure_marker);
    try bootstrap.appendSlice(
        alloc,
        " >&2; \\builtin exit 125; fi; " ++
            "case $__rooie_snapshot_status in 129|130|137|143) " ++
            "\\builtin kill -$((__rooie_snapshot_status - 128)) $$;; esac; " ++
            "\\builtin exit $__rooie_snapshot_status",
    );
    invocation.setCommand(try bootstrap.toOwnedSlice(alloc));
    return invocation;
}

pub fn snapshotScript(
    alloc: Allocator,
    replay: []const u8,
    command: []const u8,
) Allocator.Error![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(alloc);
    try output.appendSlice(alloc, replay);
    if (replay.len != 0 and replay[replay.len - 1] != '\n') try output.append(alloc, '\n');
    try output.appendSlice(alloc, "__rooie_snapshot_restored=1\n\\builtin eval -- ");
    try appendShellWord(&output, alloc, command);
    try output.appendSlice(alloc, " </dev/null\n");
    return output.toOwnedSlice(alloc);
}

pub const snapshot_marker_prefix = "ROOIESNAP:";

const zsh_capture_script =
    \\{
    \\\builtin zmodload zsh/parameter 2>/dev/null
    \\\builtin printf 'ROOIESNAP:@NONCE@:ENV\0'
    \\/usr/bin/env -0
    \\\builtin printf 'ROOIESNAP:@NONCE@:NAMES\0'
    \\\builtin printf '%s\0' ${(k)aliases} ${(k)galiases} ${(k)saliases} ${(k)functions}
    \\\builtin printf 'ROOIESNAP:@NONCE@:REPLAY\0'
    \\\builtin typeset -p fpath
    \\for __rooie_snapshot_name in ${(ko)functions}; do
    \\  case $__rooie_snapshot_name in (_*|prompt_*|__rooie_snapshot_*) continue;; esac
    \\  \builtin functions -- $__rooie_snapshot_name
    \\done
    \\\builtin alias -L
    \\\builtin alias -sL
    \\for __rooie_snapshot_name in extendedglob globdots nullglob nomatch kshglob shglob globstarshort bareglobqual caseglob numericglobsort rcexpandparam shwordsplit ksharrays magicequalsubst equals braceccl rcquotes shortloops cshnullglob globsubst; do
    \\  if [[ -o $__rooie_snapshot_name ]]; then
    \\    \builtin print -r -- "\\builtin setopt $__rooie_snapshot_name"
    \\  else
    \\    \builtin print -r -- "\\builtin unsetopt $__rooie_snapshot_name"
    \\  fi
    \\done
    \\\builtin printf '\0ROOIESNAP:@NONCE@:END\0'
    \\} 2>/dev/null
;

const bash_capture_script =
    \\{
    \\\builtin printf 'ROOIESNAP:@NONCE@:ENV\0'
    \\/usr/bin/env -0
    \\\builtin printf 'ROOIESNAP:@NONCE@:NAMES\0'
    \\\builtin printf '%s\0' $(\builtin compgen -a) $(\builtin compgen -A function)
    \\\builtin printf 'ROOIESNAP:@NONCE@:REPLAY\0'
    \\for __rooie_snapshot_name in $(\builtin compgen -A function); do
    \\  case $__rooie_snapshot_name in _*|__rooie_snapshot_*) continue;; esac
    \\  \builtin declare -f -- "$__rooie_snapshot_name"
    \\done
    \\\builtin alias -p
    \\for __rooie_snapshot_name in extglob nullglob dotglob globstar nocaseglob failglob nocasematch globasciiranges; do
    \\  \builtin shopt -p "$__rooie_snapshot_name" 2>/dev/null
    \\done
    \\\builtin printf '\0ROOIESNAP:@NONCE@:END\0'
    \\} 2>/dev/null
;

pub fn snapshotCaptureScript(
    alloc: Allocator,
    kind: ShellKind,
    nonce: []const u8,
) (Allocator.Error || ResolveError)![]u8 {
    for (nonce) |byte| std.debug.assert(std.ascii.isHex(byte));
    const template = switch (kind) {
        .zsh => zsh_capture_script,
        .bash => bash_capture_script,
        .powershell, .cmd => return error.UnsupportedShell,
    };
    return std.mem.replaceOwned(u8, alloc, template, "@NONCE@", nonce);
}

pub fn formatInvocationCommand(
    alloc: Allocator,
    invocation: *const Invocation,
) Allocator.Error![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(alloc);
    for (invocation.argv(), 0..) |word, index| {
        if (index != 0) try output.append(alloc, ' ');
        try appendShellWord(&output, alloc, word);
    }
    return output.toOwnedSlice(alloc);
}

fn removeInteractiveFlag(invocation: *Invocation) void {
    std.debug.assert(invocation.len > 0);
    std.debug.assert(std.mem.eql(u8, invocation.values[invocation.len - 1], "-i"));
    invocation.len -= 1;
}

pub fn buildBootstrap(
    alloc: Allocator,
    executable: []const u8,
    control_path: []const u8,
    nonce: []const u8,
    command_path: ?[]const u8,
) Allocator.Error![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(alloc);
    try output.appendSlice(alloc, "set +x; ");
    if (command_path) |path| {
        try output.appendSlice(alloc, "rooie_terminal_command=$(< ");
        try appendShellWord(&output, alloc, path);
        try output.appendSlice(alloc, ") || exit 125; ");
    }
    try appendMarker(&output, alloc, executable, control_path, nonce, "shell-ready");
    if (command_path) |_| {
        try output.appendSlice(alloc, " || exit 125; ");
        try appendMarker(
            &output,
            alloc,
            executable,
            control_path,
            nonce,
            "command-started",
        );
        try output.appendSlice(
            alloc,
            " || exit 125; builtin eval -- \"$rooie_terminal_command\"; " ++
                "rooie_terminal_status=$?; exit \"$rooie_terminal_status\"\n",
        );
    } else {
        try output.appendSlice(alloc, " || exit 125\n");
    }
    return output.toOwnedSlice(alloc);
}

pub fn buildSourceCommand(
    alloc: Allocator,
    bootstrap_path: []const u8,
) Allocator.Error![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(alloc);
    try output.appendSlice(alloc, ". ");
    try appendShellWord(&output, alloc, bootstrap_path);
    try output.append(alloc, '\n');
    return output.toOwnedSlice(alloc);
}

fn appendMarker(
    output: *std.ArrayList(u8),
    alloc: Allocator,
    executable: []const u8,
    control_path: []const u8,
    nonce: []const u8,
    event: []const u8,
) Allocator.Error!void {
    try appendShellWord(output, alloc, executable);
    inline for (.{
        "--rooie-internal-terminal-control",
        control_path,
        nonce,
        event,
    }) |word| {
        try output.append(alloc, ' ');
        try appendShellWord(output, alloc, word);
    }
}

fn appendShellWord(
    output: *std.ArrayList(u8),
    alloc: Allocator,
    word: []const u8,
) Allocator.Error!void {
    try output.append(alloc, '\'');
    for (word) |byte| {
        if (byte == '\'') {
            try output.appendSlice(alloc, "'\"'\"'");
        } else {
            try output.append(alloc, byte);
        }
    }
    try output.append(alloc, '\'');
}

fn checkBootstrapAllocationFailures(alloc: Allocator) !void {
    const bootstrap = try buildBootstrap(
        alloc,
        "/tmp/rooie",
        "/tmp/control",
        "nonce",
        "/tmp/command",
    );
    defer alloc.free(bootstrap);
    const source = try buildSourceCommand(alloc, "/tmp/bootstrap");
    defer alloc.free(source);
}
