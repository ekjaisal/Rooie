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
const tool_mcp_runtime = @import("../tooling/tool_mcp_runtime.zig");
const access_policy = @import("access_policy.zig");
const mcp_contract = @import("mcp_contract.zig");
const Allocator = std.mem.Allocator;

pub const EffectAccess = struct {
    alloc: Allocator,
    runtime_generation: u64,
    access: tool_mcp_runtime.Access,
    target: access_policy.Target,
    pub fn authorize(self: EffectAccess) !void {
        var live = try authorizeLiveAccess(self.alloc, self.access, self.runtime_generation, self.target);
        defer if (live) |*view| view.deinit(self.alloc);
    }
    pub fn permitsSharedEffects(self: EffectAccess) bool {
        return switch (self.access) {
            .unrestricted => true,
            .disabled, .scoped => false,
        };
    }
};

pub const SendGuard = struct {
    authority: EffectAccess,
    cancel_flag: *const std.atomic.Value(bool),
    live_view: ?tool_mcp_runtime.ResolvedLiveView = null,
    pub fn transport(self: *SendGuard) mcp_contract.TransportPrecommit {
        return .{ .context = self, .acquire_callback = acquire, .release_callback = releaseCallback };
    }
    fn acquire(raw: *anyopaque) !void {
        const self: *SendGuard = @ptrCast(@alignCast(raw));
        errdefer self.release();
        if (self.cancel_flag.load(.acquire)) return error.Cancelled;
        self.live_view = try authorizeLiveAccess(self.authority.alloc, self.authority.access, self.authority.runtime_generation, self.authority.target);
    }
    fn releaseCallback(raw: *anyopaque) void {
        const self: *SendGuard = @ptrCast(@alignCast(raw));
        self.release();
    }
    fn release(self: *SendGuard) void {
        if (self.live_view) |*view| view.deinit(self.authority.alloc);
        self.live_view = null;
    }
};

pub const Guard = struct {
    alloc: Allocator,
    access: tool_mcp_runtime.Access,
    runtime_generation: u64,
    live_view: ?tool_mcp_runtime.ResolvedLiveView = null,
    pub fn init(
        alloc: Allocator,
        access: tool_mcp_runtime.Access,
        runtime_generation: u64,
    ) !Guard {
        var guard = Guard{
            .alloc = alloc,
            .access = access,
            .runtime_generation = runtime_generation,
        };
        errdefer guard.deinit();
        try guard.refresh();
        return guard;
    }
    pub fn deinit(self: *Guard) void {
        if (self.live_view) |*view| view.deinit(self.alloc);
        self.live_view = null;
    }
    pub fn refresh(self: *Guard) !void {
        self.deinit();
        self.live_view = try resolveLiveAuthority(
            self.alloc,
            self.access,
            self.runtime_generation,
        );
    }
    pub fn authorize(self: *const Guard, target: access_policy.Target) !void {
        switch (self.access) {
            .unrestricted => return,
            .disabled => return error.McpAccessDenied,
            .scoped => |scope| {
                const live = self.live_view orelse return error.McpAuthorityChanged;
                if (access_policy.authorize(scope.captured.*, live.view, target) != .allow) {
                    return error.McpAuthorityChanged;
                }
            },
        }
    }
    pub fn refreshAndAuthorize(
        self: *Guard,
        target: access_policy.Target,
    ) !void {
        try self.refresh();
        try self.authorize(target);
    }
    pub fn allows(self: *const Guard, target: access_policy.Target) bool {
        self.authorize(target) catch return false;
        return true;
    }
};

pub fn authorizeLiveAccess(
    alloc: Allocator,
    access: tool_mcp_runtime.Access,
    runtime_generation: u64,
    target: access_policy.Target,
) !?tool_mcp_runtime.ResolvedLiveView {
    var live = try resolveLiveAuthority(alloc, access, runtime_generation);
    errdefer if (live) |*view| view.deinit(alloc);
    switch (access) {
        .unrestricted => {},
        .disabled => unreachable,
        .scoped => |scope| {
            if (access_policy.authorize(scope.captured.*, live.?.view, target) != .allow) {
                return error.McpAuthorityChanged;
            }
        },
    }
    return live;
}

pub fn resolveLiveAuthority(
    alloc: Allocator,
    access: tool_mcp_runtime.Access,
    runtime_generation: u64,
) !?tool_mcp_runtime.ResolvedLiveView {
    return switch (access) {
        .unrestricted => null,
        .disabled => error.McpAccessDenied,
        .scoped => |scope| scoped: {
            if (scope.admission_authority_generation == 0 or
                scope.captured.runtime_generation != runtime_generation)
            {
                return error.McpAuthorityChanged;
            }
            var live = try scope.live.resolve(alloc);
            errdefer live.deinit(alloc);
            if (live.authority_generation == 0 or
                live.authority_generation != scope.admission_authority_generation)
            {
                return error.McpAuthorityChanged;
            }
            if (scope.action_authority_generation != 0 and
                (live.action_authority_generation == 0 or
                    live.action_authority_generation != scope.action_authority_generation))
            {
                return error.McpAuthorityChanged;
            }
            break :scoped live;
        },
    };
}
