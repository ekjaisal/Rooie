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
const catalog_freshness = @import("catalog_freshness.zig");
const tool_subscription = @import("tool_subscription.zig");
const McpServer = @import("server_connection.zig").Server;

pub const FeatureCatalogKind = enum {
    resources,
    resource_templates,
    prompts,
    pub fn invalidation(self: FeatureCatalogKind) tool_subscription.FeatureInvalidation {
        return switch (self) {
            .resources => .resources,
            .resource_templates => .resource_templates,
            .prompts => .prompts,
        };
    }
};

pub const FeatureCatalogState = struct {
    metadata: ?catalog_freshness.SnapshotMetadata,
    available: bool,
};

const FeatureCatalogAvailability = struct {
    available: bool,
    metadata: ?catalog_freshness.SnapshotMetadata,
    auth_generation: u64,
};

pub fn featureCatalogState(server: *const McpServer, kind: FeatureCatalogKind) FeatureCatalogState {
    return switch (kind) {
        .resources => .{ .metadata = server.resource_catalog.metadata, .available = featureCatalogAvailable(server, kind) },
        .resource_templates => .{ .metadata = server.resource_template_catalog.metadata, .available = featureCatalogAvailable(server, kind) },
        .prompts => .{ .metadata = server.prompt_catalog.metadata, .available = featureCatalogAvailable(server, kind) },
    };
}

pub fn featureCatalogAvailable(server: *const McpServer, kind: FeatureCatalogKind) bool {
    if (!server.isPublished()) return false;
    const state = featureCatalogAvailability(server, kind);
    if (!state.available) return false;
    const metadata = state.metadata orelse return false;
    return metadata.scope == .public or
        state.auth_generation == server.auth_generation.load(.acquire);
}

pub fn featureCatalogAvailability(server: *const McpServer, kind: FeatureCatalogKind) FeatureCatalogAvailability {
    return switch (kind) {
        .resources => .{
            .available = server.resource_catalog.available,
            .metadata = server.resource_catalog.metadata,
            .auth_generation = server.resource_catalog.auth_generation,
        },
        .resource_templates => .{
            .available = server.resource_template_catalog.available,
            .metadata = server.resource_template_catalog.metadata,
            .auth_generation = server.resource_template_catalog.auth_generation,
        },
        .prompts => .{
            .available = server.prompt_catalog.available,
            .metadata = server.prompt_catalog.metadata,
            .auth_generation = server.prompt_catalog.auth_generation,
        },
    };
}

pub fn setFeatureCatalogAvailable(server: *McpServer, kind: FeatureCatalogKind, available: bool) void {
    switch (kind) {
        .resources => server.resource_catalog.available = available,
        .resource_templates => server.resource_template_catalog.available = available,
        .prompts => server.prompt_catalog.available = available,
    }
}

pub fn featureCatalogAuthWitness(server: *const McpServer, kind: FeatureCatalogKind) ?u64 {
    const state = featureCatalogAvailability(server, kind);
    const metadata = state.metadata orelse return null;
    if (metadata.scope == .public) return null;
    return state.auth_generation;
}

pub fn validateFeatureCatalogAuthWitness(server: *const McpServer, witness: ?u64) !void {
    const generation = witness orelse return;
    if (server.auth_generation.load(.acquire) != generation) {
        return error.McpFeatureCatalogChanged;
    }
}
