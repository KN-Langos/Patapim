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
pub const evalFunctionDefinition = functions.evalFunctionDefinition;
pub const evalFunctionCall = functions.evalFunctionCall;
pub const evalNativeFunctionDeclaration = functions.evalNativeFunctionDeclaration;
pub const evalStructDeclaration = structs.evalStructDeclaration;
pub const evalEnumDeclaration = structs.evalEnumDeclaration;
pub const evalStructLiteral = structs.evalStructLiteral;
pub const evalMemberAccess = structs.evalMemberAccess;
pub const evalArrayLiteral = collections.evalArrayLiteral;
pub const evalTuple = collections.evalTuple;
pub const evalIndexedAccess = collections.evalIndexedAccess;
pub const evalImport = imports.evalImport;

allocator: std.mem.Allocator,
// The tree (file) being evaluated. Calling a function switches to the function's tree,
// so its body runs, and reports diagnostics, in the file it was defined in.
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
// Number of loops enclosing the code being evaluated in the current function.
// Used to reject `break` and `continue` outside of a loop.
loop_depth: usize = 0,
// Where `print` and `println` write. Null means stdout.
output: ?std.io.AnyWriter = null,
// The loaded files, needed to run imports. Null if the program has no imports.
program: ?*const Program = null,
// Imported files that already ran, so each runs only once.
modules: std.AutoHashMapUnmanaged(*const Program.Module, runtime.ModuleValue) = .empty,

pub const Self = @This();
const LOG = std.log.scoped(.interpreter);

// Initializes the interpreter with the given AST tree and global environment.
// The global environment is used to store variables and their values.
pub fn init(allocator: std.mem.Allocator, tree: *const ast.Tree) !Self {
    const global_environment = try runtime.Environment.init(allocator, null, true);

    return Self{
        .allocator = allocator,
        .tree = tree,
        .global_env = global_environment,
        .diagnostic_arena = .init(allocator),
        .diagnostic_log = .init(allocator),
        .mem_alloc_arena = std.heap.ArenaAllocator.init(allocator),
        .captured_envs = .init(allocator),
    };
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
    self.mem_alloc_arena.deinit();
}

// Looks a name up in the scope chain, then among the built-in functions.
pub fn lookup(env: *const runtime.Environment, name: []const u8) ?runtime.RuntimeValue {
    if (env.get(name)) |value| return value;
    if (intrinsics.builtins.get(name)) |builtin| return .{ .IntrinsicFunction = builtin };
    return null;
}

// Creates a new scope. Pair it with `releaseEnv` when the scope ends.
pub fn newEnv(self: *Self, parent: *runtime.Environment) Self.Error!*runtime.Environment {
    const env = try self.allocator.create(runtime.Environment);
    env.* = try runtime.Environment.init(self.allocator, parent, false);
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

    var it = self.global_env.values.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const value = entry.value_ptr.*;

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
    _ = self.evalNode(self.tree, root_id, &self.global_env) catch |err| switch (err) {
        error.Return => {}, // Top-level `return` ends the program.
        else => return err,
    };
}

