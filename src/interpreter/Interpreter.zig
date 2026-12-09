const std = @import("std");

const reportz = @import("reportz");

const common = @import("../common.zig");
const diagnostics = @import("../diagnostics.zig");
const ast = @import("../parse/ast.zig");
const Program = @import("../Program.zig");
const intrinsics = @import("intrinsics.zig");
const runtime = @import("runtime.zig");

// Evaluation is split by topic into `eval/`. These aliases keep `self.evalX(...)` working.
const operators = @import("eval/operators.zig");
const control_flow = @import("eval/control_flow.zig");
const functions = @import("eval/functions.zig");
const structs = @import("eval/structs.zig");
const collections = @import("eval/collections.zig");
const imports = @import("eval/imports.zig");
pub const evalBinaryExpr = operators.evalBinaryExpr;
pub const evalUnaryExpr = operators.evalUnaryExpr;
pub const isTruthy = operators.isTruthy;
pub const evalConditional = control_flow.evalConditional;
pub const evalSwitch = control_flow.evalSwitch;
pub const evalClosure = functions.evalClosure;
pub const evalInlineConditional = control_flow.evalInlineConditional;
pub const evalLoop = control_flow.evalLoop;
pub const evalWhile = control_flow.evalWhile;
pub const evalForLoop = control_flow.evalForLoop;
pub const evalTryCatch = control_flow.evalTryCatch;
pub const evalThrow = control_flow.evalThrow;
pub const evalFunctionDefinition = functions.evalFunctionDefinition;
pub const evalFunctionCall = functions.evalFunctionCall;
pub const callValue = functions.callValue;
pub const evalNativeFunctionDeclaration = functions.evalNativeFunctionDeclaration;
pub const evalStructDeclaration = structs.evalStructDeclaration;
pub const evalEnumDeclaration = structs.evalEnumDeclaration;
pub const evalStructLiteral = structs.evalStructLiteral;
pub const evalMemberAccess = structs.evalMemberAccess;
pub const evalArrayLiteral = collections.evalArrayLiteral;
pub const evalTuple = collections.evalTuple;
pub const evalMapLiteral = collections.evalMapLiteral;
pub const evalIndexedAccess = collections.evalIndexedAccess;
pub const evalImport = imports.evalImport;

allocator: std.mem.Allocator,
// The tree (file) being evaluated. Calling a function switches to the function's tree,
// so its body runs, and reports diagnostics, in the file it was defined in.
// Every tree the interpreter runs must outlive it: symbols are cached per tree (`tree_symbols`).
tree: *const ast.Tree,
global_env: runtime.Environment,
// Runtime values (arrays, strings, tuples, ...) live here for the whole run,
// so they can safely outlive the scope that created them.
mem_alloc_arena: std.heap.ArenaAllocator,
// Environments captured by functions or struct types, freed in `deinit`.
// All other environments are freed as soon as their scope ends (see `releaseEnv`).
// Without a garbage collector this list only grows, e.g. a function defined
// inside a loop body keeps one environment per iteration alive.
captured_envs: std.ArrayList(*runtime.Environment),

// Diagnostics for logging errors.
// These are untouched until the error occurs.
diagnostic_arena: std.heap.ArenaAllocator,
diagnostic_log: std.ArrayList(reportz.reports.Diagnostic),

