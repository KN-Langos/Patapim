//! Binary and unary operators.

const std = @import("std");

const ast = @import("../../parse/ast.zig");
const Self = @import("../Interpreter.zig");
const runtime = @import("../runtime.zig");

pub fn evalBinaryExpr(self: *Self, node: ast.Node, env: *runtime.Environment) !runtime.RuntimeValue {
    const binary_expr = node.kind.binary_operator;
    const left_value = try self.evalNode(binary_expr.left, env);
    // `and` / `or` short-circuit (#206): `false and x` and `true or x` don't evaluate `x`.
    if (left_value == .Boolean and left_value.Boolean == (binary_expr.operator == .LOGICAL_OR) and
        (binary_expr.operator == .LOGICAL_AND or binary_expr.operator == .LOGICAL_OR)) return left_value;
    const right_value = try self.evalNode(binary_expr.right, env);

    // The operator code returns bare errors; turn them into diagnostics here, in one place.
    return applyBinaryOperator(self, node, left_value, right_value) catch |err| switch (err) {
        error.InvalidTypeForBinaryOperation => self.report(.invalid_binary_operands, node.span, .{
            binary_expr.operator.symbol(),
            @tagName(left_value),
            @tagName(right_value),
        }),
        error.DivisionByZero => self.report(.division_by_zero, node.span, .{}),
        else => err,
    };
}

// `left == right`, or null if `==` can't compare them (an error for `==` and `switch`).
pub fn valuesEqual(left: runtime.RuntimeValue, right: runtime.RuntimeValue) ?bool {
    // Any value can be compared with `null`; it is equal only to itself.
    if (left == .Null or right == .Null) return left == .Null and right == .Null;
    return switch (left) {
        // An Integer is promoted to Float if the other operand is a Float.
        .Integer => |l| switch (right) {
            .Integer => |r| l == r,
            .Float => |r| @as(f64, @floatFromInt(l)) == r,
            else => null,
        },
        .Float => |l| switch (right) {
            .Integer => |r| l == @as(f64, @floatFromInt(r)),
            .Float => |r| l == r,
            else => null,
        },
        .Boolean => |l| if (right == .Boolean) l == right.Boolean else null,
        .String => |l| if (right == .String) std.mem.eql(u8, l, right.String) else null,
        // Variants of different enums are never equal.
        .EnumVariant => |l| if (right == .EnumVariant) l.type == right.EnumVariant.type and l.index == right.EnumVariant.index else null,
        else => null,
    };
}

fn applyBinaryOperator(self: *Self, node: ast.Node, left: runtime.RuntimeValue, right: runtime.RuntimeValue) Self.Error!runtime.RuntimeValue {
    const op = node.kind.binary_operator.operator;
    switch (op) {
        .ADD => if (left == .String) {
            const alloc = self.mem_alloc_arena.allocator();
            return .{ .String = switch (right) {
                .String => |rs| try std.mem.concat(alloc, u8, &.{ left.String, rs }),
                .Integer => |ri| try std.fmt.allocPrint(alloc, "{s}{d}", .{ left.String, ri }),
                .Float => |rf| try std.fmt.allocPrint(alloc, "{s}{}", .{ left.String, runtime.floatText(rf) }),
                else => return error.InvalidTypeForBinaryOperation,
            } };
        },
        .EQ_EQ, .NOT_EQ => {
            const equal = valuesEqual(left, right) orelse return error.InvalidTypeForBinaryOperation;
            return .{ .Boolean = equal == (op == .EQ_EQ) };
        },
        .LOGICAL_AND, .LOGICAL_OR => {
            if (left != .Boolean or right != .Boolean) return error.InvalidTypeForBinaryOperation;
            return .{ .Boolean = if (op == .LOGICAL_AND) left.Boolean and right.Boolean else left.Boolean or right.Boolean };
        },
        .BITSHIFT_LEFT, .BITSHIFT_RIGHT => {
            if (left != .Integer or right != .Integer) return error.InvalidTypeForBinaryOperation;
            // Only the lowest 6 bits of the shift amount are used (#109).
            const shift: u6 = @truncate(@as(u64, @bitCast(right.Integer)));
            return .{ .Integer = if (op == .BITSHIFT_LEFT) left.Integer << shift else left.Integer >> shift };
        },
        .BITWISE_AND, .BITWISE_OR, .BITWISE_XOR => {
            const l = try bitwiseOperand(left);
            const r = try bitwiseOperand(right);
            return .{ .Integer = switch (op) {
                .BITWISE_AND => l & r,
                .BITWISE_OR => l | r,
                else => l ^ r,
            } };
        },
        .SUBTRACT, .MULTIPLY, .DIVIDE, .MODULO, .LESS_THAN, .LESS_EQUAL, .GREATER_THAN, .GREATER_EQUAL => {},
        // RANGE: This is a placeholder for range operator.
        else => return self.report(.unsupported_binary_operator, node.span, .{@tagName(op)}),
    }

    // Numeric operators. An Integer is promoted to Float if the other operand is a Float.
    return switch (left) {
        .Integer => |l| switch (right) {
            .Integer => |r| integerOperator(op, l, r),
            .Float => |r| floatOperator(op, @floatFromInt(l), r),
            else => error.InvalidTypeForBinaryOperation,
        },
        .Float => |l| switch (right) {
            .Integer => |r| floatOperator(op, l, @floatFromInt(r)),
            .Float => |r| floatOperator(op, l, r),
            else => error.InvalidTypeForBinaryOperation,
        },
        else => error.InvalidTypeForBinaryOperation,
    };
}

