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
const jsonrpc = @import("jsonrpc.zig");
const server = @import("server.zig");
const debug_trace = @import("../core/shared/debug_trace.zig");
const io_mod = @import("../core/shared/io.zig");
const message_carrier = @import("../core/mcp/message_carrier.zig");
const streamable_http = @import("../core/mcp/streamable_http.zig");

const Allocator = std.mem.Allocator;

const BindingError = struct {
    const invalid_params: i64 = -32602;
    const cancelled: i64 = -32800;
    const resource_limit: i64 = -33000;
    const server_unavailable: i64 = -33001;
    const backend_failed: i64 = -33002;
};

pub fn carrier(state: *server.ServerState) message_carrier.Carrier {
    return .{ .context = @ptrCast(state), .exchange_fn = exchange };
}

fn exchange(raw_state: *anyopaque, alloc: Allocator, request: message_carrier.Request) anyerror![]u8 {
    const state: *server.ServerState = @ptrCast(@alignCast(raw_state));
    const frame = std.json.parseFromSlice(std.json.Value, alloc, request.frame, .{}) catch
        return error.McpInvalidJson;
    defer frame.deinit();
    if (frame.value != .object) return error.McpInvalidJson;
    const inner_id = frame.value.object.get("id") orelse return error.McpInvalidJson;
    const method = frame.value.object.get("method") orelse return error.McpInvalidJson;
    if (method != .string) return error.McpInvalidJson;
    const logical_id = state.next_mcp_message_id.fetchAdd(1, .monotonic);
    const params = try messageParams(alloc, request.server_id, logical_id, method.string, frame.value.object.get("params"));
    defer alloc.free(params);
    const outbound_id = (try server.beginOutboundRequest(state, .mcp_message)) orelse {
        debug_trace.logf("acp", "mcp/message rejected reason=outbound_limit server_id_bytes={d}", .{request.server_id.len});
        return error.McpTransportUnavailable;
    };
    var phase: enum { unsent, sent, settled } = .unsent;
    errdefer switch (phase) {
        .unsent => server.discardOutboundRequest(state, outbound_id),
        .sent => abandon(state, outbound_id),
        .settled => {},
    };
    if (request.precommit) |precommit| try precommit.acquire();
    defer if (request.precommit) |precommit| precommit.release();
    try state.writer.writeRequest(alloc, .{ .integer = @intCast(outbound_id) }, "mcp/message", params);
    phase = .sent;
    if (request.precommit) |precommit| precommit.release();
    const outcome = try awaitResponse(state, outbound_id, request.control);
    phase = .settled;
    var response = switch (outcome) {
        .response => |value| value,
        .cancelled => return error.Cancelled,
        .timed_out => return error.McpRequestTimedOut,
    };
    defer response.deinit(state.alloc);
    if (response.cancelled) return error.Cancelled;
    if (response.error_json) |error_json| return bindingFailure(alloc, error_json);
    const result_json = response.result_json orelse return error.McpInvalidResult;
    if (result_json.len > request.max_response_bytes) return error.McpResponseFrameTooLarge;
    return responseFrame(alloc, inner_id, result_json);
}

fn messageParams(
    alloc: Allocator,
    server_id: []const u8,
    logical_id: u64,
    method: []const u8,
    inner_params: ?std.json.Value,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"serverId\":");
    try jsonrpc.writeJsonStr(server_id, &out.writer);
    try out.writer.print(",\"requestId\":\"rooie-mcp-{d}\",\"method\":", .{logical_id});
    try jsonrpc.writeJsonStr(method, &out.writer);
    if (inner_params) |value| {
        if (value != .null) {
            try out.writer.writeAll(",\"params\":");
            try std.json.Stringify.value(value, .{}, &out.writer);
        }
    }
    try out.writer.writeByte('}');
    return out.toOwnedSlice();
}