// Control flow (`break`, `continue`, `return`) is propagated as Zig errors
// (`error.Break`, `error.Continue`, `error.Return`) up the call stack.
// Loops catch `Break` and `Continue`, function calls catch `Return`.
// The returned value is stored here while `error.Return` propagates.
return_value: runtime.RuntimeValue = .Null,
// The value of the last `throw`, until a `catch` takes it (#170).
thrown: ?runtime.RuntimeValue = null,
// Number of loops enclosing the code being evaluated in the current function.
// Used to reject `break` and `continue` outside of a loop.
loop_depth: usize = 0,
// Number of Patapim function calls in progress, and its limit. Each call uses the native stack,
// so the limit must fit in the executable's stack size (see `build.zig`).
call_depth: usize = 0,
max_call_depth: usize = 2000,
// Where `print` and `println` write. Null means stdout.
output: ?std.io.AnyWriter = null,
// Where `input` reads. Null means stdin.
input: ?std.io.AnyReader = null,
// The loaded files, needed to run imports. Null if the program has no imports.
program: ?*const Program = null,
// Imported files that already ran, so each runs only once.
modules: std.AutoHashMapUnmanaged(*const Program.Module, *const runtime.ModuleValue) = .empty,
// Interned variable names (#187), and for each tree the symbol of each identifier node,
// filled in when the identifier is first evaluated. `no_symbol` marks one not seen yet.
symbols: runtime.Symbols = .{},
tree_symbols: std.AutoHashMapUnmanaged(*const ast.Tree, []runtime.Symbol) = .empty,
// The entry of `tree_symbols` for `symbols_tree`, which is `tree` unless the tree just changed.
symbols_tree: ?*const ast.Tree = null,
node_symbols: []runtime.Symbol = &.{},
this_symbol: runtime.Symbol = undefined,

const no_symbol = std.math.maxInt(runtime.Symbol);

pub const Self = @This();
const LOG = std.log.scoped(.interpreter);

// Initializes the interpreter with the given AST tree and global environment.
// The global environment is used to store variables and their values.
pub fn init(allocator: std.mem.Allocator, tree: *const ast.Tree) !Self {
    const global_environment = try runtime.Environment.init(allocator, null);

    var self = Self{
        .allocator = allocator,
        .tree = tree,
        .global_env = global_environment,
        .diagnostic_arena = .init(allocator),
        .diagnostic_log = .init(allocator),
        .mem_alloc_arena = std.heap.ArenaAllocator.init(allocator),
        .captured_envs = .init(allocator),
    };
    self.this_symbol = try self.intern("this");
    return self;
}

// Deinitializes the interpreter, freeing up resources.
// This includes deinitializing the global environment and diagnostic log.
// It should be called when the interpreter is no longer needed.
// It is important to call this to prevent memory leaks.
pub fn deinit(self: *Self) void {
    self.diagnostic_log.deinit();
    self.diagnostic_arena.deinit();
    self.global_env.deinit();
    for (self.captured_envs.items) |env| self.destroyEnv(env);
    self.captured_envs.deinit();
    self.modules.deinit(self.allocator);
    var symbol_lists = self.tree_symbols.valueIterator();
    while (symbol_lists.next()) |list| self.allocator.free(list.*);
    self.tree_symbols.deinit(self.allocator);
    self.symbols.deinit(self.allocator);
    self.mem_alloc_arena.deinit();
}

pub fn intern(self: *Self, name: []const u8) Self.Error!runtime.Symbol {
    return self.symbols.intern(self.allocator, name);
}

// The symbol of the identifier node `node_id` in the current tree.
pub fn symbolOf(self: *Self, node_id: usize) Self.Error!runtime.Symbol {
    if (self.symbols_tree != self.tree or node_id >= self.node_symbols.len) try self.loadTreeSymbols();
    const symbol = self.node_symbols[node_id];
    if (symbol != no_symbol) return symbol;
    const interned = try self.intern(try self.getIdentifierName(node_id));
    self.node_symbols[node_id] = interned;
    return interned;
}

// Switches `node_symbols` to the current tree, making room for all of its nodes.
fn loadTreeSymbols(self: *Self) Self.Error!void {
    const len = self.tree.nodes.items.len;
    const entry = try self.tree_symbols.getOrPut(self.allocator, self.tree);
    if (!entry.found_existing) entry.value_ptr.* = &.{};
    if (entry.value_ptr.len < len) {
        const old_len = entry.value_ptr.len;
        entry.value_ptr.* = try self.allocator.realloc(entry.value_ptr.*, len);
        @memset(entry.value_ptr.*[old_len..], no_symbol);
    }
    self.symbols_tree = self.tree;
    self.node_symbols = entry.value_ptr.*;
}

// The value of the global variable `name`, if it exists.
pub fn getGlobal(self: *Self, name: []const u8) ?runtime.RuntimeValue {
    return self.global_env.get(self.symbols.find(name) orelse return null);
}

