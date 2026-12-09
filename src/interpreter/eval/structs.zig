//! Struct and enum declarations, struct literals and member access.

const std = @import("std");

const ast = @import("../../parse/ast.zig");
const Self = @import("../Interpreter.zig");
const functions_eval = @import("functions.zig");
const intrinsics = @import("../intrinsics.zig");
const runtime = @import("../runtime.zig");

// Evaluates a struct declaration.
pub fn evalStructDeclaration(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const struct_decl = node.kind.struct_decl;

    const struct_name = try self.getIdentifierName(struct_decl.name);

    // Structure that stores fields names init
    const field_names = try self.mem_alloc_arena.allocator().alloc([]const u8, struct_decl.fields.len);

    for (struct_decl.fields, 0..) |field_id, i| {
        const field_name = try self.getIdentifierName(field_id);
        field_names[i] = field_name;
    }

    var functions = std.StringHashMap(*const runtime.FunctionValue).init(self.mem_alloc_arena.allocator());
    // Methods keep this environment (and the scope the struct is declared in) alive.
    const struct_env = try self.newEnv(env);
    try self.markCaptured(struct_env);

    for (struct_decl.decls) |decl_id| {
        const decl = try self.getNode(decl_id, node.span);
        const decl_node = switch (decl.kind) {
            .function_def => |function_def| function_def,
            else => return self.report(.unsupported_node, decl.span, .{@tagName(decl.kind)}),
        };

        const func_name = try self.getIdentifierName(decl_node.name);
        try functions.put(func_name, try functions_eval.makeFunctionValue(self, decl_node.name, decl_node.parameters, decl_node.body, struct_env));
    }

    // Struct values point to their type, so it must not move.
    const struct_type = try self.mem_alloc_arena.allocator().create(runtime.StructType);
    struct_type.* = .{
        .name = struct_name,
        .fields = field_names,
        .methods = functions,
        .environment = struct_env,
    };

    env.declareType(struct_name, struct_type) catch |err| switch (err) {
        error.TypeAlreadyDeclared => return self.report(.already_declared, self.tree.getNodeUnsafe(struct_decl.name).span, .{struct_name}),
        else => return err,
    };

    return runtime.RuntimeValue.Null;
}

// Evaluates an enum declaration. The enum is defined as a constant, so `Color.RED` finds it.
pub fn evalEnumDeclaration(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const enum_decl = node.kind.enum_decl;
    const alloc = self.mem_alloc_arena.allocator();

    const variants = try alloc.alloc([]const u8, enum_decl.variants.len);
    for (enum_decl.variants, 0..) |variant_id, i| {
        variants[i] = try self.getIdentifierName(variant_id);
    }

    // Methods keep this environment (and the scope the enum is declared in) alive.
    const enum_env = try self.newEnv(env);
    try self.markCaptured(enum_env);
    var methods = std.StringHashMap(*const runtime.FunctionValue).init(alloc);
    for (enum_decl.decls) |decl_id| {
        const decl = try self.getNode(decl_id, node.span);
        const function_def = switch (decl.kind) {
            .function_def => |function_def| function_def,
            else => return self.report(.unsupported_node, decl.span, .{@tagName(decl.kind)}),
        };

        try methods.put(try self.getIdentifierName(function_def.name), try functions_eval.makeFunctionValue(self, function_def.name, function_def.parameters, function_def.body, enum_env));
    }

    const enum_type = try alloc.create(runtime.EnumType);
    enum_type.* = .{
        .name = try self.getIdentifierName(enum_decl.name),
        .variants = variants,
        .methods = methods,
    };

    try self.define(env, try self.symbolOf(enum_decl.name), .{ .Enum = enum_type }, false, self.tree.getNodeUnsafe(enum_decl.name).span);
    return .Null;
}

// Evaluates a struct literal, e.g. `P { x: 1 }` or `#{ x: 1 }`.
pub fn evalStructLiteral(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    const struct_literal = node.kind.struct_literal;
    // `null` for an anonymous struct literal (`#{ ... }`), which accepts any fields.
    var struct_type: ?*const runtime.StructType = null;
    if (struct_literal.target) |target| {
        const type_name_node = try self.getNode(target, node.span);
        struct_type = switch (type_name_node.kind) {
            .variable_ref => |variable_ref| found: {
                const name = try self.getIdentifierName(variable_ref);
                break :found env.getType(name) orelse return self.report(.unknown_struct_type, type_name_node.span, .{name});
            },
            // A struct from an imported file: `lib.P { ... }`.
            .member_access => |member_access| found: {
                const module = try self.evalNode(member_access.target, env);
                const name = (try self.getNode(member_access.member, node.span)).kind.identifier;
                if (module != .Module or !module.Module.hasExport(name)) return self.report(.unknown_struct_type, type_name_node.span, .{name});
                break :found module.Module.env.getType(name) orelse return self.report(.unknown_struct_type, type_name_node.span, .{name});
            },
            else => return self.report(.unknown_struct_type, type_name_node.span, .{@tagName(type_name_node.kind)}),
        };
    }

    const fields = try self.mem_alloc_arena.allocator().create(std.StringHashMap(runtime.RuntimeValue));
    fields.* = std.StringHashMap(runtime.RuntimeValue).init(self.mem_alloc_arena.allocator());

    for (struct_literal.fields) |field_id| {
        const field_node = try self.getNode(field_id, node.span);
        const field_name = try self.getIdentifierName(field_node.kind.field_def.name);

        if (struct_type) |st| if (!st.hasField(field_name)) {
            return self.report(.unknown_struct_field, field_node.span, .{ field_name, st.name });
        };

        if (fields.contains(field_name)) return self.report(.duplicate_struct_field, field_node.span, .{field_name});
        const field_value = try self.copyValue(try self.evalNode(field_node.kind.field_def.value, env));

        // Add the field to the struct value.
        try fields.put(field_name, field_value);
    }

    // Every declared field must be given (#178), so reading one can't fail later.
    if (struct_type) |st| if (fields.count() != st.fields.len) {
        var missing = std.ArrayList(u8).init(self.allocator);
        defer missing.deinit();
        var count: usize = 0;
        for (st.fields) |field| if (!fields.contains(field)) {
            try missing.writer().print("{s}'{s}'", .{ if (count == 0) "" else ", ", field });
            count += 1;
        };
        return self.report(.missing_struct_fields, node.span, .{ if (count == 1) "field" else "fields", missing.items, st.name });
    };

    const struct_value = runtime.RuntimeValue{
        .Struct = runtime.StructValue{
            .type = struct_type,
            .fields = fields,
        },
    };

    return struct_value;
}