// Evaluates a node in the AST tree.
// It dispatches the evaluation to the appropriate handler based on the node type.
// The node can be a module, code block, expression, or variable declaration.
pub fn evalNode(self: *Self, tree: *const ast.Tree, node_id: usize, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const node = try self.getNode(tree, node_id, common.Span{ .start = node_id, .end = node_id + 1 });

    return switch (node.kind) {
        .module => |module| {
            // Evaluate the module, which is the root of the AST.
            var result: runtime.RuntimeValue = .Null;
            result = try self.evalNode(tree, module.body, env);
            return result;
        },
        .code_block => |code_block| {
            // Evaluate the code block, which is a sequence of statements.
            var block_env = env;

            var heap_env: ?*runtime.Environment = null;
            if (!env.is_top_level) {
                heap_env = try self.newEnv(env);
                block_env = heap_env.?;
            }
            env.is_top_level = false;

            defer if (heap_env) |e| self.releaseEnv(e);

            for (code_block) |stmt_id| {
                _ = try self.evalNode(tree, stmt_id, block_env);
            }
            return runtime.RuntimeValue.Null;
        },
        .array_literal => evalArrayLiteral(self, tree, node, env),
        .indexed_access => evalIndexedAccess(self, tree, node, env),
        .member_access => self.evalMemberAccess(tree, node, env),
        .integer_literal => runtime.RuntimeValue{ .Integer = @intCast(node.kind.integer_literal) },
        .float_literal => runtime.RuntimeValue{ .Float = node.kind.float_literal },
        .boolean_literal => runtime.RuntimeValue{ .Boolean = node.kind.boolean_literal },
        .null_literal => .Null,
        .string_literal => runtime.RuntimeValue{ .String = node.kind.string_literal },
        .identifier => |identifier| {
            const value = lookup(env, identifier) orelse return self.report(.identifier_not_found, node.span, .{identifier});
            return value;
        },
        .assignment => try self.evalAssignment(tree, node, env),
        .binary_operator => try self.evalBinaryExpr(tree, node, env),
        .unary_operator => try self.evalUnaryExpr(tree, node, env),
        .expression_group => |group| {
            // Evaluate the expression inside the group.
            return try self.evalNode(tree, group.expression, env);
        },
        .expr_stmt => |expr_stmt| {
            // Evaluate the expression statement.
            return try self.evalNode(tree, expr_stmt, env);
        },
        .variable_ref => |variable_ref| {
            const name = try self.getIdentifierName(tree, variable_ref);

            // Evaluate the variable reference.
            const value = lookup(env, name) orelse return self.report(.identifier_not_found, node.span, .{name});
            return value;
        },
        .tuple => self.evalTuple(tree, node, env),
        .variable => |variable| {
            // Evaluate the variable declaration.
            const value = try self.copyValue(try self.evalNode(tree, variable.expression, env));

            const name = try self.getIdentifierName(tree, variable.name);

            try env.define(name, value, true);
            return value;
        },
        .constant => |constant| {
            // Evaluate the constant declaration.
            const value = try self.copyValue(try self.evalNode(tree, constant.expression, env));

            const name = try self.getIdentifierName(tree, constant.name);

            try env.define(name, value, false);
            return value;
        },
        .function_def => self.evalFunctionDefinition(tree, node, env),
        .native_function_decl => self.evalNativeFunctionDeclaration(tree, node, env),
        .function_call => return try self.evalFunctionCall(tree, node, env),
        .conditional => return try self.evalConditional(tree, node, env),
        .switch_statement => return try self.evalSwitch(tree, node, env),
        .closure => return try self.evalClosure(tree, node, env),
        .loop => return try self.evalLoop(tree, node, env),
        .while_loop => return try self.evalWhile(tree, node, env),
        .for_loop => return try self.evalForLoop(tree, node, env),
        .break_stmt, .continue_stmt => {
            const keyword = if (node.kind == .break_stmt) "break" else "continue";
            if (self.loop_depth == 0) return self.report(.break_outside_loop, node.span, .{keyword});
            return if (node.kind == .break_stmt) error.Break else error.Continue;
        },
        .return_stmt => |returnStmt| {
            self.return_value = if (returnStmt.value) |value_id|
                try self.evalNode(tree, value_id, env)
            else
                .Null;
            return error.Return;
        },
        .inline_conditional => return try self.evalInlineConditional(tree, node, env),
        .struct_decl => return try self.evalStructDeclaration(tree, node, env),
        .enum_decl => self.evalEnumDeclaration(tree, node, env),
        .struct_literal => self.evalStructLiteral(tree, node, env),
        .import => self.evalImport(tree, node_id, node, env),
        else => {
            LOG.warn("Unsupported node type: {s}", .{@tagName(node.kind)});

            return self.report(.unsupported_node, node.span, .{@tagName(node.kind)});
        },
    };
}