// Looks a name up in the scope chain, then among the built-in functions.
pub fn lookup(self: *Self, env: *runtime.Environment, symbol: runtime.Symbol) ?runtime.RuntimeValue {
    if (env.get(symbol)) |value| return value;
    if (intrinsics.builtins.getIndex(self.symbols.name(symbol))) |i| return .{ .IntrinsicFunction = &intrinsics.builtins.values()[i] };
    return null;
}

// Creates a new scope. Pair it with `releaseEnv` when the scope ends.
pub fn newEnv(self: *Self, parent: *runtime.Environment) Self.Error!*runtime.Environment {
    const env = try self.allocator.create(runtime.Environment);
    env.* = try runtime.Environment.init(self.allocator, parent);
    return env;
}

// Frees a scope created by `newEnv`, unless something captured it.
pub fn releaseEnv(self: *Self, env: *runtime.Environment) void {
    if (!env.captured) self.destroyEnv(env);
}

fn destroyEnv(self: *Self, env: *runtime.Environment) void {
    env.deinit();
    self.allocator.destroy(env);
}

// Marks `env` and all of its parents as captured, so they outlive their scopes.
// Ownership moves to `captured_envs`.
pub fn markCaptured(self: *Self, env: *runtime.Environment) Self.Error!void {
    var current: ?*runtime.Environment = env;
    while (current) |e| : (current = e.parent) {
        // Parents of a captured environment are already captured.
        if (e.captured or e == &self.global_env) return;
        try self.captured_envs.append(e);
        e.captured = true;
    }
}

// Prints debug information about the interpreter's state.
// This includes the contents of the global environment, such as variable names and their values.
// It is useful for debugging purposes to see the current state of the interpreter.
pub fn printDebugInfo(self: *Self) !void {
    std.debug.print("\n\n---< Debug Info >---\n\n", .{});

    for (self.global_env.entries.items) |entry| {
        const key = self.symbols.name(entry.symbol);
        const value = entry.binding;

        // Optional: if `toString` allocates memory, remember to free it
        const value_str = try value.value.toString(self.allocator);
        std.debug.print("Entry: {s} = {s}\n", .{ key, value_str });
        self.allocator.free(value_str);
    }
}

// Error types used in the interpreter.
pub const Error = error{
    InvalidNodeId,
    UnsupportedNodeType,
    RuntimeError,
    InvalidTypeForBinaryOperation,
    DivisionByZero,
    WrongArgumentForSpread,
    IndexOutOfBounds,
    IndexNotAnInteger,
    NativeFunctionLoadError,
    InvalidTypeForRange,
    OutputError,
    InputError,
    // Control flow, see `return_value`.
    Break,
    Continue,
    Return,
} || runtime.Error || std.DynLib.Error || std.mem.Allocator.Error;

// Reports a diagnostic from `src/diagnostics.zig` at `span`, formatting its message with `args`.
// It appends the diagnostic to the log and returns the diagnostic's error.
pub fn report(self: *Self, comptime diagnostic: diagnostics.Interpreter, span: common.Span, args: anytype) Self.Error {
    @branchHint(.cold);

    const built = try diagnostics.build(diagnostic, args, self.diagnostic_arena.allocator(), self.tree.source_id, span);
    try self.diagnostic_log.append(built);
    return @errorCast(comptime diagnostic.info().err);
}

// Interprets the AST tree starting from the root node.
// It evaluates the nodes in the tree and executes the corresponding actions.
// The global environment is used to store variable bindings and their values.
pub fn interpret(self: *Self, root_id: usize) !void {
    _ = self.evalNode(root_id, &self.global_env) catch |err| switch (err) {
        error.Return => {}, // Top-level `return` ends the program.
        else => return err,
    };
}

