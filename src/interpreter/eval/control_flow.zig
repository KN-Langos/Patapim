//! Conditionals, loops and error handling.

const std = @import("std");

const reportz = @import("reportz");

const diagnostics = @import("../../diagnostics.zig");
const ast = @import("../../parse/ast.zig");
const Self = @import("../Interpreter.zig");
const runtime = @import("../runtime.zig");
const operators = @import("operators.zig");

pub fn evalConditional(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const conditional = node.kind.conditional;

    // If there's no condition, it's an unconditional else block.
    if (conditional.condition == null) {
        return try self.evalNode(conditional.body, env);
    }

    // Evaluate the condition expression.
    const condition_value = try self.evalNode(conditional.condition.?, env);
    const condition_bool = Self.isTruthy(condition_value);

    // If the condition is true, evaluate the 'then' block.
    if (condition_bool) {
        return try self.evalNode(conditional.body, env);
    } else if (conditional.else_conditional != null) {
        // If there is an 'else' block, evaluate it.
        return try self.evalNode(conditional.else_conditional.?, env);
    }

    // If there is no 'else if' or 'else' block, return null.
    return runtime.RuntimeValue.Null;
}

pub fn evalInlineConditional(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const inline_conditional = node.kind.inline_conditional;

    // Evaluate the condition expression.
    const condition_value = try self.evalNode(inline_conditional.condition, env);
    const condition_bool = Self.isTruthy(condition_value);

    // If the condition is true, evaluate the 'then' expression.
    if (condition_bool) {
        return try self.evalNode(inline_conditional.then_expr, env);
    }

    // If the condition is false, evaluate the 'else' expression.
    return try self.evalNode(inline_conditional.else_expr, env);
}

// Evaluates one iteration of a loop body.
// Returns false if the loop should stop because of `break`.
// `continue` just ends the iteration; `return` and other errors propagate.
fn evalLoopBody(self: *Self, body: usize, env: *runtime.Environment) Self.Error!bool {
    self.loop_depth += 1;
    defer self.loop_depth -= 1;

    _ = self.evalNode(body, env) catch |err| switch (err) {
        error.Break => return false,
        error.Continue => {},
        else => return err,
    };
    return true;
}

pub fn evalLoop(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const loop = node.kind.loop;

    while (try evalLoopBody(self, loop.body, env)) {}
    return .Null;
}

// Runs the first case with a value equal (`==`) to the subject, or the `else` case. No fallthrough.
pub fn evalSwitch(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const switch_statement = node.kind.switch_statement;
    const subject = try self.evalNode(switch_statement.subject, env);

    for (switch_statement.cases) |case_id| {
        const case = self.tree.getNodeUnsafe(case_id).kind.switch_case;
        const matches = if (case.values.len == 0) true else for (case.values) |value_id| {
            const value = try self.evalNode(value_id, env);
            // Unlike `==`, a value of another type is not an error: it just doesn't match.
            const equal = operators.valuesEqual(subject, value) orelse if (std.meta.activeTag(subject) != std.meta.activeTag(value)) false else
                return self.report(.invalid_binary_operands, self.tree.getNodeUnsafe(value_id).span, .{ "==", @tagName(subject), @tagName(value) });
            if (equal) break true;
        } else false;

        if (matches) {
            const value = try self.evalNode(case.body, env);
            return if (switch_statement.is_expression) value else .Null;
        }
    }
    // A switch used as a value must produce one; a statement may match nothing.
    if (switch_statement.is_expression) {
        return self.report(.no_switch_case_matched, node.span, .{try subject.toString(self.mem_alloc_arena.allocator())});
    }
    return .Null;
}

// `throw value;`: reported as an uncaught error unless a `catch` takes it.
pub fn evalThrow(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const value = try self.copyValue(try self.evalNode(node.kind.throw_stmt, env));
    self.thrown = value;
    return self.report(.uncaught_throw, node.span, .{try value.toString(self.mem_alloc_arena.allocator())});
}

// Interpreter errors that mean a bug in the interpreter, not in the program: never caught.
const internal_errors = [_]diagnostics.Interpreter{ .node_not_found, .unsupported_binary_operator, .unsupported_unary_operator, .unsupported_node, .identifier_node_not_found, .name_not_identifier };

// Whether `diagnostic` is a runtime error a `catch` can handle: an interpreter error,
// other than the internal ones. Import errors (analysis and parse errors) aren't caught.
fn isCatchable(diagnostic: reportz.reports.Diagnostic) bool {
    const code = diagnostic.code orelse return false;
    if (code[0] != diagnostics.Interpreter.prefix[0]) return false;
    inline for (internal_errors) |internal| {
        if (std.mem.eql(u8, code, comptime diagnostics.code(internal))) return false;
    }
    return true;
}

