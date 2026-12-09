//! Function definitions, calls and native functions.

const std = @import("std");

const common = @import("../../common.zig");
const ast = @import("../../parse/ast.zig");
const Self = @import("../Interpreter.zig");
const runtime = @import("../runtime.zig");
const structs = @import("structs.zig");

// A function value named `name` (null for closures) with `parameters` (`parameter` nodes) and `body`,
// run in `env` when called. The caller keeps `env` alive.
pub fn makeFunctionValue(self: *Self, name_node: ?usize, parameters: []const usize, body: usize, env: *runtime.Environment) Self.Error!*const runtime.FunctionValue {
    const arena = self.mem_alloc_arena.allocator();
    const param_names = try arena.alloc(runtime.Symbol, parameters.len);
    const param_texts = try arena.alloc([]const u8, parameters.len);
    for (parameters, param_names, param_texts, 0..) |param, *name, *text, i| {
        text.* = try self.getIdentifierName(self.tree.getNodeUnsafe(param).kind.parameter.name);
        name.* = try self.symbolOf(self.tree.getNodeUnsafe(param).kind.parameter.name);
        if (std.mem.indexOfScalar(runtime.Symbol, param_names[0..i], name.*) != null)
            return self.report(.already_declared, self.tree.getNodeUnsafe(param).span, .{self.symbols.name(name.*)});
    }
    const function = try self.mem_alloc_arena.allocator().create(runtime.FunctionValue);
    function.* = .{
        .name = if (name_node) |id| try self.getIdentifierName(id) else null,
        .parameters = param_names,
        .parameter_names = param_texts,
        .body_id = body,
        .environment = env,
        .tree = self.tree,
    };
    return function;
}

// Evaluates a closure, `(a, b) -> { ... }`, to a function that keeps using the scope it was created in.
pub fn evalClosure(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const closure = node.kind.closure;
    try self.markCaptured(env);
    return .{ .Function = try makeFunctionValue(self, null, closure.parameters, closure.body, env) };
}

// Evaluates a function definition and defines the function in `env`.
pub fn evalFunctionDefinition(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const function_def = node.kind.function_def;
    // Evaluate the function definition.

    // The function keeps its defining scope alive.
    try self.markCaptured(env);
    const function_value = try makeFunctionValue(self, function_def.name, function_def.parameters, function_def.body, env);

    // Define the function in the environment.
    try self.define(env, try self.symbolOf(function_def.name), .{ .Function = function_value }, true, self.tree.getNodeUnsafe(function_def.name).span);
    return .{ .Function = function_value };
}

pub fn evalFunctionCall(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const func_call = node.kind.function_call;
    // `p.get()` and `a.push(x)` call the method on its target directly, without a bound function value.
    const target = try self.getNode(func_call.target, node.span);
    const callee: structs.Member = if (target.kind == .member_access)
        try structs.evalMember(self, target, env)
    else
        .{ .value = try self.evalNode(func_call.target, env) };

    return switch (callee) {
        .method => |method| callFunction(self, node, env, method.function, method.this, method.this_mutable),
        .intrinsic => |method| callIntrinsic(self, node, env, method.function, method.this.value()),
        .value => |value| switch (value) {
            .Function => |fun| callFunction(self, node, env, fun, fun.this, fun.this_mutable),
            .IntrinsicFunction => |fun| callIntrinsic(self, node, env, fun, if (fun.this) |receiver| receiver.value() else null),
            .NativeFunction => |native_fn| callNative(self, node, env, native_fn),
            else => self.report(.not_callable, node.span, .{}),
        },
    };
}

fn callFunction(self: *Self, node: ast.Node, env: *runtime.Environment, fun: *const runtime.FunctionValue, this: ?runtime.This, this_mutable: bool) Self.Error!runtime.RuntimeValue {
    const func_call = node.kind.function_call;
    if (fun.parameters.len != func_call.arguments.len) {
        return self.report(.argument_count_mismatch, node.span, .{ fun.parameters.len, func_call.arguments.len });
    }

    const func_env = try self.newEnv(fun.environment);
    defer self.releaseEnv(func_env);
    for (fun.parameters, func_call.arguments) |param_name, arg_id| {
        try func_env.define(param_name, try self.copyValue(try self.evalNode(arg_id, env)), true);
    }
    return runBody(self, fun, func_env, this, this_mutable, node.span);
}

