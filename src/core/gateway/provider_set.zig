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
const stream_provider = @import("../agent/stream_provider.zig");
const model_provider = @import("../config/model_provider.zig");
const model_capabilities = @import("../config/model_capabilities.zig");
const configured_provider = @import("../config/configured_provider.zig");
const generation_usage_provider = @import("../session/generation_usage_provider.zig");
const gateway_provider = @import("gateway_provider.zig");
const web_search_provider = @import("../tooling/web_search_provider.zig");
const auto_classifier = @import("../permissions/auto_classifier.zig");
const model_catalog = @import("model_catalog.zig");

const Allocator = std.mem.Allocator;

pub const Bundle = struct {
    pub const Capabilities = struct {
        gateway_prompt_caching: bool = false,
        rooie_search: bool = false,
        vision_fallback: bool = false,
    };
    capabilities: Capabilities = .{},
    title_model: ?[]const u8 = null,
    fallback_model_capabilities_fn: *const fn ([]const u8) model_capabilities.Capabilities = emptyModelCapabilities,
    agent_stream: ?stream_provider.Provider = null,
    cli_model_catalog: ?gateway_provider.CliModelCatalogProvider = null,
    model_catalog: ?model_catalog.Provider = null,
    permission_reviewer: ?auto_classifier.Provider = null,
    deferred_usage: ?generation_usage_provider.Provider = null,
    rooie_search: ?web_search_provider.Provider = null,
    pub fn agent_stream_or_unavailable(self: Bundle) stream_provider.Provider {
        return self.agent_stream orelse stream_provider.unavailable_provider;
    }
    pub fn fallbackModelCapabilities(self: Bundle, model: []const u8) model_capabilities.Capabilities {
        return self.fallback_model_capabilities_fn(model);
    }
};

fn emptyModelCapabilities(_: []const u8) model_capabilities.Capabilities {
    return .{};
}

pub const Set = struct {
    definitions: []const configured_provider.Definition = &.{},
    configured_fn: ?*const fn (*const configured_provider.Definition) Bundle = null,
    fallback: Bundle = .{},
    pub fn select(self: Set, provider: model_provider.ProviderId) Bundle {
        if (!provider.isSet()) return self.fallback;
        const factory = self.configured_fn orelse return .{};
        const registry = configured_provider.Registry{ .definitions = self.definitions };
        const bound = provider.bind(registry) catch return .{};
        const definition = registry.get(bound.label()) orelse return .{};
        return factory(definition);
    }
    pub fn deferredUsageProviders(self: Set) generation_usage_provider.Set {
        return .{ .default_provider = self.fallback.deferred_usage };
    }
};

pub fn fallback_only(bundle: Bundle) Set {
    return .{ .fallback = bundle };
}
