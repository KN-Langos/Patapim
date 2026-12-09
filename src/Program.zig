//! Loads source files: reads, parses and analyzes them, together with the files they import.
//! Every loaded file stays in memory until `deinit`, so its tree, the functions
//! defined in it and its diagnostics stay valid for the whole run.

const std = @import("std");

const reportz = @import("reportz");

const Metadata = @import("analysis/Metadata.zig");
const ItemNameBindingPass = @import("analysis/ItemNameBindingPass.zig");
const NameResolutionPass = @import("analysis/NameResolutionPass.zig");
const common = @import("common.zig");
const diagnostics_registry = @import("diagnostics.zig");
const Lexer = @import("Lexer.zig");
const ast = @import("parse/ast.zig");
const Parser = @import("parse/Parser.zig");

// One loaded source file.
pub const Module = struct {
    path: []const u8, // Also the `source_id` of its tree and diagnostics.
    key: []const u8, // Absolute path, so a file imported in different ways is loaded once.
    source: []const u8,
    lexer: Lexer,
    parser: Parser,
    root: usize = undefined, // Set once the file is parsed.
    metadata: ?Metadata = null, // Set once the file is analyzed.
    diagnostic_arena: std.heap.ArenaAllocator, // Analysis diagnostics.
    // Names of this file's own `pub` top-level definitions: what other files import from it.
    // Names it imported itself are not included, so they aren't passed on.
    exports: []const []const u8 = &.{},
    // Files imported by this one, by the ID of their `import` node.
    imports: std.AutoHashMapUnmanaged(usize, *Module) = .empty,

    fn deinit(self: *Module, allocator: std.mem.Allocator) void {
        if (self.metadata) |*metadata| metadata.deinit();
        self.imports.deinit(allocator);
        self.parser.deinit(true);
        self.diagnostic_arena.deinit();
        allocator.free(self.source);
        allocator.free(self.key);
        allocator.free(self.path);
    }
};

allocator: std.mem.Allocator,
modules: std.ArrayListUnmanaged(*Module) = .empty,
// Errors from loading files (lexing, parsing, analysis). Render them with `source_cache`.
diagnostics: std.ArrayListUnmanaged(reportz.reports.Diagnostic) = .empty,
// Sources of all loaded files, for rendering diagnostics.
source_cache: reportz.cache.SourceCache,
// The chain of files being loaded, each importing the next. Used to find import cycles.
loading: std.ArrayListUnmanaged(*Module) = .empty,
// Folders searched for imports, in order, after the importing file's folder. Not owned.
library_paths: []const []const u8 = &.{},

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
    self.loading.deinit(self.allocator);
}

// The file imported by the `import` node `node_id` of `tree`.
// `null` if that import wasn't loaded, which happens for imports that are not at the top level.
pub fn importedModule(self: *const Self, tree: *const ast.Tree, node_id: usize) ?*Module {
    for (self.modules.items) |module| {
        if (&module.parser.tree == tree) return module.imports.get(node_id);
    }
    return null;
}