// Calls `callee` with arguments that are already evaluated, e.g. the function passed to `map`.
// Errors are reported at `span`.
pub fn callValue(self: *Self, callee: runtime.RuntimeValue, args: []const runtime.RuntimeValue, span: common.Span) Self.Error!runtime.RuntimeValue {
    switch (callee) {
        .Function => |fun| {
            if (fun.parameters.len != args.len) return self.report(.argument_count_mismatch, span, .{ fun.parameters.len, args.len });
            const func_env = try self.newEnv(fun.environment);
            defer self.releaseEnv(func_env);
            for (fun.parameters, args) |param_name, arg| try func_env.define(param_name, try self.copyValue(arg), true);
            return runBody(self, fun, func_env, fun.this, fun.this_mutable, span);
        },
        .IntrinsicFunction => |fun| return callIntrinsicWith(self, fun, if (fun.this) |receiver| receiver.value() else null, args, span),
        .NativeFunction => |native_fn| return callNativeWith(self, native_fn, args, span, null),
        else => return self.report(.not_callable, span, .{}),
    }
}

// Runs a function's body in `func_env`, which holds its parameters.
fn runBody(self: *Self, fun: *const runtime.FunctionValue, func_env: *runtime.Environment, this: ?runtime.This, this_mutable: bool, span: common.Span) Self.Error!runtime.RuntimeValue {
    if (self.call_depth >= self.max_call_depth) return self.report(.call_depth_exceeded, span, .{self.max_call_depth});
    self.call_depth += 1;
    defer self.call_depth -= 1;

    if (this) |value|
        try func_env.define(self.this_symbol, value.value(), this_mutable);

    // Loops of the caller don't enclose the function body.
    const caller_loop_depth = self.loop_depth;
    self.loop_depth = 0;
    defer self.loop_depth = caller_loop_depth;

    // Evaluate the body in the file the function was defined in.
    const caller_tree = self.tree;
    self.tree = fun.tree;
    defer self.tree = caller_tree;

    _ = self.evalNode(fun.body_id, func_env) catch |err| switch (err) {
        error.Return => return self.return_value,
        else => return err,
    };
    return .Null;
}

fn callIntrinsic(self: *Self, node: ast.Node, env: *runtime.Environment, fun: *const runtime.IntrinsicFunctionValue, this: ?runtime.RuntimeValue) Self.Error!runtime.RuntimeValue {
    const args = try evalArguments(self, node, env);
    defer self.allocator.free(args);
    return callIntrinsicWith(self, fun, this, args, node.span);
}

fn callIntrinsicWith(self: *Self, fun: *const runtime.IntrinsicFunctionValue, this: ?runtime.RuntimeValue, args: []const runtime.RuntimeValue, span: common.Span) Self.Error!runtime.RuntimeValue {
    if (fun.params) |params| {
        if (params.len != args.len) {
            return self.report(.argument_count_mismatch, span, .{ params.len, args.len });
        }
        for (params, args, 1..) |param, arg, number| if (param != arg) {
            return self.report(.argument_type_mismatch, span, .{ number, @tagName(param), @tagName(arg) });
        };
    }
    return fun.ptr(this, args, self, span);
}

fn callNative(self: *Self, node: ast.Node, env: *runtime.Environment, native_fn: *const runtime.NativeFunctionValue) Self.Error!runtime.RuntimeValue {
    const args = try evalArguments(self, node, env);
    defer self.allocator.free(args);
    return callNativeWith(self, native_fn, args, node.span, node.kind.function_call.arguments);
}

// `arg_nodes`, if known, are the argument nodes, so an unsupported argument is reported at its own span.
fn callNativeWith(self: *Self, native_fn: *const runtime.NativeFunctionValue, values: []const runtime.RuntimeValue, span: common.Span, arg_nodes: ?[]const usize) Self.Error!runtime.RuntimeValue {
    if (values.len != native_fn.parameters.len) {
        return self.report(.argument_count_mismatch, span, .{ native_fn.parameters.len, values.len });
    }

    // Native functions get their arguments as `NativeValue`s, converted here.
    const args = try self.allocator.alloc(runtime.NativeValue, values.len);
    defer self.allocator.free(args);
    for (values, args, 0..) |value, *arg, i| {
        const runtime_type: ast.Type = switch (value) {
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
            .Enum, .EnumVariant, .Module, .Map => .Unknown,
            .Null => .Unknown,
        };

        if (native_fn.parameters[i].type != .Unknown and native_fn.parameters[i].type != runtime_type) {
            return self.report(.native_argument_type_mismatch, span, .{ i, @tagName(native_fn.parameters[i].type), @tagName(runtime_type) });
        }
        const arg_span = if (arg_nodes) |nodes| self.tree.getNodeUnsafe(nodes[i]).span else span;
        arg.* = toNative(value) orelse return self.report(.native_argument_unsupported, arg_span, .{@tagName(value)});
    }

    var native_result = runtime.NativeValue.null;
    native_fn.fn_ptr(args.ptr, args.len, &native_result);
    return try fromNative(self, native_result) orelse
        return self.report(.native_invalid_result, span, .{ native_fn.name, @intFromEnum(native_result.tag) });
}

