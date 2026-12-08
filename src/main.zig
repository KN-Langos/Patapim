//! This file will contain the CLI tool for Patapim.
//! Main interpreter source code has root in `root.zig`

const std = @import("std");
const builtin = @import("builtin");

const zli = @import("zli");

const cli_root = @import("cli/root_cmd.zig");

pub const std_options = std.Options{ .log_level = .warn };

pub fn main() !void {
    // Debug builds check for leaks. Release builds use a fast allocator: the checking one
    // made loops up to ~25x slower, since every block and call allocates a scope (#183).
    var gpa = std.heap.GeneralPurposeAllocator(.{
        .thread_safe = false, // We are single-threaded rn.
    }){};
    defer if (builtin.mode == .Debug) std.debug.assert(gpa.deinit() == .ok);
    const allocator = if (builtin.mode == .Debug) gpa.allocator() else std.heap.smp_allocator;

    var root_command = try cli_root.build(allocator);
    defer root_command.deinit();

    try root_command.execute(.{});
}