fn responseFrame(alloc: Allocator, inner_id: std.json.Value, result_json: []const u8) ![]u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, result_json, .{}) catch
        return error.McpInvalidResult;
    defer parsed.deinit();
    if (parsed.value != .object) return error.McpInvalidResult;
    const result = parsed.value.object.get("result");
    const inner_error = parsed.value.object.get("error");
    if ((result == null) == (inner_error == null)) return error.McpInvalidResult;
    if (inner_error) |value| {
        if (value != .object) return error.McpInvalidResult;
        const code = value.object.get("code") orelse return error.McpInvalidResult;
        const message = value.object.get("message") orelse return error.McpInvalidResult;
        if (code != .integer or message != .string) return error.McpInvalidResult;
    }
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
    try std.json.Stringify.value(inner_id, .{}, &out.writer);
    if (result) |value| {
        try out.writer.writeAll(",\"result\":");
        try std.json.Stringify.value(value, .{}, &out.writer);
    } else {
        try out.writer.writeAll(",\"error\":");
        try std.json.Stringify.value(inner_error.?, .{}, &out.writer);
    }
    try out.writer.writeByte('}');
    return out.toOwnedSlice();
}

fn bindingFailure(alloc: Allocator, error_json: []const u8) anyerror {
    const code: ?i64 = code: {
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, error_json, .{}) catch break :code null;
        defer parsed.deinit();
        if (parsed.value != .object) break :code null;
        const value = parsed.value.object.get("code") orelse break :code null;
        break :code if (value == .integer) value.integer else null;
    };
    debug_trace.logf("acp", "mcp/message binding failure code={?d}", .{code});
    return switch (code orelse return error.McpProtocolError) {
        BindingError.cancelled => error.Cancelled,
        BindingError.server_unavailable => error.McpServerNotFound,
        BindingError.resource_limit => error.McpTransportUnavailable,
        BindingError.backend_failed => error.McpConnectionClosed,
        BindingError.invalid_params => error.McpProtocolError,
        else => error.McpProtocolError,
    };
}

const Outcome = union(enum) {
    response: server.OutboundResponse,
    cancelled,
    timed_out,
};

const Wait = union(enum) {
    response: ?server.OutboundResponse,
    deadline: anyerror!void,
    cancelled: anyerror!void,
};

fn awaitResponse(state: *server.ServerState, id: u64, control: streamable_http.Control) !Outcome {
    const Cleanup = struct {
        fn drain(state_alloc: Allocator, select: *std.Io.Select(Wait)) void {
            while (select.cancel()) |item| switch (item) {
                .response => |maybe_response| if (maybe_response) |owned| {
                    var response = owned;
                    response.deinit(state_alloc);
                },
                .deadline, .cancelled => {},
            };
        }
    };
    var select_buffer: [3]Wait = undefined;
    var select: std.Io.Select(Wait) = .init(io_mod.getIo(), &select_buffer);
    try select.concurrent(.response, server.awaitOutboundResponse, .{ state, id, server.OutboundKind.mcp_message });
    select.concurrent(.deadline, waitForDeadline, .{control.deadline}) catch |err| {
        server.cancelOutboundRequest(state, id);
        Cleanup.drain(state.alloc, &select);
        return err;
    };
    select.concurrent(.cancelled, waitForCancellation, .{control}) catch |err| {
        server.cancelOutboundRequest(state, id);
        Cleanup.drain(state.alloc, &select);
        return err;
    };
    const event = select.await() catch |err| {
        server.cancelOutboundRequest(state, id);
        Cleanup.drain(state.alloc, &select);
        return err;
    };
    switch (event) {
        .response => |response| {
            Cleanup.drain(state.alloc, &select);
            return if (response) |value| .{ .response = value } else .cancelled;
        },
        .deadline, .cancelled => {
            server.cancelOutboundRequest(state, id);
            Cleanup.drain(state.alloc, &select);
            return if (event == .deadline and !control.cancellation().cancelled()) .timed_out else .cancelled;
        },
    }
}

fn waitForDeadline(deadline: std.Io.Clock.Timestamp) anyerror!void {
    const io = io_mod.getIo();
    while (std.Io.Clock.Timestamp.compare(std.Io.Clock.Timestamp.now(io, .awake), .lt, deadline)) {
        try io.sleep(.fromMilliseconds(5), .awake);
    }
}

fn waitForCancellation(control: streamable_http.Control) anyerror!void {
    const cancellation = control.cancellation();
    while (!cancellation.cancelled()) {
        try io_mod.getIo().sleep(.fromMilliseconds(5), .awake);
    }
}

fn abandon(state: *server.ServerState, id: u64) void {
    server.cancelOutboundRequest(state, id);
    if (server.awaitOutboundResponse(state, id, .mcp_message)) |owned| {
        var response = owned;
        response.deinit(state.alloc);
    }
}
