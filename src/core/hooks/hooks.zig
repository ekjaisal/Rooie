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

pub const common = @import("common.zig");
pub const definitions = @import("definitions.zig");
pub const prompt = @import("prompt.zig");
pub const runtime = @import("runtime.zig");
pub const tool = @import("tool.zig");

pub const HookKind = definitions.HookKind;
pub const pre_tool_use = definitions.pre_tool_use;
pub const stop = definitions.stop;
pub const post_turn_end = definitions.post_turn_end;
pub const attention_required = definitions.attention_required;

pub const HandlerError = definitions.HandlerError;
pub const Invocation = definitions.Invocation;
pub const Limits = definitions.Limits;
pub const MutationDispatchError = definitions.MutationDispatchError;
pub const RegistrationError = definitions.RegistrationError;
pub const Scope = definitions.Scope;
pub const ScopeKind = definitions.ScopeKind;
pub const ViewError = definitions.ViewError;

pub const StopAction = definitions.StopAction;
pub const StopHandler = definitions.StopHandler;
pub const StopInput = definitions.StopInput;
pub const StopOutcome = definitions.StopOutcome;

pub const PostTurnEndHandler = definitions.PostTurnEndHandler;
pub const PostTurnEndInput = definitions.PostTurnEndInput;

pub const AttentionKind = definitions.AttentionKind;
pub const AttentionRequiredHandler = definitions.AttentionRequiredHandler;
pub const AttentionRequiredInput = definitions.AttentionRequiredInput;

pub const Runtime = runtime.Runtime;
pub const RuntimeView = runtime.RuntimeView;

pub const PreToolUseAction = definitions.PreToolUseAction;
pub const PreToolUseHandler = definitions.PreToolUseHandler;
pub const PreToolUseInput = definitions.PreToolUseInput;
pub const PreToolUseOutcome = definitions.PreToolUseOutcome;
