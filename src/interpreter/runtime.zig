const std = @import("std");

const common = @import("../common.zig");
const ast = @import("../parse/ast.zig");
const Interpreter = @import("Interpreter.zig");

pub const Error = error{
    UndeclaredVariable,
    VariableAlreadyDeclared,
    CannotModifyImmutableVariable,
    UnknownType,
    TypeAlreadyDeclared,
};

// Runtime values used during the execution of the program.
// These values are used in the interpreter and can be of different types.
// They are designed to be flexible and can represent integers, floats, booleans, and strings.
// The type of a runtime value. Declared separately so types inside `RuntimeValue`
// (like `IntrinsicFunctionValue.params`) can refer to it.
pub const ValueType = enum { Integer, Float, Boolean, String, Array, Tuple, Null, Function, NativeFunction, IntrinsicFunction, Struct, Enum, EnumVariant, Module, Map };

pub const RuntimeValue = union(ValueType) {
    Integer: i64,
    Float: f64,
    Boolean: bool,
    String: []const u8,
    Array: *std.ArrayList(RuntimeValue),
    Tuple: []const RuntimeValue,
    // `null`, also the result of a function without `return`.
    Null: void,
    // Larger values are kept behind pointers, so every value fits in 24 bytes (#185).
    Function: *const FunctionValue,
    NativeFunction: *const NativeFunctionValue,
    IntrinsicFunction: *const IntrinsicFunctionValue,
    Struct: StructValue,
    Enum: *const EnumType, // The enum itself, e.g. `Color` in `Color.RED`.
    EnumVariant: EnumVariantValue,
    Module: *const ModuleValue, // A file imported with `import "x.brr" as x;`.
    Map: *MapValue, // `#[key: value, ...]`. Maps are references, like arrays.

    // Converts the RuntimeValue to a string representation.
    // This is useful for debugging or displaying values.
    // It allocates memory for the string representation, so it should be used with care.
    pub fn toString(self: RuntimeValue, allocator: std.mem.Allocator) ![]u8 {
        var printing = std.ArrayList(*const anyopaque).init(allocator);
        defer printing.deinit();
        return self.toStringIn(allocator, &printing);
    }

    // `printing` holds the arrays and maps being printed, so one that contains itself
    // (they are references) prints as `[...]` or `#[...]` instead of recursing forever.
    fn toStringIn(self: RuntimeValue, allocator: std.mem.Allocator, printing: *std.ArrayList(*const anyopaque)) ![]u8 {
        return switch (self) {
            .Integer => |i| std.fmt.allocPrint(allocator, "{}", .{i}),
            .Float => |f| std.fmt.allocPrint(allocator, "{}", .{floatText(f)}),
            .Boolean => |b| std.fmt.allocPrint(allocator, "{}", .{b}),
            .String => |s| allocator.dupe(u8, s),
            .Map => |map| {
                for (printing.items) |outer| {
                    if (outer == @as(*const anyopaque, map)) return allocator.dupe(u8, "#[...]");
                }
                try printing.append(map);
                defer _ = printing.pop();

                var string = std.ArrayList(u8).init(allocator);
                defer string.deinit();
                try string.appendSlice("#[");
                var entries = map.iterator();
                var index: usize = 0;
                while (entries.next()) |entry| : (index += 1) {
                    const key = try entry.key_ptr.value().toStringIn(allocator, printing);
                    defer allocator.free(key);
                    const value = try entry.value_ptr.toStringIn(allocator, printing);
                    defer allocator.free(value);
                    try string.writer().print("{s}{s}: {s}", .{ if (index == 0) "" else ", ", key, value });
                }
                try string.append(']');
                return string.toOwnedSlice();
            },
            .Array => |array| {
                for (printing.items) |outer| {
                    if (outer == @as(*const anyopaque, array)) return allocator.dupe(u8, "[...]");
                }
                try printing.append(array);
                defer _ = printing.pop();

                var string = std.ArrayList(u8).init(allocator);
                defer string.deinit();

                try string.append('[');

                for (array.items, 0..) |element, index| {
                    const element_string = try element.toStringIn(allocator, printing);
                    defer allocator.free(element_string);

                    if (index != 0) try string.append(',');
                    try string.appendSlice(element_string);
                }
                try string.append(']');
                return string.toOwnedSlice();
            },
            .Tuple => |tuple| {
                var string = std.ArrayList(u8).init(allocator);
                defer string.deinit();

                try string.append('(');
                for (tuple, 0..) |el, i| {
                    const s = try el.toStringIn(allocator, printing);
                    defer allocator.free(s);

                    try string.appendSlice(s);
                    if (i != tuple.len - 1) try string.appendSlice(", ");
                }
                try string.append(')');
                return string.toOwnedSlice();
            },
            .Null => allocator.dupe(u8, "null"),
            .Function => |function| {
                var string = std.ArrayList(u8).init(allocator);
                errdefer string.deinit();
                try string.writer().print("fn{s}{s}(", .{ if (function.name != null) " " else "", function.name orelse "" });
                for (function.parameter_names, 0..) |name, i| try string.writer().print("{s}{s}", .{ if (i == 0) "" else ", ", name });
                try string.append(')');
                return string.toOwnedSlice();
            },
            .NativeFunction => |native| {
                var string = std.ArrayList(u8).init(allocator);
                errdefer string.deinit();
                try string.writer().print("native fn {s}(", .{native.name});
                for (native.parameters, 0..) |param, i| try string.writer().print("{s}{s}", .{ if (i == 0) "" else ", ", param.name });
                try string.append(')');
                return string.toOwnedSlice();
            },
            .IntrinsicFunction => |builtin| std.fmt.allocPrint(allocator, "builtin {s}", .{builtin.name}),
            .Module => |module| std.fmt.allocPrint(allocator, "module {s}", .{module.path}),
            .Enum => |enum_type| std.fmt.allocPrint(allocator, "enum {s}", .{enum_type.name}),
            .EnumVariant => |variant| std.fmt.allocPrint(allocator, "{s}.{s}", .{ variant.type.name, variant.name() }),
            .Struct => |struct_value| {
                var string = std.ArrayList(u8).init(allocator);
                defer string.deinit();

                try string.writer().print("{s} {{", .{if (struct_value.type) |t| t.name else "anonymous"});

                var fields = struct_value.fields.iterator();
                var first = true;

                while (fields.next()) |field| {
                    if (!first) {
                        try string.appendSlice(", ");
                    }
                    first = false;

                    try string.writer().print("{s}: ", .{field.key_ptr.*});

                    const value_string = try field.value_ptr.toStringIn(allocator, printing);
                    defer allocator.free(value_string);
                    try string.appendSlice(value_string);
                }

                try string.append('}');
                return string.toOwnedSlice();
            },
        };
    }
};

