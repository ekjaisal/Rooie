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
const io_mod = @import("../shared/io.zig");
const session_log = @import("session_log.zig");

pub fn openSessionFile(
    session_dir: *io_mod.VerifiedDir,
    name: []const u8,
    mode: session_log.OpenMode,
) !std.Io.File {
    std.debug.assert(std.mem.findScalar(u8, name, '/') == null);
    return io_mod.openExistingRegularFile(
        session_dir.dir,
        name,
        if (mode == .writable) .read_write else .read_only,
    ) catch |err| switch (err) {
        error.DurablePathUnsafe, error.SymLinkLoop, error.IsDir, error.NotDir => return error.SessionPathUnsafe,
        else => return err,
    };
}