// The result of `target.member`: a value, or a method together with the value it is called on.
pub const Member = union(enum) {
    value: runtime.RuntimeValue,
    method: struct { function: *const runtime.FunctionValue, this: runtime.This, this_mutable: bool = true },
    intrinsic: struct { function: *const runtime.IntrinsicFunctionValue, this: runtime.IntrinsicFunctionValue.Receiver },
};

// Evaluates `target.member` as a value. A method becomes a function bound to its target.
pub fn evalMemberAccess(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!runtime.RuntimeValue {
    switch (try evalMember(self, node, env)) {
        .value => |value| return value,
        .method => |method| {
            const bound = try self.mem_alloc_arena.allocator().create(runtime.FunctionValue);
            bound.* = method.function.*;
            bound.this = method.this;
            bound.this_mutable = method.this_mutable;
            return .{ .Function = bound };
        },
        .intrinsic => |method| {
            const bound = try self.mem_alloc_arena.allocator().create(runtime.IntrinsicFunctionValue);
            bound.* = method.function.*;
            bound.this = method.this;
            return .{ .IntrinsicFunction = bound };
        },
    }
}

// Evaluates `target.member`: array members, tuple elements, struct fields and methods.
// Methods aren't bound to a new function value here, so calling one (`p.get()`) allocates nothing.
pub fn evalMember(self: *Self, node: ast.Node, env: *runtime.Environment) Self.Error!Member {
    const member_access = node.kind.member_access;
    const member = try self.getNode(member_access.member, node.span);

    const target = try self.evalNode(member_access.target, env);
    if (target == .Array or target == .String) {
        const name = member.kind.identifier;
        if (std.mem.eql(u8, name, "len")) {
            const len = if (target == .Array) target.Array.items.len else target.String.len;
            return .{ .value = .{ .Integer = @intCast(len) } };
        }
        const methods = if (target == .Array) intrinsics.array_methods else intrinsics.string_methods;
        if (methods.getIndex(name)) |i| {
            const this: runtime.IntrinsicFunctionValue.Receiver = if (target == .Array) .{ .array = target.Array } else .{ .string = target.String };
            return .{ .intrinsic = .{ .function = &methods.values()[i], .this = this } };
        }
    } else if (target == .Map) {
        const name = member.kind.identifier;
        if (std.mem.eql(u8, name, "len")) return .{ .value = .{ .Integer = @intCast(target.Map.count()) } };
        if (intrinsics.map_methods.getIndex(name)) |i| {
            return .{ .intrinsic = .{ .function = &intrinsics.map_methods.values()[i], .this = .{ .map = target.Map } } };
        }
    } else if (target == .Tuple and member.kind == .integer_literal) {
        if (member.kind.integer_literal >= target.Tuple.len) {
            return self.report(.tuple_index_out_of_bounds, node.span, .{member.kind.integer_literal});
        }

        return .{ .value = target.Tuple[member.kind.integer_literal] };
    } else if (target == .Struct) {
        if (target.Struct.fields.get(member.kind.identifier)) |field| return .{ .value = field };

        if (target.Struct.type) |struct_type| {
            if (struct_type.methods.get(member.kind.identifier)) |method| {
                // The method may change the struct unless it is reached from a `const`.
                const mutable = if (try self.rootBinding(member_access.target, env)) |root| root.binding.is_mutable else true;
                return .{ .method = .{ .function = method, .this = .{ .@"struct" = target.Struct }, .this_mutable = mutable } };
            }
        }

        return self.report(.unknown_field_or_method, node.span, .{ member.kind.identifier, target.Struct.typeName() });
    }

    if (target == .Module) {
        const module = target.Module;
        const name = member.kind.identifier;
        if (module.env.getHere(try self.symbolOf(member_access.member))) |binding| {
            if (module.hasExport(name)) return .{ .value = binding.value };
            return self.report(.private_module_member, node.span, .{ name, module.path });
        }
        return self.report(.unknown_module_member, node.span, .{ module.path, name });
    }
    if (target == .Enum) {
        const enum_type = target.Enum;
        const index = enum_type.variantIndex(member.kind.identifier) orelse
            return self.report(.unknown_enum_variant, node.span, .{ enum_type.name, member.kind.identifier });
        return .{ .value = .{ .EnumVariant = .{ .type = enum_type, .index = index } } };
    }
    if (target == .EnumVariant) {
        const variant = target.EnumVariant;
        if (variant.type.methods.get(member.kind.identifier)) |method| {
            return .{ .method = .{ .function = method, .this = .{ .variant = variant } } };
        }
        return self.report(.unknown_field_or_method, node.span, .{ member.kind.identifier, variant.type.name });
    }

    const member_name = if (member.kind == .identifier) member.kind.identifier else "member";
    return self.report(.member_access_on_non_struct, node.span, .{ member_name, @tagName(target) });
}