// A map: keys in insertion order (`ArrayHashMap`), so printing and `for` loops are predictable.
pub const MapValue = std.ArrayHashMap(MapKey, RuntimeValue, MapKey.Context, true);

// The values that can be map keys (#133). Floats aren't keys: NaN and 1 vs 1.0 make them unreliable.
pub const MapKey = union(enum) {
    string: []const u8,
    integer: i64,
    boolean: bool,
    variant: EnumVariantValue,

    // The key for `value`, or null if `value` can't be a key.
    pub fn from(runtime_value: RuntimeValue) ?MapKey {
        return switch (runtime_value) {
            .String => |s| .{ .string = s },
            .Integer => |i| .{ .integer = i },
            .Boolean => |b| .{ .boolean = b },
            .EnumVariant => |v| .{ .variant = v },
            else => null,
        };
    }

    pub fn value(self: MapKey) RuntimeValue {
        return switch (self) {
            .string => |s| .{ .String = s },
            .integer => |i| .{ .Integer = i },
            .boolean => |b| .{ .Boolean = b },
            .variant => |v| .{ .EnumVariant = v },
        };
    }

    pub const Context = struct {
        pub fn hash(_: Context, key: MapKey) u32 {
            var hasher = std.hash.Wyhash.init(@intFromEnum(key));
            switch (key) {
                .string => |s| hasher.update(s),
                .integer => |i| hasher.update(std.mem.asBytes(&i)),
                .boolean => |b| hasher.update(&.{@intFromBool(b)}),
                .variant => |v| {
                    hasher.update(std.mem.asBytes(&v.type));
                    hasher.update(std.mem.asBytes(&v.index));
                },
            }
            return @truncate(hasher.final());
        }

        pub fn eql(_: Context, a: MapKey, b: MapKey, _: usize) bool {
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            return switch (a) {
                .string => |s| std.mem.eql(u8, s, b.string),
                .integer => |i| i == b.integer,
                .boolean => |x| x == b.boolean,
                .variant => |v| v.type == b.variant.type and v.index == b.variant.index,
            };
        }
    };
};

