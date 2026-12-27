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

const debug_trace = @import("../shared/debug_trace.zig");
const input_limit_rejection = @import("../input/input_limit_rejection.zig");
const text_scalar = @import("../input/text_scalar.zig");

pub fn report(
    comptime App: type,
    app: *App,
    owner: text_scalar.Owner,
    attempted_bytes: usize,
) !void {
    debug_trace.logf(
        "input",
        "edit rejected owner={s} bytes={d} boundary={s} reason=input_limit",
        .{
            @tagName(owner),
            attempted_bytes,
            switch (owner) {
                .composer => "prompt_resource",
                .question_freeform, .approval_amendment => "decision_input",
            },
        },
    );
    const transition = input_limit_rejection.begin(
        app.input_runtime.input_limit_rejection,
        owner,
    );
    app.input_runtime.input_limit_rejection = transition.next;
    if (!transition.should_report) return;
    errdefer app.input_runtime.input_limit_rejection = input_limit_rejection.clear();
    app.shell.render_requests.request(switch (owner) {
        .composer => .footer,
        .question_freeform, .approval_amendment => .modal,
    });
    try app.writeDomainNotice(.{
        .topic = "input",
        .tone = .@"error",
        .body = switch (owner) {
            .composer => "That edit exceeds the local prompt safety limit and was not applied.",
            .question_freeform, .approval_amendment => "That edit exceeds the input limit and was not applied.",
        },
    }, true);
}
