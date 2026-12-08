//! Function definitions, calls and native functions.

const std = @import("std");

const ast = @import("../../parse/ast.zig");
const Self = @import("../Interpreter.zig");
const runtime = @import("../runtime.zig");

// A function value with `parameters` (`parameter` nodes) and `body`, run in `env` when called.
// The caller keeps `env` alive.
pub fn makeFunctionValue(self: *Self, tree: *const ast.Tree, parameters: []const usize, body: usize, env: *runtime.Environment) Self.Error!runtime.FunctionValue {
    const param_names = try self.mem_alloc_arena.allocator().alloc([]const u8, parameters.len);
    for (parameters, param_names) |param, *name| {
        name.* = try self.getIdentifierName(tree, tree.getNodeUnsafe(param).kind.parameter.name);
    }
    return .{
        .parameters = param_names,
        .body_id = body,
        .environment = env,
        .tree = self.tree,
    };
}

// Evaluates a closure, `(a, b) -> { ... }`, to a function that keeps using the scope it was created in.
pub fn evalClosure(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const closure = node.kind.closure;
    try self.markCaptured(env);
    return .{ .Function = try makeFunctionValue(self, tree, closure.parameters, closure.body, env) };
}

// Evaluates a function definition and defines the function in `env`.
pub fn evalFunctionDefinition(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const function_def = node.kind.function_def;
    // Evaluate the function definition.
    const func_name = try self.getIdentifierName(tree, function_def.name);

    // The function keeps its defining scope alive.
    try self.markCaptured(env);
    const function_value = try makeFunctionValue(self, tree, function_def.parameters, function_def.body, env);

    // Define the function in the environment.
    try env.define(func_name, .{ .Function = function_value }, true);
    return .{ .Function = function_value };
}

pub fn evalFunctionCall(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const func_call = node.kind.function_call;
    const func_value = try self.evalNode(tree, func_call.target, env);
    var result: runtime.RuntimeValue = .Null;

    switch (func_value) {
        .Function => |fun| {
            if (fun.parameters.len != func_call.arguments.len) {
                return self.report(.argument_count_mismatch, node.span, .{ fun.parameters.len, func_call.arguments.len });
            }

            const func_env = try self.newEnv(fun.environment);
            defer self.releaseEnv(func_env);

            for (fun.parameters, 0..) |param_name, i| {
                const arg = try self.copyValue(try self.evalNode(tree, func_call.arguments[i], env));
                try func_env.define(param_name, arg, true);
            }
            if (fun.this) |this|
                try func_env.define("this", this.value(), fun.this_mutable);

            // Loops of the caller don't enclose the function body.
            const caller_loop_depth = self.loop_depth;
            self.loop_depth = 0;
            defer self.loop_depth = caller_loop_depth;

            // Evaluate the body in the file the function was defined in.
            const caller_tree = self.tree;
            self.tree = fun.tree;
            defer self.tree = caller_tree;

            _ = self.evalNode(fun.tree, fun.body_id, func_env) catch |err| switch (err) {
                error.Return => result = self.return_value,
                else => return err,
            };
        },

        .IntrinsicFunction => |fun| {
            var args = try self.allocator.alloc(runtime.RuntimeValue, func_call.arguments.len);
            defer self.allocator.free(args);

            for (0..func_call.arguments.len) |i| {
                const arg = try self.evalNode(tree, func_call.arguments[i], env);
                args[i] = arg;
            }

            if (fun.params) |params| {
                if (params.len != args.len) {
                    return self.report(.argument_count_mismatch, node.span, .{ params.len, args.len });
                }
                for (params, args, 1..) |param, arg, number| if (param != arg) {
                    return self.report(.argument_type_mismatch, node.span, .{ number, @tagName(param), @tagName(arg) });
                };
            }

            const this: ?runtime.RuntimeValue = if (fun.this) |receiver| receiver.value() else null;
            result = try fun.ptr(this, args, self, node.span);
        },

        .NativeFunction => |native_fn| {
            // Prepare the arguments for the native function.
            const args = try self.allocator.alloc(runtime.RuntimeValue, func_call.arguments.len);
            defer self.allocator.free(args);

            if (func_call.arguments.len != native_fn.parameters.len) {
                return self.report(.argument_count_mismatch, node.span, .{ native_fn.parameters.len, func_call.arguments.len });
            }

            for (func_call.arguments, 0..) |arg_id, i| {
                args[i] = try self.evalNode(tree, arg_id, env);
                const runtime_type: ast.Type = switch (args[i]) {
                    .Integer => .Int,
                    .Float => .Float,
                    .String => .String,
                    .Boolean => .Bool,
                    .Array => .Array,
                    .Function => .Function,
                    .NativeFunction => .Function,
                    .IntrinsicFunction => .Function,
                    .Tuple => .Tuple,
                    .Struct => .Struct,
                    .Enum, .EnumVariant, .Module => .Unknown,
                    .Null => .Unknown,
                };

                if (native_fn.parameters[i].type != .Unknown and native_fn.parameters[i].type != runtime_type) {
                    return self.report(.native_argument_type_mismatch, node.span, .{ i, @tagName(native_fn.parameters[i].type), @tagName(runtime_type) });
                }
            }

            // Call the native function.
            native_fn.fn_ptr(args.ptr, args.len, &result);
        },

        else => return self.report(.not_callable, node.span, .{}),
    }

    return result;
}

