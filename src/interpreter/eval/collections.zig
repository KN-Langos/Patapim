//! Arrays, tuples and indexing.

const std = @import("std");

const ast = @import("../../parse/ast.zig");
const Self = @import("../Interpreter.zig");
const runtime = @import("../runtime.zig");

pub fn evalArrayLiteral(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const array_literal = node.kind.array_literal;

    // Arrays live for the whole run, as they may outlive this scope.
    const alloc = self.mem_alloc_arena.allocator();
    var return_array = try alloc.create(std.ArrayList(runtime.RuntimeValue));
    return_array.* = .init(alloc);

    for (array_literal.elements) |element| {
        try return_array.append(try self.copyValue(try self.evalNode(tree, element, env)));
    }

    if (array_literal.spread == null) {
        return runtime.RuntimeValue{
            .Array = return_array,
        };
    }

    return self.report(.unsupported_node, node.span, .{@tagName(node.kind)});
}

// Evaluates a tuple literal.
pub fn evalTuple(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const tuple = node.kind.tuple;
    const count = tuple.expressions.len;
    const elements = try self.mem_alloc_arena.allocator().alloc(runtime.RuntimeValue, count);

    for (tuple.expressions, 0..) |expr_id, i| {
        elements[i] = try self.copyValue(try self.evalNode(tree, expr_id, env));
    }

    return runtime.RuntimeValue{ .Tuple = elements };
}

pub fn evalIndexedAccess(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const index_access = node.kind.indexed_access;
    const index = try self.evalNode(tree, index_access.index, env);
    const target = try self.evalNode(tree, index_access.target, env);

    const len = switch (target) {
        .Array => |array| array.items.len,
        .String => |string| string.len,
        else => return self.report(.not_indexable, node.span, .{@tagName(target)}),
    };
    if (index != .Integer) {
        return self.report(.index_not_integer, node.span, .{@tagName(index)});
    }

    if (index.Integer < 0 or index.Integer >= len) {
        return self.report(.index_out_of_bounds, node.span, .{index.Integer});
    }

    const usize_index: usize = @intCast(index.Integer);

    return switch (target) {
        .Array => |array| array.items[usize_index],
        // A one-byte string.
        .String => |string| .{ .String = string[usize_index..][0..1] },
        else => unreachable,
    };
}
