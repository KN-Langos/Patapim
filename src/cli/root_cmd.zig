const std = @import("std");

const zli = @import("zli");

pub fn build(allocator: std.mem.Allocator) !*zli.Command {
    const root = try zli.Command.init(allocator, .{
        .name = "patapim",
        .description = "Interpreter for Patapim programming language.",
        .version = comptime std.SemanticVersion.parse(@import("version").version) catch unreachable,
    }, showHelp);

    try root.addCommands(&.{
        try @import("run_cmd.zig").register(allocator),
    });

    return root;
}

fn showHelp(cx: zli.CommandContext) !void {
    try cx.command.printHelp();
}