fn compareOperator(op: ast.Operator) ?std.math.CompareOperator {
    return switch (op) {
        .EQ_EQ => .eq,
        .NOT_EQ => .neq,
        .LESS_THAN => .lt,
        .LESS_EQUAL => .lte,
        .GREATER_THAN => .gt,
        .GREATER_EQUAL => .gte,
        else => null,
    };
}

// Integer arithmetic wraps around on overflow (#109).
fn integerOperator(op: ast.Operator, l: i64, r: i64) Self.Error!runtime.RuntimeValue {
    if (compareOperator(op)) |cmp| return .{ .Boolean = std.math.compare(l, cmp, r) };
    if ((op == .DIVIDE or op == .MODULO) and r == 0) return error.DivisionByZero;
    return .{
        .Integer = switch (op) {
            .ADD => l +% r,
            .SUBTRACT => l -% r,
            .MULTIPLY => l *% r,
            // Dividing the minimum integer by -1 overflows, so -1 is handled separately.
            .DIVIDE => if (r == -1) 0 -% l else @divTrunc(l, r),
            .MODULO => if (r == -1) 0 else @rem(l, r),
            else => unreachable, // Other operators are handled in `applyBinaryOperator`.
        },
    };
}

fn floatOperator(op: ast.Operator, l: f64, r: f64) Self.Error!runtime.RuntimeValue {
    if (compareOperator(op)) |cmp| return .{ .Boolean = std.math.compare(l, cmp, r) };
    if ((op == .DIVIDE or op == .MODULO) and r == 0) return error.DivisionByZero;
    return .{
        .Float = switch (op) {
            .ADD => l + r,
            .SUBTRACT => l - r,
            .MULTIPLY => l * r,
            .DIVIDE => l / r,
            .MODULO => @rem(l, r),
            else => unreachable, // Other operators are handled in `applyBinaryOperator`.
        },
    };
}

// Bitwise operators accept Integers and truncated Floats.
fn bitwiseOperand(value: runtime.RuntimeValue) Self.Error!i64 {
    return switch (value) {
        .Integer => |i| i,
        .Float => |f| @intFromFloat(f),
        else => error.InvalidTypeForBinaryOperation,
    };
}

pub fn evalUnaryExpr(self: *Self, node: ast.Node, env: *runtime.Environment) !runtime.RuntimeValue {
    const unary_expr = node.kind.unary_operator;
    const operand_value = try self.evalNode(unary_expr.operand, env);

    // `x++` / `x--` store x + 1 / x - 1 in `x`, and evaluate to the value before the change.
    if (unary_expr.operator == .INCREMENT or unary_expr.operator == .DECREMENT) {
        const delta: i64 = if (unary_expr.operator == .INCREMENT) 1 else -1;
        const new_value: runtime.RuntimeValue = switch (operand_value) {
            .Integer => |i| .{ .Integer = i +% delta },
            .Float => |f| .{ .Float = f + @as(f64, @floatFromInt(delta)) },
            else => return self.report(.invalid_unary_operand, node.span, .{ unary_expr.operator.symbol(), @tagName(operand_value) }),
        };
        try self.assign(unary_expr.operand, new_value, node.span, env);
        return operand_value;
    }

    return applyUnaryOperator(self, node, operand_value) catch |err| switch (err) {
        error.InvalidTypeForBinaryOperation => self.report(.invalid_unary_operand, node.span, .{
            unary_expr.operator.symbol(),
            @tagName(operand_value),
        }),
        else => err,
    };
}

fn applyUnaryOperator(self: *Self, node: ast.Node, operand_value: runtime.RuntimeValue) Self.Error!runtime.RuntimeValue {
    const unary_expr = node.kind.unary_operator;
    return switch (unary_expr.operator) {
        .NOT => blk: {
            const operand_bool = switch (operand_value) {
                .Boolean => |b| b,
                else => return error.InvalidTypeForBinaryOperation,
            };
            break :blk .{ .Boolean = !operand_bool };
        },
        .BITWISE_NOT => .{ .Integer = ~try bitwiseOperand(operand_value) },
        .SUBTRACT => switch (operand_value) {
            .Integer => |i| .{ .Integer = 0 -% i },
            .Float => |f| .{ .Float = -f },
            else => return error.InvalidTypeForBinaryOperation,
        },
        else => return self.report(.unsupported_unary_operator, node.span, .{@tagName(unary_expr.operator)}),
    };
}

// Checks if a runtime value is truthy.
// This function is used to determine the truthiness of a value in conditional expressions.
// It returns true for non-zero integers, non-zero floats, non-empty strings, and true boolean values.
// All other values are considered falsey.
pub fn isTruthy(value: runtime.RuntimeValue) bool {
    return switch (value) {
        .Boolean => |b| b,
        .Integer => |i| i != 0,
        .Float => |f| f != 0.0,
        .String => |s| s.len != 0,
        .Array => |a| a.items.len != 0,
        .Map => |m| m.count() != 0,
        else => false, // Other types are considered falsey.
    };
}
