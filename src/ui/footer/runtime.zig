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

const interaction_state = @import("interaction_state.zig");
const input_presentation = @import("input_presentation.zig");
const question_ui = @import("question_ui.zig");
const approval_ui = @import("approval_ui.zig");
const footer_paint_plan = @import("paint_plan.zig");
const render_input = @import("render_input.zig");
const surface_frame = @import("surface_frame.zig");

pub const approval_once_label = interaction_state.approval_once_label;
pub const approval_deny_label = interaction_state.approval_deny_label;

pub const FileApprovalScreenRowKind = approval_ui.FileApprovalScreenRowKind;
pub const composeFileApprovalScreenRow = approval_ui.composeFileApprovalScreenRow;
pub const fileApprovalAffirmativeReady = approval_ui.fileApprovalAffirmativeReady;

pub const ApprovalScreenCommit = interaction_state.ApprovalScreenCommit;
pub const ApprovalScreenState = interaction_state.ApprovalScreenState;
pub const composeQuestionResolutions = question_ui.composeQuestionResolutions;
pub const RenderContext = render_input.RenderContext;
pub const FooterTranscriptState = footer_paint_plan.FooterTranscriptState;
pub const FooterPlannerInput = footer_paint_plan.FooterPlannerInput;
pub const composeFooterFrame = footer_paint_plan.composeFooterFrame;
pub const SurfaceFooterFrame = surface_frame.SurfaceFooterFrame;
pub const retargetSurfaceFooterFrame = surface_frame.retargetSurfaceFooterFrame;
pub const SurfaceFooterMeasurement = surface_frame.SurfaceFooterMeasurement;
pub const measureSurfaceFooter = surface_frame.measureSurfaceFooter;
pub const prepareMeasuredSurfaceFooterFrameForPlan = surface_frame.prepareMeasuredSurfaceFooterFrameForPlan;
pub const commitSurfaceFooterFrame = surface_frame.commitSurfaceFooterFrame;
pub const currentSurfaceFooterTranscriptState = surface_frame.currentSurfaceFooterTranscriptState;

pub const PickerKind = input_presentation.PickerKind;
pub const cappedInputRows = input_presentation.cappedInputRows;
