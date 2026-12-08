//! Loads source files: reads, parses and analyzes them.
//! Every loaded file stays in memory until `deinit`, so its tree, the functions
//! defined in it and its diagnostics stay valid for the whole run.

const std = @import("std");

const reportz = @import("reportz");

const Metadata = @import("analysis/Metadata.zig");
const ItemNameBindingPass = @import("analysis/ItemNameBindingPass.zig");
const NameResolutionPass = @import("analysis/NameResolutionPass.zig");
const diagnostics_registry = @import("diagnostics.zig");
const Lexer = @import("Lexer.zig");
const Parser = @import("parse/Parser.zig");

// One loaded source file.
pub const Module = struct {
    path: []const u8, // Also the `source_id` of its tree and diagnostics.
    source: []const u8,
    lexer: Lexer,
    parser: Parser,
    root: usize = undefined, // Set once the file is parsed.
    metadata: ?Metadata = null, // Set once the file is analyzed.
    diagnostic_arena: std.heap.ArenaAllocator, // Analysis diagnostics.

    fn deinit(self: *Module, allocator: std.mem.Allocator) void {
        if (self.metadata) |*metadata| metadata.deinit();
        self.parser.deinit(true);
        self.diagnostic_arena.deinit();
        allocator.free(self.source);
        allocator.free(self.path);
    }
};

allocator: std.mem.Allocator,
modules: std.ArrayListUnmanaged(*Module) = .empty,
// Errors from loading files (lexing, parsing, analysis). Render them with `source_cache`.
diagnostics: std.ArrayListUnmanaged(reportz.reports.Diagnostic) = .empty,
// Sources of all loaded files, for rendering diagnostics.
source_cache: reportz.cache.SourceCache,

const Self = @This();

pub fn init(allocator: std.mem.Allocator) Self {
    return .{ .allocator = allocator, .source_cache = .init(allocator) };
}

pub fn deinit(self: *Self) void {
    for (self.modules.items) |module| {
        module.deinit(self.allocator);
        self.allocator.destroy(module);
    }
    self.modules.deinit(self.allocator);
    self.diagnostics.deinit(self.allocator);
    self.source_cache.deinit();
}

// Reads, parses and analyzes the file at `path`.
// On a lexer, parser or analysis error, its diagnostics are added to `diagnostics`.
pub fn loadFile(self: *Self, path: []const u8) !*Module {
    const source = try std.fs.cwd().readFileAlloc(self.allocator, path, std.math.maxInt(usize));
    return self.addModule(path, source);
}

// Like `loadFile`, for a source that is already in memory. `path` names it in diagnostics.
pub fn loadSource(self: *Self, path: []const u8, source: []const u8) !*Module {
    return self.addModule(path, try self.allocator.dupe(u8, source));
}

// Takes ownership of `source`.
fn addModule(self: *Self, path: []const u8, source: []const u8) !*Module {
    const owned_path = self.allocator.dupe(u8, path) catch |err| {
        self.allocator.free(source);
        return err;
    };

    const module = self.allocator.create(Module) catch |err| {
        self.allocator.free(owned_path);
        self.allocator.free(source);
        return err;
    };
    module.* = .{
        .path = owned_path,
        .source = source,
        .lexer = .{ .source = source, .source_id = owned_path },
        .parser = undefined,
        .diagnostic_arena = .init(self.allocator),
    };
    module.parser = .init(self.allocator, &module.lexer);
    self.modules.append(self.allocator, module) catch |err| {
        module.deinit(self.allocator);
        self.allocator.destroy(module);
        return err;
    };
    // From here on the module is freed in `deinit`, also if loading fails below.

    try self.source_cache.addSource(owned_path, source);

    module.root = module.parser.parseWholeSource() catch |err| {
        try self.diagnostics.appendSlice(self.allocator, module.parser.diagnostic_log.items);
        return err;
    };

    module.metadata = try Metadata.init(self.allocator, &module.parser.tree);
    const metadata = &module.metadata.?;

    var item_name_binding_pass: ItemNameBindingPass = .{ .metadata = metadata };
    // This can only fail if the allocator fails.
    try item_name_binding_pass.accept(&module.parser.tree, module.root);

    const diagnostic_alloc = module.diagnostic_arena.allocator();
    var name_resolution_pass: NameResolutionPass = .{
        .source_id = owned_path,
        .metadata = metadata,
        .diagnostic_alloc = diagnostic_alloc,
        .diagnostic_log = .init(diagnostic_alloc),
    };
    name_resolution_pass.accept(&module.parser.tree, module.root) catch |err| {
        try self.diagnostics.appendSlice(self.allocator, name_resolution_pass.diagnostic_log.items);
        return err;
    };

    return module;
}

test "Program loads and analyzes sources" {
    var program = Self.init(std.testing.allocator);
    defer program.deinit();

    const a = try program.loadSource("a.brr", "fn f() { return 1; }");
    const b = try program.loadSource("b.brr", "brr x = 1;");
    try std.testing.expectEqualStrings("a.brr", a.parser.tree.source_id);
    try std.testing.expectEqualStrings("b.brr", b.parser.tree.source_id);
    try std.testing.expectEqual(2, program.modules.items.len);
    try std.testing.expect(program.source_cache.sourcemap.contains("a.brr"));
    try std.testing.expectEqual(0, program.diagnostics.items.len);
}

test "Program collects diagnostics from every stage" {
    const cases = .{
        .{ "brr s = \"unterminated;", error.UnterminatedStringLiteral, diagnostics_registry.Lexer.unterminated_string_literal },
        .{ "brr x = ;", error.ExpectedExpressionAtom, diagnostics_registry.Parser.expected_expression_atom },
        .{ "brr x = y;", error.UnknownVariable, diagnostics_registry.Analysis.unknown_variable },
    };
    inline for (cases) |case| {
        var program = Self.init(std.testing.allocator);
        defer program.deinit();

        // Not `expectError`: it would print the module on failure, which reportz types can't do.
        if (program.loadSource("bad.brr", case[0])) |_| return error.TestExpectedError else |err| try std.testing.expectEqual(case[1], err);
        try std.testing.expectEqual(1, program.diagnostics.items.len);
        const diagnostic = program.diagnostics.items[0];
        try std.testing.expectEqualStrings(comptime diagnostics_registry.code(case[2]), diagnostic.code.?);
        try std.testing.expectEqualStrings("bad.brr", diagnostic.source_id);
    }
}
