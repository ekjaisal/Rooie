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
const web_search_contract = @import("web_search_contract.zig");

pub const SearchBackendId = web_search_contract.SearchBackendId;
pub const BackendFeatureMode = web_search_contract.BackendFeatureMode;
pub const BackendCapabilities = web_search_contract.BackendCapabilities;

pub const BackendPolicy = struct {
    id: SearchBackendId,
    features: BackendCapabilities,
};

pub const InputFeatures = struct {
    has_allowed_domains: bool = false,
    has_blocked_domains: bool = false,
};

pub const WebSearchPolicy = struct {
    max_uses: u8 = 8,
    max_results: u8 = 10,
    max_output_tokens: u32 = 4096,
    max_output_chars: usize = 100_000,
    max_input_bytes: usize = 16 * 1024,
    timeout_ms: u32 = 30_000,
    strict_filters: bool = true,
    preferred_backends: []const SearchBackendId = &.{},
    backend_policies: []const BackendPolicy = &.{},
};

pub fn hasAdmittedBackendPolicy(backends: []const BackendPolicy) bool {
    for (backends) |backend| {
        if (backendPolicyIsAdmitted(backend)) return true;
    }
    return false;
}

pub fn selectBackend(policy: WebSearchPolicy, input: InputFeatures) ?BackendPolicy {
    if (!policy.strict_filters and (input.has_allowed_domains or input.has_blocked_domains)) return null;
    for (policy.preferred_backends) |id| {
        const backend = backendPolicyForId(policy.backend_policies, id) orelse continue;
        if (backendCanSatisfy(backend, input)) return backend;
    }
    return null;
}

pub fn backendCanSatisfy(backend: BackendPolicy, input: InputFeatures) bool {
    if (!backendPolicyIsAdmitted(backend)) return false;
    if (input.has_allowed_domains and !strictFilterIsSupported(backend.features.allowed_domains)) return false;
    if (input.has_blocked_domains and !strictFilterIsSupported(backend.features.blocked_domains)) return false;
    return true;
}

fn backendPolicyForId(backends: []const BackendPolicy, id: SearchBackendId) ?BackendPolicy {
    for (backends) |backend| {
        if (backend.id.eql(id)) return backend;
    }
    return null;
}

fn backendPolicyIsAdmitted(backend: BackendPolicy) bool {
    const features = backend.features;
    return features.max_uses != .unsupported and
        features.ordered_sources and
        features.usage and
        features.terminal_incomplete and
        features.timeout and
        features.cancellation and
        (features.result_bounds == .pass_through or features.result_bounds == .post_filter);
}

fn strictFilterIsSupported(support: BackendFeatureMode) bool {
    return support == .pass_through;
}

fn admittedFeatures() BackendCapabilities {
    return .{
        .max_uses = .best_effort,
        .allowed_domains = .pass_through,
        .blocked_domains = .pass_through,
        .ordered_sources = true,
        .usage = true,
        .terminal_incomplete = true,
        .timeout = true,
        .cancellation = true,
        .result_bounds = .post_filter,
    };
}

const test_primary_backend = SearchBackendId{ .value = "test.primary" };
const test_secondary_backend = SearchBackendId{ .value = "test.secondary" };