// Evaluates a call's arguments. The caller frees the result with `self.allocator`.
fn evalArguments(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error![]runtime.RuntimeValue {
    const arguments = node.kind.function_call.arguments;
    const args = try self.allocator.alloc(runtime.RuntimeValue, arguments.len);
    errdefer self.allocator.free(args);
    for (arguments, args) |arg_id, *arg| arg.* = try self.evalNode(arg_id, env);
    return args;
}

// A value as native functions receive it, or null if native functions can't receive its type.
fn toNative(value: runtime.RuntimeValue) ?runtime.NativeValue {
    return switch (value) {
        .Null => .null,
        .Integer => |i| .{ .tag = .integer, .payload = .{ .integer = i } },
        .Float => |f| .{ .tag = .float, .payload = .{ .float = f } },
        .Boolean => |b| .{ .tag = .boolean, .payload = .{ .boolean = b } },
        .String => |s| .{ .tag = .string, .payload = .{ .string = .{ .ptr = s.ptr, .len = s.len } } },
        else => null,
    };
}

// A value returned by a native function, or null if its tag is unknown.
// Strings are copied: the library keeps ownership of its memory.
fn fromNative(self: *Self, value: runtime.NativeValue) Self.Error!?runtime.RuntimeValue {
    return switch (value.tag) {
        .null => .Null,
        .integer => .{ .Integer = value.payload.integer },
        .float => .{ .Float = value.payload.float },
        .boolean => .{ .Boolean = value.payload.boolean },
        .string => .{ .String = try self.mem_alloc_arena.allocator().dupe(u8, value.payload.string.ptr[0..value.payload.string.len]) },
        _ => null,
    };
}

// Evaluates a native function declaration.
// It loads the native function from a shared library and registers it in the environment.
pub fn evalNativeFunctionDeclaration(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const native_function_decl = node.kind.native_function_decl;

    // Evaluate the native function declaration.
    const func_name = try self.getIdentifierName(native_function_decl.name);
    const abi = native_function_decl.abi orelse return self.report(.missing_native_library, node.span, .{ func_name, func_name });
    const parsed_abi = try parseAbiString(self, abi);

    const symbol_name = if (parsed_abi.sym) |sym| sym else func_name;
    var library = std.DynLib.open(parsed_abi.lib) catch return self.report(.native_function_load_failed, node.span, .{ symbol_name, parsed_abi.lib });

    const symbol_name_with_null = try std.mem.concat(self.allocator, u8, &[_][]const u8{ symbol_name, "\x00" });
    defer self.allocator.free(symbol_name_with_null);

    const fn_ptr = library.lookup(runtime.NativeFn, symbol_name_with_null[0 .. symbol_name_with_null.len - 1 :0]) orelse return self.report(.native_function_load_failed, node.span, .{ symbol_name, parsed_abi.lib });

    const params = try self.mem_alloc_arena.allocator().alloc(runtime.NativeFunctionValue.Arg, native_function_decl.parameters.len);
    for (native_function_decl.parameters, 0..) |param, i| {
        const param_node = self.tree.getNode(param).?;
        const name = try self.getIdentifierName(param_node.kind.native_parameter.name);
        params[i] = .{ .name = name, .type = param_node.kind.native_parameter.type };
    }

    const native_function_value = try self.mem_alloc_arena.allocator().create(runtime.NativeFunctionValue);
    native_function_value.* = .{
        .name = func_name,
        .parameters = params,
        .fn_ptr = fn_ptr,
    };

    try self.define(env, try self.intern(func_name), .{ .NativeFunction = native_function_value }, false, node.span);
    return .{ .NativeFunction = native_function_value };
}

const AbiParts = struct {
    lib: []const u8,
    sym: ?[]const u8,
};

fn parseAbiString(self: *Self, abi: usize) Self.Error!AbiParts {
    const abi_node = self.tree.getNode(abi) orelse return error.InvalidNodeId;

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