// `try { ... } catch (e) { ... }` (#170). A runtime error or a `throw` in the body runs the
// handler with `e`: `#{ message, code, value }`. `break`, `continue` and `return` pass through.
pub fn evalTryCatch(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const try_catch = node.kind.try_catch;
    const log_len = self.diagnostic_log.items.len;

    _ = self.evalNode(try_catch.body, env) catch |err| switch (err) {
        error.Break, error.Continue, error.Return, error.OutOfMemory => return err,
        else => {
            if (self.diagnostic_log.items.len == log_len) return err;
            const diagnostic = self.diagnostic_log.items[self.diagnostic_log.items.len - 1];
            if (!isCatchable(diagnostic)) return err;

            const is_throw = std.mem.eql(u8, diagnostic.code.?, comptime diagnostics.code(diagnostics.Interpreter.uncaught_throw));
            var thrown: ?runtime.RuntimeValue = null;
            if (is_throw) thrown = self.thrown;
            self.thrown = null;
            self.diagnostic_log.shrinkRetainingCapacity(log_len);

            const handler_env = try self.newEnv(env);
            defer self.releaseEnv(handler_env);
            if (try_catch.binding) |binding| {
                const error_value = try errorValue(self, diagnostic, thrown);
                try self.define(handler_env, try self.symbolOf(binding), error_value, true, self.tree.getNodeUnsafe(binding).span);
            }
            _ = try self.evalNode(try_catch.handler, handler_env);
        },
    };
    return .Null;
}

// The `e` of `catch (e)`: `message` (a string), `code` (e.g. "I025", `null` for a `throw`) and
// `value` (the thrown value, `null` for a runtime error).
fn errorValue(self: *Self, diagnostic: reportz.reports.Diagnostic, thrown: ?runtime.RuntimeValue) Self.Error!runtime.RuntimeValue {
    const alloc = self.mem_alloc_arena.allocator();
    const fields = try alloc.create(std.StringHashMap(runtime.RuntimeValue));
    fields.* = .init(alloc);
    if (thrown) |value| {
        // A thrown string is the message itself; other values are printed.
        try fields.put("message", if (value == .String) value else .{ .String = try value.toString(alloc) });
        try fields.put("code", .Null);
        try fields.put("value", value);
    } else {
        try fields.put("message", .{ .String = try alloc.dupe(u8, diagnostic.message) });
        try fields.put("code", .{ .String = diagnostic.code.? });
        try fields.put("value", .Null);
    }
    return .{ .Struct = .{ .type = null, .fields = fields } };
}

pub fn evalWhile(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const while_loop = node.kind.while_loop;

    // `continue` in a do-while goes on to the condition, as in a while loop.
    if (while_loop.do_while and !try evalLoopBody(self, while_loop.body, env)) return .Null;
    while (Self.isTruthy(try self.evalNode(while_loop.condition, env))) {
        if (!try evalLoopBody(self, while_loop.body, env)) break;
    }
    return .Null;
}

// Runs one iteration of a for loop. Each iteration has its own loop variable, so closures
// created in it keep that iteration's value. `scope` holds the loop variable's scope: it is
// reused by the next iteration unless a closure captured it, which saves an allocation (#186).
fn evalForIteration(self: *Self, body: usize, env: *runtime.Environment, scope: *?*runtime.Environment, symbol: runtime.Symbol, value: runtime.RuntimeValue) Self.Error!bool {
    // A captured scope belongs to the closures now (`captured_envs`); start a new one.
    if (scope.*) |previous| {
        if (previous.captured) scope.* = null;
    }
    if (scope.*) |reused| {
        reused.entries.items[0].binding.value = value; // The loop variable is its only entry.
    } else {
        const iteration_env = try self.newEnv(env);
        scope.* = iteration_env;
        try iteration_env.define(symbol, value, true);
    }
    return evalLoopBody(self, body, scope.*.?);
}

pub fn evalForLoop(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const for_loop = node.kind.for_loop;
    const for_loop_variable = try self.symbolOf(for_loop.binding);

    const iterable = try self.getNode(for_loop.iterable, node.span);

    var scope: ?*runtime.Environment = null;
    defer if (scope) |iteration_env| self.releaseEnv(iteration_env);

    if (iterable.kind == .binary_operator and iterable.kind.binary_operator.operator == .RANGE) {
        const start_value = try self.evalNode(iterable.kind.binary_operator.left, env);
        const end_value = try self.evalNode(iterable.kind.binary_operator.right, env);

        if (start_value != .Integer or end_value != .Integer) {
            return self.report(.range_bounds_not_integers, iterable.span, .{ @tagName(start_value), @tagName(end_value) });
        }

        var i = start_value.Integer;
        const end = end_value.Integer;

        while (i < end) : (i += 1) {
            if (!try evalForIteration(self, for_loop.body, env, &scope, for_loop_variable, .{ .Integer = i })) break;
        }

        return .Null;
    }

    // If the iterable is not a range, it must be an array or a string.
    const iterable_value = try self.evalNode(for_loop.iterable, env);

    switch (iterable_value) {
        .Array => |array| {
            const items = array.items;
            for (items) |item| {
                if (!try evalForIteration(self, for_loop.body, env, &scope, for_loop_variable, try self.copyValue(item))) break;
            }
        },
        .Map => |map| {
            // The keys the map has now: the body may add or remove keys.
            const keys = try self.allocator.dupe(runtime.MapKey, map.keys());
            defer self.allocator.free(keys);
            for (keys) |key| {
                if (!try evalForIteration(self, for_loop.body, env, &scope, for_loop_variable, key.value())) break;
            }
        },
        .String => |string| {
            // Each character is a slice of the string itself, so it lives as long as the string.
            for (0..string.len) |i| {
                if (!try evalForIteration(self, for_loop.body, env, &scope, for_loop_variable, .{ .String = string[i .. i + 1] })) break;
            }
        },
        else => return self.report(.invalid_for_iterable, iterable.span, .{@tagName(iterable_value)}),
    }

    return .Null;
}