// How floats are printed (#201): plain decimal for 1e-4 <= |x| < 1e16, otherwise the shortest
// form with an exponent, e.g. `1e300` and `1.5e-7`. Both forms parse back to the same float.
pub fn floatText(value: f64) FloatText {
    return .{ .value = value };
}

pub const FloatText = struct {
    value: f64,

    pub fn format(self: FloatText, comptime _: []const u8, _: std.fmt.FormatOptions, writer: anytype) !void {
        const magnitude = @abs(self.value);
        const plain = magnitude == 0 or !std.math.isFinite(self.value) or (magnitude >= 1e-4 and magnitude < 1e16);
        if (plain) try writer.print("{d}", .{self.value}) else try writer.print("{e}", .{self.value});
    }
};

// FunctionValue represents a function in the runtime.
// It contains the parameters of the function, the body of the function,
// and the environment in which the function was defined.
pub const FunctionValue = struct {
    name: ?[]const u8, // Null for closures.
    parameters: []const Symbol, // The parameters of the function.
    parameter_names: []const []const u8, // For printing the function.
    body_id: usize, // The function body node.
    environment: *Environment, // The environment in which the function was defined.
    tree: *const ast.Tree, // The tree (file) the function body is in.
    // For a method looked up on a struct or enum variant (`p.get`): the value it is called on.
    this: ?This = null,
    // Whether the method may change `this`. False when the struct is reached from a `const`.
    this_mutable: bool = true,
};

// The values native functions receive and return (#190). It has a fixed C layout, so native
// libraries written in C or Zig can declare it, and it doesn't change with `RuntimeValue`.
pub const NativeValue = extern struct {
    tag: Tag,
    payload: Payload,

    // Non-exhaustive: an unknown tag returned by a library is reported, not undefined behaviour.
    pub const Tag = enum(u32) { null = 0, integer = 1, float = 2, boolean = 3, string = 4, _ };
    pub const Payload = extern union {
        integer: i64,
        float: f64,
        boolean: bool,
        string: extern struct { ptr: [*]const u8, len: usize },
    };

    pub const @"null": NativeValue = .{ .tag = .null, .payload = .{ .integer = 0 } };
};

// The signature of a native function: arguments, their count, and where to write the result.
pub const NativeFn = *const fn ([*]const NativeValue, usize, *NativeValue) callconv(.C) void;

pub const NativeFunctionValue = struct {
    name: []const u8, // The name of the native function.
    parameters: []const Arg, // The parameters of the native function.
    fn_ptr: NativeFn,

    pub const Arg = struct {
        name: []const u8,
        type: ast.Type,
    };
};

