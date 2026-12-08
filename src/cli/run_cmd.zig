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
    const main = program.loadFile(source_path) catch |err| return reportErrors(
        err,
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

    interpreter.interpret(main.root) catch |err| return reportErrors(
        err,
        cx.allocator,
        &program.source_cache,
        interpreter.diagnostic_log.items,
    );

    if (cx.flag("debug-interpreter", bool))
        try interpreter.printDebugInfo();
}

fn reportErrors(
    err: anyerror,
    allocator: std.mem.Allocator,
    cache: *reportz.cache.SourceCache,
    log: []const reportz.reports.Diagnostic,
) anyerror {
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

    return err;
}