fn findModule(self: *const Self, key: []const u8) ?*Module {
    for (self.modules.items) |module| {
        if (std.mem.eql(u8, module.key, key)) return module;
    }
    return null;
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
fn addModule(self: *Self, path: []const u8, source: []const u8) anyerror!*Module {
    const owned_path = self.allocator.dupe(u8, path) catch |err| {
        self.allocator.free(source);
        return err;
    };
    const key = std.fs.path.resolve(self.allocator, &.{path}) catch |err| {
        self.allocator.free(owned_path);
        self.allocator.free(source);
        return err;
    };

    const module = self.allocator.create(Module) catch |err| {
        self.allocator.free(key);
        self.allocator.free(owned_path);
        self.allocator.free(source);
        return err;
    };
    module.* = .{
        .path = owned_path,
        .key = key,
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
    const tree = &module.parser.tree;
    module.exports = try exportedNames(tree, module.root);

    // Imported files are loaded before this file is analyzed, which needs their exports.
    try self.loading.append(self.allocator, module);
    try self.loadImports(module);
    _ = self.loading.pop();

    // Name analysis only validates: it reports unknown names before the program runs.
    // The interpreter doesn't read `metadata`; it finds variables by interned name (#120, #187).
    module.metadata = try Metadata.init(self.allocator, tree);
    const metadata = &module.metadata.?;

    // Imported names are known in this file.
    var imports = module.imports.iterator();
    while (imports.next()) |entry| {
        const global = metadata.getScope(Metadata.GLOBAL);
        const import = tree.getNodeUnsafe(entry.key_ptr.*).kind.import;
        if (import.opt_rename) |rename| {
            try global.known_names.put(tree.getNodeUnsafe(rename).kind.identifier, entry.key_ptr.*);
        } else for (entry.value_ptr.*.exports) |name| {
            try global.known_names.put(name, entry.key_ptr.*);
        }
    }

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

// Loads the files imported at the top level of `module`, relative to its directory.
// `anyerror`: loading is recursive (`addModule` <-> `loadImports`), so Zig can't infer the error set.
fn loadImports(self: *Self, module: *Module) anyerror!void {
    const tree = &module.parser.tree;
    for (topLevelStatements(tree, module.root)) |statement_id| {
        const statement = tree.getNodeUnsafe(statement_id);
        if (statement.kind != .import) continue;
        const source_node = tree.getNodeUnsafe(statement.kind.import.source);
        const imported = try self.findImport(module, source_node.kind.string_literal, source_node.span);
        try module.imports.put(self.allocator, statement_id, imported);
    }
}

// Finds and loads the file `import_path` imported by `module`: relative to `module`'s folder,
// then in each of `library_paths`. The first folder containing the file wins.
fn findImport(self: *Self, module: *Module, import_path: []const u8, span: common.Span) anyerror!*Module {
    const arena = module.diagnostic_arena.allocator();
    var folders = std.ArrayList([]const u8).init(arena);
    if (!std.fs.path.isAbsolute(import_path)) {
        try folders.append(std.fs.path.dirname(module.path) orelse "");
        try folders.appendSlice(self.library_paths);
    } else try folders.append("");

    for (folders.items) |folder| {
        const path = try std.fs.path.join(self.allocator, &.{ folder, import_path });
        defer self.allocator.free(path);
        const key = try std.fs.path.resolve(self.allocator, &.{path});
        defer self.allocator.free(key);

        if (self.findModule(key)) |existing| {
            // A file that is still loading imports this one: a cycle.
            for (self.loading.items, 0..) |loading, i| {
                if (loading != existing) continue;
                var chain = std.ArrayList(u8).init(arena);
                for (self.loading.items[i..]) |link| try chain.writer().print("{s} -> ", .{link.path});
                try chain.appendSlice(existing.path);
                return self.report(module, .import_cycle, span, .{chain.items});
            }
            return existing;
        }

        const source = std.fs.cwd().readFileAlloc(self.allocator, path, std.math.maxInt(usize)) catch |err| switch (err) {
            error.FileNotFound => continue, // Try the next folder.
            else => return self.report(module, .import_failed, span, .{ import_path, @errorName(err) }),
        };
        return self.addModule(path, source);
    }

    var searched = std.ArrayList(u8).init(arena);
    try searched.appendSlice("file not found, searched in ");
    for (folders.items, 0..) |folder, i| {
        if (i != 0) try searched.appendSlice(", ");
        try searched.appendSlice(if (folder.len == 0) "." else folder);
    }
    return self.report(module, .import_failed, span, .{ import_path, searched.items });
}

fn report(self: *Self, module: *Module, comptime diagnostic: diagnostics_registry.Analysis, span: common.Span, args: anytype) (error{ ImportCycle, ImportFailed } || std.mem.Allocator.Error) {
    const built = try diagnostics_registry.build(diagnostic, args, module.diagnostic_arena.allocator(), module.path, span);
    try self.diagnostics.append(self.allocator, built);
    return @errorCast(comptime diagnostic.info().err);
}

fn topLevelStatements(tree: *const ast.Tree, root: usize) []const usize {
    const body = tree.getNodeUnsafe(root).kind.module.body;
    return tree.getNodeUnsafe(body).kind.code_block;
}

// Names of the `pub` top-level definitions of a file.
fn exportedNames(tree: *ast.Tree, root: usize) ![]const []const u8 {
    var names = std.ArrayList([]const u8).init(tree.allocator());
    for (tree.getNodeUnsafe(root).kind.module.public) |statement_id| {
        const name_id = switch (tree.getNodeUnsafe(statement_id).kind) {
            .variable => |variable| variable.name,
            .constant => |constant| constant.name,
            .function_def => |function_def| function_def.name,
            .struct_decl => |struct_decl| struct_decl.name,
            .enum_decl => |enum_decl| enum_decl.name,
            .native_function_decl => |native| native.name,
            else => continue,
        };
        try names.append(tree.getNodeUnsafe(name_id).kind.identifier);
    }
    return names.toOwnedSlice();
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
