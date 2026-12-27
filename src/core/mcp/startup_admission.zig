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

const mcp_contract = @import("mcp_contract.zig");

pub const Phase = enum {
    all,
    ask_startup,
    ask_deferred,
    acp_startup,
    acp_host_channel,
};

pub const Decision = enum {
    connect,
    deferred,
    disabled,
};

pub fn decide(
    enabled: bool,
    required: bool,
    workspace_admission: ?mcp_contract.WorkspaceAdmission,
    phase: Phase,
) Decision {
    if (!enabled) return .disabled;
    if (workspace_admission) |admission| {
        return switch (admission) {
            .rejected => .disabled,
            .pending => .disabled,
            .approved => switch (phase) {
                .all, .ask_startup, .acp_startup, .acp_host_channel => .connect,
                .ask_deferred => .deferred,
            },
        };
    }
    return switch (phase) {
        .all => .connect,
        .ask_startup => if (required) .connect else .deferred,
        .ask_deferred => if (required) .deferred else .connect,
        .acp_startup, .acp_host_channel => .connect,
    };
}

pub fn decideServer(config: *const mcp_contract.McpServerConfig, phase: Phase) Decision {
    const host_channel = config.acp_server_id != null;
    switch (phase) {
        .acp_startup => if (host_channel) return if (config.enabled) .deferred else .disabled,
        .acp_host_channel => if (!host_channel) return .deferred,
        else => {},
    }
    return decide(config.enabled, config.required, config.workspace_admission, phase);
}
