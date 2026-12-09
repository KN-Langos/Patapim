//! Imports of other files.

const ast = @import("../../parse/ast.zig");
const Program = @import("../../Program.zig");
const Self = @import("../Interpreter.zig");
const runtime = @import("../runtime.zig");

// Evaluates `import "x.brr";` (copies the file's exports here) or `import "x.brr" as x;`.
pub fn evalImport(self: *Self, node_id: usize, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const import = node.kind.import;
    // `Program` loaded the file before the run started.
    const program = self.program orelse return self.report(.import_not_loaded, node.span, .{});
    const imported = program.importedModule(self.tree, node_id) orelse return self.report(.import_not_loaded, node.span, .{});
    const module = try runModule(self, imported);

    if (import.opt_rename) |rename| {
        const symbol = try self.symbolOf(rename);
        if (env.getHere(symbol) != null) return self.report(.import_conflict, node.span, .{self.symbols.name(symbol)});
        try env.define(symbol, .{ .Module = module }, false);
        return .Null;
    }

    for (module.exports) |name| {
        const symbol = try self.intern(name);
        if (env.getHere(symbol) != null or env.types.contains(name)) return self.report(.import_conflict, node.span, .{name});
        // Struct types are kept apart from values.
        if (module.env.types.get(name)) |struct_type| {
            try env.declareType(name, struct_type);
        } else if (module.env.getHere(symbol)) |binding| {
            try env.define(symbol, try self.copyValue(binding.value), binding.is_mutable);
        }
    }
    return .Null;
}

// Runs an imported file in its own top-level scope, the first time it is imported.
fn runModule(self: *Self, module: *const Program.Module) Self.Error!*const runtime.ModuleValue {
    if (self.modules.get(module)) |value| return value;

    // The scope lives for the whole run: the file's functions keep using it.
    const env = try self.allocator.create(runtime.Environment);
    env.* = try runtime.Environment.init(self.allocator, null);
    try self.markCaptured(env);

    const importer_tree = self.tree;
    self.tree = &module.parser.tree;
    defer self.tree = importer_tree;
    _ = self.evalNode(module.root, env) catch |err| switch (err) {
        error.Return => {}, // Top-level `return` ends the imported file.
        else => return err,
    };

    const value = try self.mem_alloc_arena.allocator().create(runtime.ModuleValue);
    value.* = .{ .path = module.path, .env = env, .exports = module.exports };
    try self.modules.put(self.allocator, module, value);
    return value;
}
