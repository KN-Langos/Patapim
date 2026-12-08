//! Conditionals and loops.

const std = @import("std");

const ast = @import("../../parse/ast.zig");
const Self = @import("../Interpreter.zig");
const runtime = @import("../runtime.zig");
const operators = @import("operators.zig");

pub fn evalConditional(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const conditional = node.kind.conditional;

    // If there's no condition, it's an unconditional else block.
    if (conditional.condition == null) {
        return try self.evalNode(tree, conditional.body, env);
    }

    // Evaluate the condition expression.
    const condition_value = try self.evalNode(tree, conditional.condition.?, env);
    const condition_bool = Self.isTruthy(condition_value);

    // If the condition is true, evaluate the 'then' block.
    if (condition_bool) {
        return try self.evalNode(tree, conditional.body, env);
    } else if (conditional.else_conditional != null) {
        // If there is an 'else' block, evaluate it.
        return try self.evalNode(tree, conditional.else_conditional.?, env);
    }

    // If there is no 'else if' or 'else' block, return null.
    return runtime.RuntimeValue.Null;
}

pub fn evalInlineConditional(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const inline_conditional = node.kind.inline_conditional;

    // Evaluate the condition expression.
    const condition_value = try self.evalNode(tree, inline_conditional.condition, env);
    const condition_bool = Self.isTruthy(condition_value);

    // If the condition is true, evaluate the 'then' expression.
    if (condition_bool) {
        return try self.evalNode(tree, inline_conditional.then_expr, env);
    }

    // If the condition is false, evaluate the 'else' expression.
    return try self.evalNode(tree, inline_conditional.else_expr, env);
}

// Evaluates one iteration of a loop body.
// Returns false if the loop should stop because of `break`.
// `continue` just ends the iteration; `return` and other errors propagate.
fn evalLoopBody(self: *Self, tree: *const ast.Tree, body: usize, env: *runtime.Environment) Self.Error!bool {
    self.loop_depth += 1;
    defer self.loop_depth -= 1;

    _ = self.evalNode(tree, body, env) catch |err| switch (err) {
        error.Break => return false,
        error.Continue => {},
        else => return err,
    };
    return true;
}

pub fn evalLoop(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const loop = node.kind.loop;

    while (try evalLoopBody(self, tree, loop.body, env)) {}
    return .Null;
}

// Runs the first case with a value equal (`==`) to the subject, or the `else` case. No fallthrough.
pub fn evalSwitch(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const switch_statement = node.kind.switch_statement;
    const subject = try self.evalNode(tree, switch_statement.subject, env);

    for (switch_statement.cases) |case_id| {
        const case = tree.getNodeUnsafe(case_id).kind.switch_case;
        const matches = if (case.values.len == 0) true else for (case.values) |value_id| {
            const value = try self.evalNode(tree, value_id, env);
            // Unlike `==`, a value of another type is not an error: it just doesn't match.
            const equal = operators.valuesEqual(subject, value) orelse if (std.meta.activeTag(subject) != std.meta.activeTag(value)) false else
                return self.report(.invalid_binary_operands, tree.getNodeUnsafe(value_id).span, .{ "==", @tagName(subject), @tagName(value) });
            if (equal) break true;
        } else false;

        if (matches) {
            _ = try self.evalNode(tree, case.body, env);
            break;
        }
    }
    return .Null;
}

pub fn evalWhile(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const while_loop = node.kind.while_loop;

    // `continue` in a do-while goes on to the condition, as in a while loop.
    if (while_loop.do_while and !try evalLoopBody(self, tree, while_loop.body, env)) return .Null;
    while (Self.isTruthy(try self.evalNode(tree, while_loop.condition, env))) {
        if (!try evalLoopBody(self, tree, while_loop.body, env)) break;
    }
    return .Null;
}

// Runs one iteration of a for loop. Each iteration has its own loop variable,
// so closures created in it keep that iteration's value.
fn evalForIteration(self: *Self, tree: *const ast.Tree, body: usize, env: *runtime.Environment, name: []const u8, value: runtime.RuntimeValue) Self.Error!bool {
    const iteration_env = try self.newEnv(env);
    defer self.releaseEnv(iteration_env);
    try iteration_env.define(name, value, true);
    return evalLoopBody(self, tree, body, iteration_env);
}

pub fn evalForLoop(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const for_loop = node.kind.for_loop;
    const for_loop_variable = try self.getIdentifierName(tree, for_loop.binding);

    const iterable = try self.getNode(tree, for_loop.iterable, node.span);

    if (iterable.kind == .binary_operator and iterable.kind.binary_operator.operator == .RANGE) {
        const start_value = try self.evalNode(tree, iterable.kind.binary_operator.left, env);
        const end_value = try self.evalNode(tree, iterable.kind.binary_operator.right, env);

        if (start_value != .Integer or end_value != .Integer) {
            return self.report(.range_bounds_not_integers, iterable.span, .{ @tagName(start_value), @tagName(end_value) });
        }

        var i = start_value.Integer;
        const end = end_value.Integer;

        while (i < end) : (i += 1) {
            if (!try evalForIteration(self, tree, for_loop.body, env, for_loop_variable, .{ .Integer = i })) break;
        }

        return .Null;
    }

    // If the iterable is not a range, it must be an array or a string.
    const iterable_value = try self.evalNode(tree, for_loop.iterable, env);

    switch (iterable_value) {
        .Array => |array| {
            const items = array.items;
            for (items) |item| {
                if (!try evalForIteration(self, tree, for_loop.body, env, for_loop_variable, try self.copyValue(item))) break;
            }
        },
        .String => |string| {
            // Each character is a slice of the string itself, so it lives as long as the string.
            for (0..string.len) |i| {
                if (!try evalForIteration(self, tree, for_loop.body, env, for_loop_variable, .{ .String = string[i .. i + 1] })) break;
            }
        },
        else => return self.report(.invalid_for_iterable, iterable.span, .{@tagName(iterable_value)}),
    }

    return .Null;
}
