//! This file will contain the CLI tool for Patapim.
//! Main interpreter source code has root in `root.zig`

const std = @import("std");

const zli = @import("zli");

const cli_root = @import("cli/root_cmd.zig");

pub const std_options = std.Options{ .log_level = .warn };

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{
        .thread_safe = false, // We are single-threaded rn.
    }){};
    defer std.debug.assert(gpa.deinit() == .ok);
    const allocator = gpa.allocator();

    var root_command = try cli_root.build(allocator);
    defer root_command.deinit();

    try root_command.execute(.{});
}
