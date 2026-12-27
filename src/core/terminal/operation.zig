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
const contracts = @import("contracts.zig");
const io_mod = @import("../shared/io.zig");

const Allocator = std.mem.Allocator;

pub const AuthorityPreparation = struct {
    profile_user: []const u8,
    durable_session_id: []const u8,
    workspace_root: []const u8,
    cwd: []const u8,
    transport_role: contracts.TransportRole,
    backend: contracts.Backend,
    actor: contracts.ActorRole,
    controls: contracts.AllowedControls,
    lifetime: contracts.TerminalLifetime,
};

pub const PreparedAuthority = struct {
    alloc: Allocator,
    persistence: contracts.StartPersistence,
    pub fn view(self: *const PreparedAuthority) contracts.StartPersistence {
        return self.persistence;
    }
    pub fn deinit(self: *PreparedAuthority) void {
        std.crypto.secureZero(
            u8,
            @volatileCast(self.persistence.proof.bytes[0..]),
        );
        free_principal(self.alloc, self.persistence.grant.principal);
        self.* = undefined;
    }
};

pub const OwnedAuthorityClaim = struct {
    alloc: Allocator,
    value: contracts.AuthorityClaim,
    controls: contracts.AllowedControls,
    pub fn view(self: *const OwnedAuthorityClaim) contracts.AuthorityClaim {
        return self.value;
    }
    pub fn deinit(self: *OwnedAuthorityClaim) void {
        const principal = self.value.principal;
        std.crypto.secureZero(u8, @volatileCast(self.value.proof.bytes[0..]));
        free_principal(self.alloc, principal);
        self.* = undefined;
    }
};

pub const OwnedOwnerCatalogClaim = struct {
    alloc: Allocator,
    value: contracts.OwnerCatalogAuthorityClaim,
    pub fn view(self: *const OwnedOwnerCatalogClaim) contracts.OwnerCatalogAuthorityClaim {
        return self.value;
    }
    pub fn deinit(self: *OwnedOwnerCatalogClaim) void {
        std.crypto.secureZero(
            u8,
            @volatileCast(self.value.proof.bytes[0..]),
        );
        free_owner_catalog_principal(self.alloc, self.value.principal);
        self.* = undefined;
    }
};

pub fn prepareStartPersistence(
    alloc: Allocator,
    input: AuthorityPreparation,
) !PreparedAuthority {
    var proof = contracts.HolderProof{ .bytes = undefined };
    defer std.crypto.secureZero(u8, @volatileCast(proof.bytes[0..]));
    while (true) {
        try std.Io.randomSecure(io_mod.getIo(), &proof.bytes);
        proof.validate() catch continue;
        break;
    }
    return construct_start_persistence(alloc, input, proof);
}

fn construct_start_persistence(
    alloc: Allocator,
    input: AuthorityPreparation,
    proof: contracts.HolderProof,
) !PreparedAuthority {
    if (!std.fs.path.isAbsolute(input.workspace_root) or
        !std.fs.path.isAbsolute(input.cwd))
    {
        return error.InvalidPrincipal;
    }
    const borrowed = contracts.StartPersistence{
        .grant = .{
            .principal = .{
                .profile_user = input.profile_user,
                .durable_session_id = input.durable_session_id,
                .workspace_root = input.workspace_root,
                .cwd = input.cwd,
                .transport_role = input.transport_role,
                .backend = input.backend,
                .lifetime = input.lifetime,
            },
            .actor = input.actor,
            .controls = input.controls,
            .generation = try contracts.AuthorityGeneration.init(1),
        },
        .proof = proof,
    };
    try borrowed.validate(.{
        .cwd = input.cwd,
        .backend = input.backend,
    });
    const principal = try dupe_principal(alloc, borrowed.grant.principal);
    errdefer free_principal(alloc, principal);
    return .{
        .alloc = alloc,
        .persistence = .{
            .grant = .{
                .principal = principal,
                .actor = borrowed.grant.actor,
                .controls = borrowed.grant.controls,
                .generation = borrowed.grant.generation,
            },
            .proof = borrowed.proof,
        },
    };
}

inline fn failOwnedAuthorityClaim(err: anytype) @TypeOf(err)!OwnedAuthorityClaim {
    return @errorCast(failOwnedAuthorityClaimDynamic(err));
}

noinline fn failOwnedAuthorityClaimDynamic(err: anyerror) anyerror!OwnedAuthorityClaim {
    return err;
}

pub fn ownAuthorityClaim(
    alloc: Allocator,
    authority_claim: contracts.AuthorityClaim,
    controls: contracts.AllowedControls,
) !OwnedAuthorityClaim {
    authority_claim.validate() catch |err|
        return failOwnedAuthorityClaim(err);
    if (!controls.any()) {
        return failOwnedAuthorityClaim(error.InvalidAuthorityGrant);
    }
    const principal = dupe_principal(alloc, authority_claim.principal) catch |err|
        return failOwnedAuthorityClaim(err);
    return .{
        .alloc = alloc,
        .value = .{
            .principal = principal,
            .actor = authority_claim.actor,
            .generation = authority_claim.generation,
            .proof = authority_claim.proof,
            .process_owner = authority_claim.process_owner,
        },
        .controls = controls,
    };
}

pub fn ownOwnerCatalogClaim(
    alloc: Allocator,
    authority_claim: contracts.OwnerCatalogAuthorityClaim,
) !OwnedOwnerCatalogClaim {
    try authority_claim.validate();
    return .{
        .alloc = alloc,
        .value = .{
            .principal = try dupe_owner_catalog_principal(
                alloc,
                authority_claim.principal,
            ),
            .actor = authority_claim.actor,
            .proof = authority_claim.proof,
        },
    };
}

