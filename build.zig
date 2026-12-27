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

const UpdateChannel = enum { stable, dev };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const update_channel = b.option(
        UpdateChannel,
        "update-channel",
        "Build update channel (stable or dev)",
    ) orelse .stable;
    const zon_content = @embedFile("build.zig.zon");
    const version_start = std.mem.indexOf(u8, zon_content, ".version = \"") orelse @panic("No version found");
    const version_val_start = version_start + 12;
    const version_end = std.mem.indexOfPos(u8, zon_content, version_val_start, "\"") orelse @panic("Malformed version");
    const version = zon_content[version_val_start..version_end];
    const git_commit = readGitCommit(b);
    var it = std.mem.splitScalar(u8, version, '.');
    const major = it.next() orelse "0";
    const minor = it.next() orelse "0";
    const patch = it.next() orelse "0";
    const rc_content = b.fmt(
        \\#pragma code_page(65001)
        \\1 VERSIONINFO
        \\FILEVERSION {s},{s},{s},0
        \\PRODUCTVERSION {s},{s},{s},0
        \\FILEFLAGSMASK 0x3fL
        \\FILEFLAGS 0x0L
        \\FILEOS 0x40004L
        \\FILETYPE 0x1L
        \\FILESUBTYPE 0x0L
        \\BEGIN
        \\    BLOCK "StringFileInfo"
        \\    BEGIN
        \\        BLOCK "080904b0"
        \\        BEGIN
        \\            VALUE "FileDescription", "Rooie"
        \\            VALUE "FileVersion", "{s}"
        \\            VALUE "ProductName", "Rooie"
        \\            VALUE "ProductVersion", "{s}"
        \\            VALUE "LegalCopyright", "© 2026 Jaisal E. K."
        \\            VALUE "Language", "English (United Kingdom)"
        \\            VALUE "OriginalFilename", "rooie.exe"
        \\            VALUE "Website", "https://rooie.jaisal.in"
        \\            VALUE "Comments", "An Adorable Agent Harness"
        \\        END
        \\    END
        \\    BLOCK "VarFileInfo"
        \\    BEGIN
        \\        VALUE "Translation", 0x809, 1200
        \\    END
        \\END
        \\
    , .{ major, minor, patch, major, minor, patch, version, version });
    const write_files = b.addWriteFiles();
    const version_rc = write_files.add("version.rc", rc_content);
    const options = b.addOptions();
    options.addOption([]const u8, "git_commit", git_commit);
    options.addOption([]const u8, "version", version);
    options.addOption([]const u8, "update_channel", @tagName(update_channel));
    const build_options = options.createModule();
    const exe = b.addExecutable(.{
        .name = "rooie",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .stack_check = false,
            .stack_protector = false,
            .omit_frame_pointer = optimize == .ReleaseFast or optimize == .ReleaseSmall,
            .unwind_tables = if (optimize == .Debug) .sync else .none,
            .error_tracing = optimize == .Debug,
            .strip = optimize != .Debug,
        }),
    });
    exe.root_module.addImport("build_options", build_options);
    if (target.result.os.tag == .windows) {
        exe.root_module.linkSystemLibrary("winmm", .{});
        exe.root_module.linkSystemLibrary("shell32", .{});
        exe.root_module.addWin32ResourceFile(.{ .file = b.path("assets/rooie.rc") });
        exe.root_module.addWin32ResourceFile(.{ .file = version_rc });
    }
    b.installArtifact(exe);
    const run_step = b.step("run", "Run Rooie");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    run_step.dependOn(&run_cmd.step);
    const test_step = b.step("test", "Run tests");
    const exe_tests = b.addTest(.{ .root_module = exe.root_module });
    const run_exe_tests = b.addRunArtifact(exe_tests);
    run_exe_tests.step.dependOn(b.getInstallStep());
    run_exe_tests.setEnvironmentVariable(
        "ROOIE_TEST_PRODUCT_EXE",
        b.getInstallPath(.bin, "rooie"),
    );
    run_exe_tests.setEnvironmentVariable("ROOIE_TEST_SOURCE_ROOT", b.pathFromRoot("src"));
    test_step.dependOn(&run_exe_tests.step);
    const release_step = b.step("release", "Build ReleaseSafe binaries for supported targets");
    const release_targets = [_]struct {
        query: std.Target.Query,
        dir: []const u8,
    }{
        .{ .query = .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu }, .dir = "linux-x64" },
        .{ .query = .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .gnu }, .dir = "linux-arm64" },
        .{ .query = .{ .cpu_arch = .x86_64, .os_tag = .macos }, .dir = "macos-x64" },
        .{ .query = .{ .cpu_arch = .aarch64, .os_tag = .macos }, .dir = "macos-arm64" },
        .{ .query = .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu }, .dir = "windows-x64" },
    };
    for (release_targets) |entry| {
        const resolved = b.resolveTargetQuery(entry.query);
        const rel = b.addExecutable(.{
            .name = "rooie",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/main.zig"),
                .target = resolved,
                .optimize = .ReleaseSafe,
                .link_libc = true,
                .stack_check = false,
                .stack_protector = false,
                .omit_frame_pointer = true,
                .unwind_tables = .none,
                .error_tracing = false,
                .strip = true,
            }),
        });
        rel.root_module.addImport("build_options", build_options);
        if (resolved.result.os.tag == .windows) {
            rel.root_module.linkSystemLibrary("winmm", .{});
            rel.root_module.linkSystemLibrary("shell32", .{});
            rel.root_module.addWin32ResourceFile(.{ .file = b.path("assets/rooie.rc") });
            rel.root_module.addWin32ResourceFile(.{ .file = version_rc });
        }
        const install_rel = b.addInstallArtifact(rel, .{
            .dest_dir = .{ .override = .{ .custom = entry.dir } },
        });
        release_step.dependOn(&install_rel.step);
    }
}

fn readGitCommit(b: *std.Build) []const u8 {
    var code: u8 = 0;
    const out = b.runAllowFail(
        &.{ "git", "rev-parse", "--short=12", "HEAD" },
        &code,
        .ignore,
    ) catch return "unknown";
    if (code != 0) return "unknown";
    const trimmed = std.mem.trim(u8, out, " \t\r\n");
    return b.allocator.dupe(u8, trimmed) catch "unknown";
}