pub const IntrinsicFunctionValue = struct {
    name: []const u8,
    // Called with `this`, the arguments, the interpreter and the call's span (for diagnostics).
    ptr: *const fn (?RuntimeValue, []const RuntimeValue, *Interpreter, common.Span) Interpreter.Error!RuntimeValue,
    // Argument types, checked before the call. `null` accepts any arguments.
    params: ?[]const ValueType = null,
    // For a method looked up on a value (`a.push`, `s.trim`): the value it is called on.
    this: ?Receiver = null,

    pub const Receiver = union(enum) {
        array: *std.ArrayList(RuntimeValue),
        string: []const u8,
        map: *MapValue,

        pub fn value(self: Receiver) RuntimeValue {
            return switch (self) {
                .array => |array| .{ .Array = array },
                .string => |string| .{ .String = string },
                .map => |map| .{ .Map = map },
            };
        }
    };
};

// Structs are values: copying the `StructValue` shares `fields`, so the interpreter
// copies structs with `Interpreter.copyValue` wherever it stores them.
pub const StructValue = struct {
    type: ?*const StructType, // `null` for an anonymous struct literal (`#{ ... }`).
    fields: *std.StringHashMap(RuntimeValue), // The fields of the structure, mapped by field names.

    pub fn typeName(self: StructValue) []const u8 {
        return if (self.type) |t| t.name else "anonymous struct";
    }
};

// VariableBinding represents a binding of a variable to a runtime value.
// It holds the value of the variable and a flag indicating if the variable is mutable.
// This is used in the environment to manage variable states during execution.
// The `is_mutable` field indicates whether the variable can be modified.
pub const VariableBinding = struct {
    value: RuntimeValue,
    is_mutable: bool, // Indicates if the variable can be modified.
};

// StructType represents a structure type in the runtime.
// The value a struct or enum method is called on.
pub const This = union(enum) {
    @"struct": StructValue,
    variant: EnumVariantValue,

    pub fn value(self: This) RuntimeValue {
        return switch (self) {
            .@"struct" => |struct_value| .{ .Struct = struct_value },
            .variant => |variant| .{ .EnumVariant = variant },
        };
    }
};

pub const EnumType = struct {
    name: []const u8,
    variants: []const []const u8,
    methods: std.StringHashMap(*const FunctionValue),

    pub fn variantIndex(self: *const EnumType, name: []const u8) ?usize {
        for (self.variants, 0..) |variant, i| {
            if (std.mem.eql(u8, variant, name)) return i;
        }
        return null;
    }
};

// An imported file. Its exports are read from its top-level scope when accessed,
// so `x.count` sees changes made by the file's own functions.
pub const ModuleValue = struct {
    path: []const u8,
    env: *Environment, // The file's top-level scope.
    exports: []const []const u8, // Names of the file's top-level definitions.

    pub fn hasExport(self: ModuleValue, name: []const u8) bool {
        for (self.exports) |exported| {
            if (std.mem.eql(u8, exported, name)) return true;
        }
        return false;
    }
};

// One variant of an enum, e.g. `Color.RED`.
pub const EnumVariantValue = struct {
    type: *const EnumType,
    index: usize,

    pub fn name(self: EnumVariantValue) []const u8 {
        return self.type.variants[self.index];
    }
};

pub const StructType = struct {
    name: []const u8, // The name of the structure.
    fields: [][]const u8, // The fields of the structure, represented as a list of field names.
    methods: std.StringHashMap(*const FunctionValue), // The methods of the structure, mapped by method names.
    environment: *Environment, // The environment in which the structure was defined.

    pub fn hasField(self: *const StructType, field_name: []const u8) bool {
        for (self.fields) |field| {
            if (std.mem.eql(u8, field, field_name)) {
                return true;
            }
        }
        return false;
    }
};

// A variable name, interned: every distinct name gets one number (#187).
// Scopes compare these numbers instead of hashing and comparing strings.
pub const Symbol = u32;

