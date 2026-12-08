//! Struct and enum declarations, struct literals and member access.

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
            .tree = self.tree,
        };

        try functions.put(func_name, function_value);
    }

    // Struct values point to their type, so it must not move.
    const struct_type = try self.mem_alloc_arena.allocator().create(runtime.StructType);
    struct_type.* = .{
        .name = struct_name,
        .fields = field_names,
        .methods = functions,
        .environment = struct_env,
    };

    try env.declareType(struct_name, struct_type);

    return runtime.RuntimeValue.Null;
}

// Evaluates an enum declaration. The enum is defined as a constant, so `Color.RED` finds it.
pub fn evalEnumDeclaration(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const enum_decl = node.kind.enum_decl;
    const alloc = self.mem_alloc_arena.allocator();

    const variants = try alloc.alloc([]const u8, enum_decl.variants.len);
    for (enum_decl.variants, 0..) |variant_id, i| {
        variants[i] = try self.getIdentifierName(tree, variant_id);
    }

    // Methods keep this environment (and the scope the enum is declared in) alive.
    const enum_env = try self.newEnv(env);
    try self.markCaptured(enum_env);
    var methods = std.StringHashMap(runtime.FunctionValue).init(alloc);
    for (enum_decl.decls) |decl_id| {
        const decl = try self.getNode(tree, decl_id, node.span);
        const function_def = switch (decl.kind) {
            .function_def => |function_def| function_def,
            else => return self.report(.unsupported_node, decl.span, .{@tagName(decl.kind)}),
        };

        const param_names = try alloc.alloc([]const u8, function_def.parameters.len);
        for (function_def.parameters, 0..) |param, i| {
            const param_node = try self.getNode(tree, param, decl.span);
            param_names[i] = try self.getIdentifierName(tree, param_node.kind.parameter.name);
        }

        try methods.put(try self.getIdentifierName(tree, function_def.name), .{
            .parameters = param_names,
            .body_id = function_def.body,
            .environment = enum_env,
            .tree = self.tree,
        });
    }

    const enum_type = try alloc.create(runtime.EnumType);
    enum_type.* = .{
        .name = try self.getIdentifierName(tree, enum_decl.name),
        .variants = variants,
        .methods = methods,
    };

    try env.define(enum_type.name, .{ .Enum = enum_type }, false);
    return .Null;
}

// Evaluates a struct literal, e.g. `P { x: 1 }` or `#{ x: 1 }`.
pub fn evalStructLiteral(self: *Self, tree: *const ast.Tree, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const struct_literal = node.kind.struct_literal;
    // `null` for an anonymous struct literal (`#{ ... }`), which accepts any fields.
    var struct_type: ?*const runtime.StructType = null;
    if (struct_literal.target) |target| {
        const type_name_node = try self.getNode(tree, target, node.span);
        struct_type = switch (type_name_node.kind) {
            .variable_ref => |variable_ref| found: {
                const name = try self.getIdentifierName(tree, variable_ref);
                break :found env.getType(name) orelse return self.report(.unknown_struct_type, type_name_node.span, .{name});
            },
            // A struct from an imported file: `lib.P { ... }`.
            .member_access => |member_access| found: {
                const module = try self.evalNode(tree, member_access.target, env);
                const name = (try self.getNode(tree, member_access.member, node.span)).kind.identifier;
                if (module != .Module or !module.Module.hasExport(name)) return self.report(.unknown_struct_type, type_name_node.span, .{name});
                break :found module.Module.env.getType(name) orelse return self.report(.unknown_struct_type, type_name_node.span, .{name});
            },
            else => return self.report(.unknown_struct_type, type_name_node.span, .{@tagName(type_name_node.kind)}),
        };
    }

    const fields = try self.mem_alloc_arena.allocator().create(std.StringHashMap(runtime.RuntimeValue));
    fields.* = std.StringHashMap(runtime.RuntimeValue).init(self.mem_alloc_arena.allocator());

    for (struct_literal.fields) |field_id| {
        const field_node = try self.getNode(tree, field_id, node.span);
        const field_name = try self.getIdentifierName(tree, field_node.kind.field_def.name);

        if (struct_type) |st| if (!st.hasField(field_name)) {
            return self.report(.unknown_struct_field, field_node.span, .{ field_name, st.name });
        };

        const field_value = try self.copyValue(try self.evalNode(tree, field_node.kind.field_def.value, env));

        // Add the field to the struct value.
        try fields.put(field_name, field_value);
    }

    const struct_value = runtime.RuntimeValue{
        .Struct = runtime.StructValue{
            .type = struct_type,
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
    if (target == .Array or target == .String) {
        const name = member.kind.identifier;
        if (std.mem.eql(u8, name, "len")) {
            const len = if (target == .Array) target.Array.items.len else target.String.len;
            return .{ .Integer = @intCast(len) };
        }
        // Bind the method to this array or string.
        const methods = if (target == .Array) intrinsics.array_methods else intrinsics.string_methods;
        if (methods.get(name)) |method| {
            var bound = method;
            bound.this = if (target == .Array) .{ .array = target.Array } else .{ .string = target.String };
            return .{ .IntrinsicFunction = bound };
        }
    } else if (target == .Tuple and member.kind == .integer_literal) {
        if (member.kind.integer_literal >= target.Tuple.len) {
            return self.report(.tuple_index_out_of_bounds, node.span, .{member.kind.integer_literal});
        }

        return target.Tuple[member.kind.integer_literal];
    } else if (target == .Struct) {
        const field = target.Struct.fields.get(member.kind.identifier);
        if (field != null) return field.?;

        if (target.Struct.type) |struct_type| {
            if (struct_type.methods.get(member.kind.identifier)) |method| {
                // Bind the method to this struct. It may change it unless it is reached from a `const`.
                var bound = method;
                bound.this = .{ .@"struct" = target.Struct };
                if (try self.rootBinding(tree, member_access.target, env)) |root| bound.this_mutable = root.binding.is_mutable;
                return .{ .Function = bound };
            }
        }

        return self.report(.unknown_field_or_method, node.span, .{ member.kind.identifier, target.Struct.typeName() });
    }

    if (target == .Module) {
        const module = target.Module;
        const name = member.kind.identifier;
        if (module.env.values.get(name)) |binding| {
            if (module.hasExport(name)) return binding.value;
            return self.report(.private_module_member, node.span, .{ name, module.path });
        }
        return self.report(.unknown_module_member, node.span, .{ module.path, name });
    }
    if (target == .Enum) {
        const enum_type = target.Enum;
        const index = enum_type.variantIndex(member.kind.identifier) orelse
            return self.report(.unknown_enum_variant, node.span, .{ enum_type.name, member.kind.identifier });
        return .{ .EnumVariant = .{ .type = enum_type, .index = index } };
    }
    if (target == .EnumVariant) {
        const variant = target.EnumVariant;
        if (variant.type.methods.get(member.kind.identifier)) |method| {
            // Bind the method to this variant.
            var bound = method;
            bound.this = .{ .variant = variant };
            return .{ .Function = bound };
        }
        return self.report(.unknown_field_or_method, node.span, .{ member.kind.identifier, variant.type.name });
    }

    const member_name = if (member.kind == .identifier) member.kind.identifier else "member";
    return self.report(.member_access_on_non_struct, node.span, .{ member_name, @tagName(target) });
}
