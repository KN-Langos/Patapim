const std = @import("std");

const patapim = @import("patapim");
const reportz = @import("reportz");
const zli = @import("zli");

const debug_ast_flag = zli.Flag{
    .name = "debug-ast",
    .shortcut = "da",
    .description = "Print AST for debugging",
    .type = .Bool,
    .default_value = .{ .Bool = false },
};

const debug_interpreter = zli.Flag{
    .name = "debug-interpreter",
    .shortcut = "di",
    .description = "Print debug info from interpreter",
    .type = .Bool,
    .default_value = .{ .Bool = false },
};

pub fn register(allocator: std.mem.Allocator) !*zli.Command {
    const cmd = try zli.Command.init(allocator, .{
        .name = "run",
        .description = "Run a given patapim file",
    }, runFile);

    try cmd.addFlag(debug_ast_flag);
    try cmd.addFlag(debug_interpreter);
    try cmd.addPositionalArg(.{
        .name = "script",
        .description = "Patapim source file to execute",
        .required = true,
    });

    return cmd;
}

fn runFile(cx: zli.CommandContext) !void {
    const source_path = cx.getArg("script") orelse unreachable;

    // Read, parse and analyze the file.
    var program: patapim.Program = .init(cx.allocator);
    defer program.deinit();

    var library_paths_arena = std.heap.ArenaAllocator.init(cx.allocator);
    defer library_paths_arena.deinit();
    program.library_paths = try libraryPaths(library_paths_arena.allocator());
    const main = program.loadFile(source_path) catch |err| reportErrors(
        err,
        source_path,
        cx.allocator,
        &program.source_cache,
        program.diagnostics.items,
    );

    // Possibly print debug AST.
    if (cx.flag("debug-ast", bool)) {
        var pretty_printer = patapim.ast.PrettyPrinter{
            .writer = std.io.getStdOut().writer().any(),
            .print_spans = false,
        };
        try pretty_printer.accept(&main.parser.tree, main.root);
    }

    // Run the source!
    var interpreter: patapim.Interpreter = try .init(cx.allocator, &main.parser.tree);
    defer interpreter.deinit();
    interpreter.program = &program;

    interpreter.interpret(main.root) catch |err| reportErrors(
        err,
        source_path,
        cx.allocator,
        &program.source_cache,
        interpreter.diagnostic_log.items,
    );

    if (cx.flag("debug-interpreter", bool))
        try interpreter.printDebugInfo();
}

// Folders searched for imports after the importing file's folder:
// each folder in `PATAPIM_PATH`, then `lib/` next to the Patapim executable.
fn libraryPaths(allocator: std.mem.Allocator) ![]const []const u8 {
    var paths = std.ArrayList([]const u8).init(allocator);

    if (std.process.getEnvVarOwned(allocator, "PATAPIM_PATH")) |value| {
        var folders = std.mem.tokenizeScalar(u8, value, std.fs.path.delimiter);
        while (folders.next()) |folder| try paths.append(folder);
    } else |err| switch (err) {
        error.EnvironmentVariableNotFound => {},
        else => return err,
    }

    const exe_dir = try std.fs.selfExeDirPathAlloc(allocator);
    try paths.append(try std.fs.path.join(allocator, &.{ exe_dir, "lib" }));

    return paths.toOwnedSlice();
}

// Prints the diagnostics in `log`, or a short message for `err` if there are none
// (e.g. the file can't be read), and exits with status 1. No Zig stack trace is printed:
// these are errors in the program being run, not in Patapim.
fn reportErrors(
    err: anyerror,
    path: []const u8,
    allocator: std.mem.Allocator,
    cache: *reportz.cache.SourceCache,
    log: []const reportz.reports.Diagnostic,
) noreturn {
    renderDiagnostics(allocator, cache, log) catch {};
    if (log.len == 0) {
        const reason = switch (err) {
            error.FileNotFound => "file not found",
            error.AccessDenied => "access denied",
            error.IsDir => "it is a folder",
            else => @errorName(err),
        };
        std.io.getStdErr().writer().print("error: cannot run '{s}': {s}\n", .{ path, reason }) catch {};
    }
    std.process.exit(1);
}

fn renderDiagnostics(
    allocator: std.mem.Allocator,
    cache: *reportz.cache.SourceCache,
    log: []const reportz.reports.Diagnostic,
) !void {
    var stderr_writer = std.io.getStdErr().writer().any();
    var renderer = reportz.Renderer{
        .allocator = allocator,
        .writer = &stderr_writer,
        .source_cache = cache,
    };

    for (log) |diag| {
        // reportz can't point past the last byte of the source, which errors at the
        // end of the file (e.g. an unterminated string) do. Clamp spans to the last byte.
        const source_len = if (cache.sourcemap.get(diag.source_id)) |source| source.byte_len else 0;
        const labels = try allocator.dupe(reportz.reports.Label, diag.labels);
        defer allocator.free(labels);
        for (labels) |*label| {
            label.span.end = @min(label.span.end, source_len -| 1);
            label.span.start = @min(label.span.start, label.span.end -| 1);
        }

        var clamped = diag;
        clamped.labels = labels;
        try renderer.render(&clamped);
    }
}