// Evaluates a node in the AST self.tree. It runs for every node, so it stays a small dispatcher (#193):
// - handlers get the node id (see `byId`), not a 64-byte copy of the node per call site;
// - handlers that are rarely hot (declarations, loops, ...) are never inlined here.
pub fn evalNode(self: *Self, node_id: usize, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const node = try self.getNode(node_id, common.Span{ .start = node_id, .end = node_id + 1 });

    return switch (node.kind) {
        .integer_literal => |value| .{ .Integer = @intCast(value) },
        .float_literal => |value| .{ .Float = value },
        .boolean_literal => |value| .{ .Boolean = value },
        .null_literal => .Null,
        .string_literal => |value| .{ .String = value },
        .expression_group => |group| self.evalNode(group.expression, env),
        .expr_stmt => |expr_stmt| self.evalNode(expr_stmt, env),
        .identifier => evalVariableRef(self, node_id, node.span, env),
        .variable_ref => |variable_ref| evalVariableRef(self, variable_ref, node.span, env),
        .module => |module| @call(.never_inline, evalModule, .{ self, module, node.span, env }),
        .code_block => |code_block| @call(.never_inline, evalBlock, .{ self, code_block, env }),
        .variable => |variable| @call(.never_inline, evalDeclaration, .{ self, variable.name, variable.expression, true, env }),
        .constant => |constant| @call(.never_inline, evalDeclaration, .{ self, constant.name, constant.expression, false, env }),
        .array_literal => @call(.never_inline, byId(evalArrayLiteral), .{ self, node_id, env }),
        .map_literal => @call(.never_inline, byId(evalMapLiteral), .{ self, node_id, env }),
        .indexed_access => byId(evalIndexedAccess)(self, node_id, env),
        .member_access => byId(evalMemberAccess)(self, node_id, env),
        .assignment => byId(evalAssignment)(self, node_id, env),
        .binary_operator => byId(evalBinaryExpr)(self, node_id, env),
        .unary_operator => byId(evalUnaryExpr)(self, node_id, env),
        .tuple => @call(.never_inline, byId(evalTuple), .{ self, node_id, env }),
        .function_def => @call(.never_inline, byId(evalFunctionDefinition), .{ self, node_id, env }),
        .native_function_decl => @call(.never_inline, byId(evalNativeFunctionDeclaration), .{ self, node_id, env }),
        .function_call => byId(evalFunctionCall)(self, node_id, env),
        .conditional => byId(evalConditional)(self, node_id, env),
        .switch_statement => @call(.never_inline, byId(evalSwitch), .{ self, node_id, env }),
        .closure => @call(.never_inline, byId(evalClosure), .{ self, node_id, env }),
        .loop => @call(.never_inline, byId(evalLoop), .{ self, node_id, env }),
        .while_loop => @call(.never_inline, byId(evalWhile), .{ self, node_id, env }),
        .for_loop => @call(.never_inline, byId(evalForLoop), .{ self, node_id, env }),
        .try_catch => @call(.never_inline, byId(evalTryCatch), .{ self, node_id, env }),
        .throw_stmt => @call(.never_inline, byId(evalThrow), .{ self, node_id, env }),
        .inline_conditional => byId(evalInlineConditional)(self, node_id, env),
        .struct_decl => @call(.never_inline, byId(evalStructDeclaration), .{ self, node_id, env }),
        .enum_decl => @call(.never_inline, byId(evalEnumDeclaration), .{ self, node_id, env }),
        .struct_literal => @call(.never_inline, byId(evalStructLiteral), .{ self, node_id, env }),
        .import => @call(.never_inline, evalImport, .{ self, node_id, node, env }),
        .break_stmt, .continue_stmt, .return_stmt => byId(evalJump)(self, node_id, env),
        else => @call(.never_inline, evalUnsupported, .{ self, node }),
    };
}

// Wraps `handler(self, node, env)` so that `evalNode` passes only the node id: passing the node
// by value made a copy of it per call site, which cost up to ~20% in arithmetic-heavy loops.
fn byId(comptime handler: fn (*Self, ast.Node, *runtime.Environment) Self.Error!runtime.RuntimeValue) fn (*Self, usize, *runtime.Environment) Self.Error!runtime.RuntimeValue {
    return struct {
        fn call(self: *Self, node_id: usize, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
            return handler(self, self.tree.getNodeUnsafe(node_id), env);
        }
    }.call;
}

// A variable's value. `name_id` is its identifier node.
fn evalVariableRef(self: *Self, name_id: usize, span: common.Span, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const symbol = try self.symbolOf(name_id);
    return self.lookup(env, symbol) orelse self.report(.identifier_not_found, span, .{self.symbols.name(symbol)});
}