// The interned names, shared by all files of a run.
pub const Symbols = struct {
    names: std.ArrayListUnmanaged([]const u8) = .empty,
    ids: std.StringHashMapUnmanaged(Symbol) = .empty,

    pub fn deinit(self: *Symbols, allocator: std.mem.Allocator) void {
        self.names.deinit(allocator);
        self.ids.deinit(allocator);
    }

    // The symbol of `name`, creating it the first time.
    pub fn intern(self: *Symbols, allocator: std.mem.Allocator, text: []const u8) !Symbol {
        const entry = try self.ids.getOrPut(allocator, text);
        if (!entry.found_existing) {
            entry.value_ptr.* = @intCast(self.names.items.len);
            try self.names.append(allocator, text);
        }
        return entry.value_ptr.*;
    }

    // The symbol of `name`, if any scope or reference ever used it.
    pub fn find(self: *const Symbols, text: []const u8) ?Symbol {
        return self.ids.get(text);
    }

    pub fn name(self: *const Symbols, symbol: Symbol) []const u8 {
        return self.names.items[symbol];
    }
};

// A scope: its variables, struct types, and the scope it is nested in.
// Variables are kept in a list and found by comparing symbols. Scopes hold few variables,
// so this is faster than a hash map; a scope with hundreds of names would be slower to search.
pub const Environment = struct {
    allocator: std.mem.Allocator,
    parent: ?*Environment,
    entries: std.ArrayListUnmanaged(Entry) = .empty,
    types: std.StringHashMap(*const StructType), // This is used to store struct types.
    // Set when a function or struct type keeps a pointer to this environment.
    // Captured environments are owned by the interpreter and freed only at its end.
    captured: bool = false,

    pub const Entry = struct {
        symbol: Symbol,
        binding: VariableBinding,
    };

    pub fn init(allocator: std.mem.Allocator, parent: ?*Environment) !Environment {
        return .{
            .allocator = allocator,
            .parent = parent,
            .types = std.StringHashMap(*const StructType).init(allocator),
        };
    }

    pub fn deinit(self: *Environment) void {
        self.entries.deinit(self.allocator);
        self.types.deinit();
    }

    // The binding of `symbol` in this scope only.
    pub fn getHere(self: *Environment, symbol: Symbol) ?*VariableBinding {
        for (self.entries.items) |*entry| {
            if (entry.symbol == symbol) return &entry.binding;
        }
        return null;
    }

    // The binding of `symbol`, looking in parent scopes too.
    pub fn getBinding(self: *Environment, symbol: Symbol) ?*VariableBinding {
        var env: ?*Environment = self;
        while (env) |current| : (env = current.parent) {
            if (current.getHere(symbol)) |binding| return binding;
        }
        return null;
    }

    pub fn get(self: *Environment, symbol: Symbol) ?RuntimeValue {
        return if (self.getBinding(symbol)) |binding| binding.value else null;
    }

    // Changes the value of an existing variable, in this scope or a parent.
    pub fn set(self: *Environment, symbol: Symbol, value: RuntimeValue) !void {
        const binding = self.getBinding(symbol) orelse return error.UndeclaredVariable;
        if (!binding.is_mutable) return error.CannotModifyImmutableVariable;
        binding.value = value;
    }

    // Declares a new variable in this scope. Declaring a name twice in one scope is an error.
    pub fn define(self: *Environment, symbol: Symbol, value: RuntimeValue, is_mutable: bool) !void {
        if (self.getHere(symbol) != null) return error.VariableAlreadyDeclared;
        try self.entries.append(self.allocator, .{ .symbol = symbol, .binding = .{ .value = value, .is_mutable = is_mutable } });
    }

    // Declares a new type in the environment.
    // It adds a new struct type to the environment's types map.
    pub fn declareType(self: *Environment, name: []const u8, typeValue: *const StructType) !void {
        if (self.types.contains(name)) {
            return error.TypeAlreadyDeclared; // Type already exists, cannot redefine
        }

        try self.types.put(name, typeValue);
    }

    // Gets a type by its name from the environment.
    // It first checks the current environment for the type.
    // If the type is not found, it checks the parent environment recursively.
    // If the type is not found in any environment, it returns an error.
    pub fn getType(self: *const Environment, name: []const u8) ?*const StructType {
        if (self.types.get(name)) |typeValue| return typeValue;
        if (self.parent) |parent_env| return parent_env.getType(name);
        return null;
    }
};