pub fn evalAssignment(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) !runtime.RuntimeValue {
    const assignment = node.kind.assignment;
    const name_node = tree.getNode(assignment.target) orelse return self.report(.node_not_found, node.span, .{assignment.target});

    const value = try self.copyValue(try self.evalNode(tree, assignment.value, env));

    const name = switch (name_node.kind) {
        .identifier => try self.getIdentifierName(tree, assignment.target),
        .variable_ref => try self.getIdentifierName(tree, name_node.kind.variable_ref),
        .indexed_access => {
            const index = try evalNode(self, tree, name_node.kind.indexed_access.index, env);
            const array = try evalNode(self, tree, name_node.kind.indexed_access.target, env);

            if (array == .String) {
                return self.report(.string_immutable, node.span, .{});
            }
            if (array != .Array) {
                return self.report(.not_indexable, node.span, .{@tagName(array)});
            }
            if (index != .Integer) {
                return self.report(.index_not_integer, node.span, .{@tagName(index)});
            }

            if (index.Integer < 0 or index.Integer >= array.Array.items.len) {
                return self.report(.index_out_of_bounds, node.span, .{index.Integer});
            }
            const array_index: usize = @intCast(index.Integer);

            array.Array.items[array_index] = value;
            // break early to skip changes in environment
            return value;
        },
        .member_access => {
            if (try self.rootBinding(tree, assignment.target, env)) |root| {
                if (!root.binding.is_mutable) {
                    return self.report(.assign_to_immutable, node.span, .{root.name});
                }
            }
            var target = try self.evalNode(tree, name_node.kind.member_access.target, env);

            const member = try self.getNode(tree, name_node.kind.member_access.member, node.span);
            const member_name = if (member.kind == .identifier) member.kind.identifier else "member";

            if (target != .Struct) {
                return self.report(.member_access_on_non_struct, node.span, .{ member_name, @tagName(target) });
            }
            if (!target.Struct.fields.contains(member_name)) {
                return self.report(.unknown_struct_field, node.span, .{ member_name, target.Struct.typeName() });
            }
            try target.Struct.fields.put(member_name, value);
            return value;
        },
        else => return self.report(.invalid_assignment_target, name_node.span, .{@tagName(name_node.kind)}),
    };

    try env.set(name, value);

    // Return the assigned value.
    return value;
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
pub fn rootBinding(self: *Self, tree: *const ast.Tree, node_id: usize, env: *runtime.Environment) Self.Error!?struct { name: []const u8, binding: *runtime.VariableBinding } {
    var node = try self.getNode(tree, node_id, .{ .start = node_id, .end = node_id + 1 });
    while (node.kind == .member_access) node = try self.getNode(tree, node.kind.member_access.target, node.span);
    if (node.kind != .variable_ref) return null;

    const name = try self.getIdentifierName(tree, node.kind.variable_ref);
    const binding = env.getBinding(name) orelse return null;
    return .{ .name = name, .binding = binding };
}

// Gets the identifier name from the AST tree for a given node ID.
// This function retrieves the identifier node and checks if it is of the correct type.
pub fn getIdentifierName(self: *Self, tree: *const ast.Tree, node_id: usize) Self.Error![]const u8 {
    const identifier_node = tree.getNode(node_id) orelse return self.report(.identifier_node_not_found, common.Span{ .start = node_id, .end = node_id + 1 }, .{node_id});

    const identifier = switch (identifier_node.kind) {
        .identifier => identifier_node.kind.identifier,
        else => return self.report(.name_not_identifier, identifier_node.span, .{@tagName(identifier_node.kind)}),
    };

    return identifier;
}

pub fn getNode(self: *Self, tree: *const ast.Tree, node_id: usize, span: common.Span) Self.Error!ast.Node {
    const node_value = tree.getNode(node_id) orelse return self.report(.node_not_found, span, .{node_id});

    return node_value;
}
