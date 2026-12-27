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

const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

const digest_hex_bytes = 16;

pub const blob_hex_bytes = 2 * Sha256.digest_length;

pub fn contentAddressedHandle(
    alloc: Allocator,
    source_handle: []const u8,
    suffix: []const u8,
    digest: [Sha256.digest_length]u8,
) ![]u8 {
    if (suffix.len == 0 or !std.mem.endsWith(u8, source_handle, suffix)) {
        return error.InvalidArtifactHandle;
    }
    const digest_hex = std.fmt.bytesToHex(digest[0..8].*, .lower);
    return std.fmt.allocPrint(
        alloc,
        "{s}-{s}{s}",
        .{
            source_handle[0 .. source_handle.len - suffix.len],
            &digest_hex,
            suffix,
        },
    );
}

pub fn blobHandle(
    alloc: Allocator,
    prefix: []const u8,
    digest: [Sha256.digest_length]u8,
    suffix: []const u8,
) ![]u8 {
    std.debug.assert(std.mem.endsWith(u8, prefix, "-"));
    const digest_hex = std.fmt.bytesToHex(digest, .lower);
    return std.mem.concat(alloc, u8, &.{ prefix, &digest_hex, suffix });
}

pub fn blobHash(handle: []const u8) ?[]const u8 {
    const separator = std.mem.lastIndexOfScalar(u8, handle, '-') orelse return null;
    const rest = handle[separator + 1 ..];
    const encoded = rest[0 .. std.mem.findScalar(u8, rest, '.') orelse rest.len];
    if (encoded.len != blob_hex_bytes or !isLowerHex(encoded)) return null;
    return encoded;
}

pub fn hasContentDigest(
    handle: []const u8,
    suffix: []const u8,
) bool {
    return encodedDigest(handle, suffix) != null;
}

pub fn handleMatchesContentDigest(
    handle: []const u8,
    suffix: []const u8,
    digest: [Sha256.digest_length]u8,
) bool {
    const encoded = encodedDigest(handle, suffix) orelse return false;
    const expected = std.fmt.bytesToHex(digest, .lower);
    return std.mem.eql(u8, encoded, expected[0..encoded.len]);
}

fn encodedDigest(handle: []const u8, suffix: []const u8) ?[]const u8 {
    if (suffix.len == 0 or !std.mem.endsWith(u8, handle, suffix)) return null;
    const stem = handle[0 .. handle.len - suffix.len];
    const separator = std.mem.lastIndexOfScalar(u8, stem, '-') orelse return null;
    const encoded = stem[separator + 1 ..];
    if (encoded.len != digest_hex_bytes and encoded.len != blob_hex_bytes) return null;
    if (!isLowerHex(encoded)) return null;
    return encoded;
}

fn isLowerHex(text: []const u8) bool {
    for (text) |byte| {
        if (!std.ascii.isDigit(byte) and (byte < 'a' or byte > 'f')) return false;
    }
    return true;
}