// Evaluates a native function declaration.
// It loads the native function from a shared library and registers it in the environment.
pub fn evalNativeFunctionDeclaration(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const native_function_decl = node.kind.native_function_decl;

    // Evaluate the native function declaration.
    const func_name = try self.getIdentifierName(tree, native_function_decl.name);
    const abi = native_function_decl.abi orelse return self.report(.missing_native_library, node.span, .{ func_name, func_name });
    const parsed_abi = try parseAbiString(tree, abi);

    const symbol_name = if (parsed_abi.sym) |sym| sym else func_name;
    var library = std.DynLib.open(parsed_abi.lib) catch return self.report(.native_function_load_failed, node.span, .{ symbol_name, parsed_abi.lib });

    const symbol_name_with_null = try std.mem.concat(self.allocator, u8, &[_][]const u8{ symbol_name, "\x00" });
    defer self.allocator.free(symbol_name_with_null);

    const fn_ptr = library.lookup(*const fn ([*]const runtime.RuntimeValue, usize, *runtime.RuntimeValue) callconv(.C) void, symbol_name_with_null[0 .. symbol_name_with_null.len - 1 :0]) orelse return self.report(.native_function_load_failed, node.span, .{ symbol_name, parsed_abi.lib });

    const params = try self.mem_alloc_arena.allocator().alloc(runtime.NativeFunctionValue.Arg, native_function_decl.parameters.len);
    for (native_function_decl.parameters, 0..) |param, i| {
        const param_node = tree.getNode(param).?;
        const name = try self.getIdentifierName(tree, param_node.kind.native_parameter.name);
        params[i] = .{ .name = name, .type = param_node.kind.native_parameter.type };
    }

    const native_function_value = runtime.NativeFunctionValue{
        .name = func_name,
        .parameters = params,
        .fn_ptr = fn_ptr,
    };

    try env.define(func_name, .{ .NativeFunction = native_function_value }, false);
    return .{ .NativeFunction = native_function_value };
}

const AbiParts = struct {
    lib: []const u8,
    sym: ?[]const u8,
};

fn parseAbiString(tree: *const ast.Tree, abi: usize) Self.Error!AbiParts {
    const abi_node = tree.getNode(abi) orelse return error.InvalidNodeId;

    const abi_str = switch (abi_node.kind) {
        .string_literal => |s| s,
        else => return error.UnsupportedNodeType,
    };

    const last_slash = std.mem.lastIndexOfScalar(u8, abi_str, '/');
    const last_dot = std.mem.lastIndexOfScalar(u8, abi_str, '.');

    // Check if it's in form of path/to/lib.so/symbol
    if (last_slash) |i| {
        if (last_dot) |dot| {
            if (dot < i) {
                const lib = abi_str[0..i];
                const sym = abi_str[i + 1 ..];
                return AbiParts{ .lib = lib, .sym = sym };
            }
        }
    }

    // fallback: path is just a library with no symbol
    return AbiParts{ .lib = abi_str, .sym = null };
}