// A file's top-level statements run directly in `env`, its top-level scope.
fn evalModule(self: *Self, module: ast.Module, span: common.Span, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const body = try self.getNode(module.body, span);
    for (body.kind.code_block) |stmt_id| {
        _ = try self.evalNode(stmt_id, env);
    }
    return .Null;
}

fn evalBlock(self: *Self, statements: []const usize, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    // A block has its own scope only if it declares something. Most loop and `if` bodies
    // don't, and running them in the enclosing scope saves an allocation per run (#186).
    const block_env = if (self.declaresNames(statements)) try self.newEnv(env) else env;
    defer if (block_env != env) self.releaseEnv(block_env);

    for (statements) |stmt_id| {
        _ = try self.evalNode(stmt_id, block_env);
    }
    return .Null;
}

// `brr name = expression;` or `const name = expression;`.
fn evalDeclaration(self: *Self, name: usize, expression: usize, is_mutable: bool, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const value = try self.copyValue(try self.evalNode(expression, env));
    try self.define(env, try self.symbolOf(name), value, is_mutable, self.tree.getNodeUnsafe(name).span);
    return value;
}

// `break`, `continue` and `return`, propagated as errors (see `return_value`).
fn evalJump(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    switch (node.kind) {
        .return_stmt => |return_stmt| {
            self.return_value = if (return_stmt.value) |value_id| try self.evalNode(value_id, env) else .Null;
            return error.Return;
        },
        else => {
            const keyword = if (node.kind == .break_stmt) "break" else "continue";
            if (self.loop_depth == 0) return self.report(.break_outside_loop, node.span, .{keyword});
            return if (node.kind == .break_stmt) error.Break else error.Continue;
        },
    }
}

fn evalUnsupported(self: *Self, node: ast.Node) Self.Error!runtime.RuntimeValue {
    LOG.warn("Unsupported node type: {s}", .{@tagName(node.kind)});
    return self.report(.unsupported_node, node.span, .{@tagName(node.kind)});
}

pub fn evalAssignment(self: *Self, node: ast.Node, env: *runtime.Environment) !runtime.RuntimeValue {
    const assignment = node.kind.assignment;
    const value = try self.copyValue(try self.evalNode(assignment.value, env));
    try self.assign(assignment.target, value, node.span, env);
    return value;
}

// Stores `value` in the target `target_id`: a variable, struct field, array element or map entry.
// Errors are reported at `span`.
pub fn assign(self: *Self, target_id: usize, value: runtime.RuntimeValue, span: common.Span, env: *runtime.Environment) Self.Error!void {
    const name_node = self.tree.getNode(target_id) orelse return self.report(.node_not_found, span, .{target_id});

    const symbol = switch (name_node.kind) {
        .identifier => try self.symbolOf(target_id),
        .variable_ref => try self.symbolOf(name_node.kind.variable_ref),
        .indexed_access => {
            const index = try evalNode(self, name_node.kind.indexed_access.index, env);
            const array = try evalNode(self, name_node.kind.indexed_access.target, env);

            if (array == .String) {
                return self.report(.string_immutable, span, .{});
            }
            if (array == .Map) {
                try array.Map.put(try intrinsics.mapKey(self, span, index), value);
                return;
            }
            if (array != .Array) {
                return self.report(.not_indexable, span, .{@tagName(array)});
            }
            if (index != .Integer) {
                return self.report(.index_not_integer, span, .{@tagName(index)});
            }

            if (index.Integer < 0 or index.Integer >= array.Array.items.len) {
                return self.report(.index_out_of_bounds, span, .{index.Integer});
            }
            const array_index: usize = @intCast(index.Integer);

            array.Array.items[array_index] = value;
            // break early to skip changes in environment
            return;
        },
        .member_access => {
            if (try self.rootBinding(target_id, env)) |root| {
                if (!root.binding.is_mutable) {
                    return self.report(.assign_to_immutable, span, .{root.name});
                }
            }
            var target = try self.evalNode(name_node.kind.member_access.target, env);

            const member = try self.getNode(name_node.kind.member_access.member, span);
            const member_name = if (member.kind == .identifier) member.kind.identifier else "member";

            if (target != .Struct) {
                return self.report(.member_access_on_non_struct, span, .{ member_name, @tagName(target) });
            }
            if (!target.Struct.fields.contains(member_name)) {
                return self.report(.unknown_struct_field, span, .{ member_name, target.Struct.typeName() });
            }
            try target.Struct.fields.put(member_name, value);
            return;
        },
        else => return self.report(.invalid_assignment_target, name_node.span, .{@tagName(name_node.kind)}),
    };

    env.set(symbol, value) catch |err| switch (err) {
        error.CannotModifyImmutableVariable => return self.report(.assign_to_immutable, span, .{self.symbols.name(symbol)}),
        error.UndeclaredVariable => return self.report(.identifier_not_found, span, .{self.symbols.name(symbol)}),
        else => return err,
    };
}

