//! Arrays, tuples and indexing.

const std = @import("std");

const ast = @import("../../parse/ast.zig");
const Self = @import("../Interpreter.zig");
const runtime = @import("../runtime.zig");
const intrinsics = @import("../intrinsics.zig");

pub fn evalArrayLiteral(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const array_literal = node.kind.array_literal;

    // Arrays live for the whole run, as they may outlive this scope.
    const alloc = self.mem_alloc_arena.allocator();
    var return_array = try alloc.create(std.ArrayList(runtime.RuntimeValue));
    return_array.* = .init(alloc);

    for (array_literal.elements) |element| {
        try return_array.append(try self.copyValue(try self.evalNode(element, env)));
    }

    if (array_literal.spread == null) {
        return runtime.RuntimeValue{
            .Array = return_array,
        };
    }

    return self.report(.unsupported_node, node.span, .{@tagName(node.kind)});
}

// Evaluates a map literal, `#[key: value, ...]` (#133).
pub fn evalMapLiteral(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    // Maps live for the whole run, like arrays.
    const alloc = self.mem_alloc_arena.allocator();
    const map = try alloc.create(runtime.MapValue);
    map.* = .init(alloc);

    for (node.kind.map_literal.entries) |entry_id| {
        const entry_node = try self.getNode(entry_id, node.span);
        const entry = entry_node.kind.map_entry;
        const key_span = (try self.getNode(entry.key, node.span)).span;
        const key = try intrinsics.mapKey(self, key_span, try self.evalNode(entry.key, env));
        const slot = try map.getOrPut(key);
        if (slot.found_existing) {
            return self.report(.duplicate_map_key, key_span, .{try key.value().toString(alloc)});
        }
        slot.value_ptr.* = try self.copyValue(try self.evalNode(entry.value, env));
    }
    return .{ .Map = map };
}

// Evaluates a tuple literal.
pub fn evalTuple(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const tuple = node.kind.tuple;
    const count = tuple.expressions.len;
    const elements = try self.mem_alloc_arena.allocator().alloc(runtime.RuntimeValue, count);

    for (tuple.expressions, 0..) |expr_id, i| {
        elements[i] = try self.copyValue(try self.evalNode(expr_id, env));
    }

    return runtime.RuntimeValue{ .Tuple = elements };
}

pub fn evalIndexedAccess(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const index_access = node.kind.indexed_access;
    const index = try self.evalNode(index_access.index, env);
    const target = try self.evalNode(index_access.target, env);

    // A missing key reads as `null`; `m.has(key)` tells it from a stored `null`.
    if (target == .Map) return target.Map.get(try intrinsics.mapKey(self, node.span, index)) orelse .Null;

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
