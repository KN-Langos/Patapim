//! Struct declarations, literals and member access.

const std = @import("std");

const ast = @import("../../parse/ast.zig");
const Self = @import("../Interpreter.zig");
const intrinsics = @import("../intrinsics.zig");
const runtime = @import("../runtime.zig");

// Evaluates a struct declaration.
pub fn evalStructDeclaration(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const struct_decl = node.kind.struct_decl;

    const struct_name = try self.getIdentifierName(tree, struct_decl.name);

    // Structure that stores fields names init
    const field_names = try self.mem_alloc_arena.allocator().alloc([]const u8, struct_decl.fields.len);

    for (struct_decl.fields, 0..) |field_id, i| {
        const field_name = try self.getIdentifierName(tree, field_id);
        field_names[i] = field_name;
    }

    var functions = std.StringHashMap(runtime.FunctionValue).init(self.mem_alloc_arena.allocator());
    // Methods keep this environment (and the scope the struct is declared in) alive.
    const struct_env = try self.newEnv(env);
    try self.markCaptured(struct_env);

    for (struct_decl.decls) |decl_id| {
        const decl = try self.getNode(tree, decl_id, node.span);
        const decl_node = switch (decl.kind) {
            .function_def => |function_def| function_def,
            else => return self.report(.unsupported_node, decl.span, .{@tagName(decl.kind)}),
        };

        const func_name = try self.getIdentifierName(tree, decl_node.name);

        const param_names = try self.mem_alloc_arena.allocator().alloc([]const u8, decl_node.parameters.len);
        for (decl_node.parameters, 0..) |param, i| {
            const param_node = tree.getNode(param).?;
            const name = try self.getIdentifierName(tree, param_node.kind.parameter.name);
            param_names[i] = name;
        }

        // Create a new function value.
        const function_value = runtime.FunctionValue{
            .parameters = param_names,
            .body_id = decl_node.body,
            .environment = struct_env,
        };

        try functions.put(func_name, function_value);
    }

    // Create a new struct value.
    const struct_value = runtime.StructType{
        .name = struct_name,
        .fields = field_names,
        .methods = functions,
        .environment = struct_env,
    };

    try env.declareType(struct_name, struct_value);

    return runtime.RuntimeValue.Void;
}

// Evaluates a struct literal, e.g. `P { x: 1 }` or `#{ x: 1 }`.
pub fn evalStructLiteral(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const struct_literal = node.kind.struct_literal;
    // `null` for an anonymous struct literal (`#{ ... }`), which accepts any fields.
    var type_name: ?[]const u8 = null;
    var struct_type: ?runtime.StructType = null;
    if (struct_literal.target) |target| {
        const type_name_node = try self.getNode(tree, target, node.span);
        const name = try self.getIdentifierName(tree, type_name_node.kind.variable_ref);
        struct_type = env.getType(name) orelse return self.report(.unknown_struct_type, type_name_node.span, .{name});
        type_name = name;
    }

    var fields = std.StringHashMap(runtime.RuntimeValue).init(self.mem_alloc_arena.allocator());

    for (struct_literal.fields) |field_id| {
        const field_node = try self.getNode(tree, field_id, node.span);
        const field_name = try self.getIdentifierName(tree, field_node.kind.field_def.name);

        if (struct_type) |st| if (!st.hasField(field_name)) {
            return self.report(.unknown_struct_field, field_node.span, .{ field_name, type_name.? });
        };

        const field_value = try self.evalNode(tree, field_node.kind.field_def.value, env);

        // Add the field to the struct value.
        try fields.put(field_name, field_value);
    }

    const struct_value = runtime.RuntimeValue{
        .Struct = runtime.StructValue{
            .type_name = type_name,
            .fields = fields,
        },
    };

    return struct_value;
}

// Evaluates `target.member`: array members, tuple elements, struct fields and methods.
pub fn evalMemberAccess(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const member_access = node.kind.member_access;
    const member = try self.getNode(tree, member_access.member, node.span);

    const target = try self.evalNode(tree, member_access.target, env);
    env.this_context = target;
    if (target == .Array) {
        if (std.mem.eql(u8, member.kind.identifier, "len")) {
            return runtime.RuntimeValue{ .Integer = @intCast(target.Array.items.len) };
        }
        if (std.mem.eql(u8, member.kind.identifier, "push")) {
            return runtime.RuntimeValue{ .IntrinsicFunction = .{
                .ptr = intrinsics.arrayPush,
            } };
        }
    } else if (target == .Tuple and member.kind == .integer_literal) {
        if (member.kind.integer_literal >= target.Tuple.len) {
            return self.report(.tuple_index_out_of_bounds, node.span, .{member.kind.integer_literal});
        }

        return target.Tuple[member.kind.integer_literal];
    } else if (target == .Struct) {
        const field = target.Struct.fields.get(member.kind.identifier);
        if (field != null) return field.?;

        const struct_type = if (target.Struct.type_name) |name| env.getType(name) else null;

        if (struct_type != null) {
            const method = struct_type.?.methods.get(member.kind.identifier);
            if (method != null) {
                return runtime.RuntimeValue{
                    .Function = runtime.FunctionValue{
                        .parameters = method.?.parameters,
                        .body_id = method.?.body_id,
                        .environment = method.?.environment,
                    },
                };
            }
        }

        return self.report(.unknown_field_or_method, node.span, .{ member.kind.identifier, target.Struct.type_name orelse "anonymous struct" });
    }

    const member_name = if (member.kind == .identifier) member.kind.identifier else "member";
    return self.report(.member_access_on_non_struct, node.span, .{ member_name, @tagName(target) });
}
