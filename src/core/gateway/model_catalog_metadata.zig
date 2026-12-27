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
const model_capabilities = @import("../config/model_capabilities.zig");
const model_catalog = @import("model_catalog.zig");
const types = @import("../shared/types.zig");

fn optionalPositiveU32(value: u32) ?u32 {
    return if (value == 0) null else value;
}

pub fn fromCatalogEntry(entry: model_catalog.ModelCatalogEntry) model_capabilities.GatewayMetadata {
    return .{
        .supports_reasoning = entry.has_reasoning,
        .reasoning_efforts = .fromSlice(entry.reasoning_efforts.items),
        .supports_fast_mode = entry.supports_fast_mode,
        .supports_ultrafast_mode = entry.supports_ultrafast_mode,
        .supports_tool_use = entry.has_tool_use,
        .supports_vision = entry.has_vision,
        .supports_file_input = entry.has_file_input,
        .supports_web_search = entry.has_web_search,
        .supports_explicit_caching = entry.has_explicit_caching,
        .supports_implicit_caching = entry.has_implicit_caching,
        .context_window = optionalPositiveU32(entry.context_window),
        .max_output_tokens = optionalPositiveU32(entry.max_tokens),
    };
}