fn dupe_principal(
    alloc: Allocator,
    principal: contracts.Principal,
) !contracts.Principal {
    const profile_user = try alloc.dupe(u8, principal.profile_user);
    errdefer alloc.free(profile_user);
    const durable_session_id = try alloc.dupe(u8, principal.durable_session_id);
    errdefer alloc.free(durable_session_id);
    const workspace_root = try alloc.dupe(u8, principal.workspace_root);
    errdefer alloc.free(workspace_root);
    const cwd = try alloc.dupe(u8, principal.cwd);
    return .{
        .profile_user = profile_user,
        .durable_session_id = durable_session_id,
        .workspace_root = workspace_root,
        .cwd = cwd,
        .transport_role = principal.transport_role,
        .backend = principal.backend,
        .lifetime = principal.lifetime,
    };
}

fn free_principal(alloc: Allocator, principal: contracts.Principal) void {
    alloc.free(principal.profile_user);
    alloc.free(principal.durable_session_id);
    alloc.free(principal.workspace_root);
    alloc.free(principal.cwd);
}

fn dupe_owner_catalog_principal(
    alloc: Allocator,
    principal: contracts.OwnerCatalogPrincipal,
) !contracts.OwnerCatalogPrincipal {
    const profile_user = try alloc.dupe(u8, principal.profile_user);
    errdefer alloc.free(profile_user);
    const durable_session_id = try alloc.dupe(u8, principal.durable_session_id);
    errdefer alloc.free(durable_session_id);
    return .{
        .profile_user = profile_user,
        .durable_session_id = durable_session_id,
        .workspace_root = try alloc.dupe(u8, principal.workspace_root),
        .transport_role = principal.transport_role,
    };
}

fn free_owner_catalog_principal(
    alloc: Allocator,
    principal: contracts.OwnerCatalogPrincipal,
) void {
    alloc.free(principal.workspace_root);
    alloc.free(principal.durable_session_id);
    alloc.free(principal.profile_user);
}

pub const ValidationError = contracts.RequestValidationError || error{
    MissingTerminalAuthority,
};

pub fn validate(request: contracts.ActionRequest) ValidationError!void {
    try request.validate();
    switch (request) {
        .start => |start| {
            if (start.persistence == null) return error.MissingTerminalAuthority;
        },
        .read => |value| try require_claim(value.authority),
        .screen => |value| try require_claim(value.authority),
        .write => |value| try require_claim(value.authority),
        .wait => |value| try require_claim(value.authority),
        .inspect => |value| try require_claim(value.authority),
        .list => |value| {
            const owner_authority = value.owner_authority orelse
                return error.MissingTerminalAuthority;
            owner_authority.validate() catch return error.InvalidAuthorityClaim;
        },
        .resize => |value| try require_claim(value.authority),
        .signal => |value| try require_claim(value.authority),
        .close => |value| try require_claim(value.authority),
    }
}

fn require_claim(presentation: ?contracts.AuthorityClaim) ValidationError!void {
    const value = presentation orelse return error.MissingTerminalAuthority;
    try value.validate();
}

pub fn claim(request: contracts.ActionRequest) ?contracts.AuthorityClaim {
    return switch (request) {
        .start => null,
        .read => |value| value.authority,
        .screen => |value| value.authority,
        .write => |value| value.authority,
        .wait => |value| value.authority,
        .inspect => |value| value.authority,
        .list => null,
        .resize => |value| value.authority,
        .signal => |value| value.authority,
        .close => |value| value.authority,
    };
}

pub fn attachProcessOwner(
    request: *contracts.ActionRequest,
    owner: contracts.ProcessOwner,
) void {
    switch (request.*) {
        .start, .list => {},
        inline else => |*value| if (value.authority) |*claim_value| {
            claim_value.process_owner = owner;
        },
    }
}

pub fn authoritySessionId(request: contracts.ActionRequest) ?[]const u8 {
    return switch (request) {
        .start => null,
        .read => |value| value.session_id,
        .screen => |value| value.session_id,
        .write => |value| value.session_id,
        .wait => |value| value.session_id,
        .inspect => |value| value.session_id,
        .list => null,
        .resize => |value| value.session_id,
        .signal => |value| value.session_id,
        .close => |value| value.session_id,
    };
}

pub fn requiresOrderedMutation(request: contracts.ActionRequest) bool {
    return switch (request) {
        .write, .resize, .signal, .close => true,
        .start, .read, .screen, .wait, .inspect, .list => false,
    };
}

pub fn execute(
    backend: anytype,
    request: contracts.ActionRequest,
    cancelled: *const std.atomic.Value(bool),
) !contracts.OwnedResult {
    try validate(request);
    return backend.executeAuthorized(request, cancelled);
}

fn test_preparation() AuthorityPreparation {
    return .{
        .profile_user = "profile-user",
        .durable_session_id = "terminal-owner",
        .workspace_root = "/workspace",
        .cwd = "/workspace/project",
        .transport_role = .interactive,
        .backend = .native,
        .actor = .agent,
        .controls = .full(),
        .lifetime = .session,
    };
}

fn check_preparation_allocation_failures(alloc: Allocator) !void {
    var prepared = try construct_start_persistence(
        alloc,
        test_preparation(),
        .{ .bytes = @splat(5) },
    );
    defer prepared.deinit();
    const persistence = prepared.view();
    var owned_claim = try ownAuthorityClaim(
        alloc,
        .{
            .principal = persistence.grant.principal,
            .actor = persistence.grant.actor,
            .generation = persistence.grant.generation,
            .proof = persistence.proof,
        },
        persistence.grant.controls,
    );
    defer owned_claim.deinit();
}