// Defines `symbol` in `env`. Declaring a name twice in the same scope is reported at `span`.
pub fn define(self: *Self, env: *runtime.Environment, symbol: runtime.Symbol, value: runtime.RuntimeValue, is_mutable: bool, span: common.Span) Self.Error!void {
    env.define(symbol, value, is_mutable) catch |err| switch (err) {
        error.VariableAlreadyDeclared => return self.report(.already_declared, span, .{self.symbols.name(symbol)}),
        else => return err,
    };
}

// Whether any of `statements` declares a name in the scope it runs in.
fn declaresNames(self: *const Self, statements: []const usize) bool {
    for (statements) |statement| switch (self.tree.getNodeUnsafe(statement).kind) {
        .variable, .constant, .function_def, .struct_decl, .enum_decl, .native_function_decl, .import => return true,
        else => {},
    };
    return false;
}

// Structs are values: anything that stores a value (a variable, argument, field,
// array element, ...) stores a copy made here. Nested structs are copied too;
// other values, including arrays, are shared.
pub fn copyValue(self: *Self, value: runtime.RuntimeValue) Self.Error!runtime.RuntimeValue {
    if (value != .Struct) return value;

    const fields = try self.mem_alloc_arena.allocator().create(std.StringHashMap(runtime.RuntimeValue));
    fields.* = try value.Struct.fields.clone();
    var field_values = fields.valueIterator();
    while (field_values.next()) |field| field.* = try self.copyValue(field.*);

    return .{ .Struct = .{ .type = value.Struct.type, .fields = fields } };
}

// The variable a struct field path starts from, e.g. `p` for `p.a.b`.
// `null` if the path starts from something else, like an array element or a call:
// arrays are references, so their elements are always mutable.
pub fn rootBinding(self: *Self, node_id: usize, env: *runtime.Environment) Self.Error!?struct { name: []const u8, binding: *runtime.VariableBinding } {
    var node = try self.getNode(node_id, .{ .start = node_id, .end = node_id + 1 });
    while (node.kind == .member_access) node = try self.getNode(node.kind.member_access.target, node.span);
    if (node.kind != .variable_ref) return null;

    const symbol = try self.symbolOf(node.kind.variable_ref);
    const binding = env.getBinding(symbol) orelse return null;
    return .{ .name = self.symbols.name(symbol), .binding = binding };
}

// Gets the identifier name from the AST tree for a given node ID.
// This function retrieves the identifier node and checks if it is of the correct type.
pub fn getIdentifierName(self: *Self, node_id: usize) Self.Error![]const u8 {
    const identifier_node = self.tree.getNode(node_id) orelse return self.report(.identifier_node_not_found, common.Span{ .start = node_id, .end = node_id + 1 }, .{node_id});

    const identifier = switch (identifier_node.kind) {
        .identifier => identifier_node.kind.identifier,
        else => return self.report(.name_not_identifier, identifier_node.span, .{@tagName(identifier_node.kind)}),
    };

    return identifier;
}

pub fn getNode(self: *Self, node_id: usize, span: common.Span) Self.Error!ast.Node {
    const node_value = self.tree.getNode(node_id) orelse return self.report(.node_not_found, span, .{node_id});

    return node_value;
}
