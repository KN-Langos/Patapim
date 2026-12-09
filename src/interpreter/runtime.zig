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
pub const ValueType = enum { Integer, Float, Boolean, String, Array, Tuple, Null, Function, NativeFunction, IntrinsicFunction, Struct, Enum, EnumVariant, Module };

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

    // Converts the RuntimeValue to a string representation.
    // This is useful for debugging or displaying values.
    // It allocates memory for the string representation, so it should be used with care.
    pub fn toString(self: RuntimeValue, allocator: std.mem.Allocator) ![]u8 {
        var printing = std.ArrayList(*const std.ArrayList(RuntimeValue)).init(allocator);
        defer printing.deinit();
        return self.toStringIn(allocator, &printing);
    }

    // `printing` holds the arrays being printed, so an array that contains itself
    // (arrays are references) prints as `[...]` instead of recursing forever.
    fn toStringIn(self: RuntimeValue, allocator: std.mem.Allocator, printing: *std.ArrayList(*const std.ArrayList(RuntimeValue))) ![]u8 {
        return switch (self) {
            .Integer => |i| std.fmt.allocPrint(allocator, "{}", .{i}),
            .Float => |f| std.fmt.allocPrint(allocator, "{d}", .{f}),
            .Boolean => |b| std.fmt.allocPrint(allocator, "{}", .{b}),
            .String => |s| allocator.dupe(u8, s),
            .Array => |array| {
                for (printing.items) |outer| {
                    if (outer == array) return allocator.dupe(u8, "[...]");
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
            .Function => |function| std.fmt.allocPrint(allocator, "Function with body id {}", .{function.body_id}),
            .NativeFunction => |native| std.fmt.allocPrint(allocator, "Native function: {s} from library.", .{native.name}),
            .IntrinsicFunction => |ptr| std.fmt.allocPrint(allocator, "Intrinsic function at {*}", .{ptr.ptr}),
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

// FunctionValue represents a function in the runtime.
// It contains the parameters of the function, the body of the function,
// and the environment in which the function was defined.
pub const FunctionValue = struct {
    parameters: [][]const u8, // The parameters of the function.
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
    // Called with `this`, the arguments, the interpreter and the call's span (for diagnostics).
    ptr: *const fn (?RuntimeValue, []const RuntimeValue, *Interpreter, common.Span) Interpreter.Error!RuntimeValue,
    // Argument types, checked before the call. `null` accepts any arguments.
    params: ?[]const ValueType = null,
    // For a method looked up on a value (`a.push`, `s.trim`): the value it is called on.
    this: ?Receiver = null,

    pub const Receiver = union(enum) {
        array: *std.ArrayList(RuntimeValue),
        string: []const u8,

        pub fn value(self: Receiver) RuntimeValue {
            return switch (self) {
                .array => |array| .{ .Array = array },
                .string => |string| .{ .String = string },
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

// Environment represents a runtime environment that holds variable bindings.
// It is a stack of environments where each environment can have its own set of variable bindings.
// This allows for nested scopes and variable shadowing.
// The environment can be used to look up variable values during the execution of the program.
// It supports parent environments, allowing for variable lookups in outer scopes.
// The environment is mutable, allowing for variable assignments and updates.
// It uses a hash map to store variable names and their corresponding runtime values.
// The environment can be initialized with a parent environment, allowing for nested scopes.
// It can be deinitialized to free up resources.
// The environment can be used to get and set variable values, supporting both retrieval and assignment.
pub const Environment = struct {
    parent: ?*Environment,
    values: std.StringHashMap(VariableBinding),
    types: std.StringHashMap(*const StructType), // This is used to store struct types.
    // Set when a function or struct type keeps a pointer to this environment.
    // Captured environments are owned by the interpreter and freed only at its end.
    captured: bool = false,

    // Initializes a new environment with an optional parent environment.
    // The parent environment allows for variable lookups in outer scopes.
    // It returns an error if the initialization fails.
    pub fn init(allocator: std.mem.Allocator, parent: ?*Environment) !Environment {
        return Environment{
            .parent = parent,
            .values = std.StringHashMap(VariableBinding).init(allocator),
            .types = std.StringHashMap(*const StructType).init(allocator),
        };
    }

    // Deinitializes the environment, freeing up resources.
    // It deinitializes the values hash map, which releases any allocated memory.
    // This should be called when the environment is no longer needed.
    pub fn deinit(self: *Environment) void {
        self.values.deinit();
        self.types.deinit();
    }

    // Gets the value associated with the given key in the environment.
    // It first checks the current environment for the key.
    // If the key is not found, it checks the parent environment recursively.
    // If the key is not found in any environment, it returns null.
    pub fn get(self: *const Environment, key: []const u8) ?RuntimeValue {
        if (self.values.get(key)) |binding| return binding.value;
        if (self.parent) |parent_env| return parent_env.get(key);
        return null;
    }

    // Gets the binding of `key`, looking in parent environments too.
    pub fn getBinding(self: *Environment, key: []const u8) ?*VariableBinding {
        if (self.values.getPtr(key)) |binding| return binding;
        if (self.parent) |parent_env| return parent_env.getBinding(key);
        return null;
    }

    // Sets the value for the given key in the environment.
    // It updates the value in the current environment.
    // If the key does not exist, it checks the parent environment recursively.
    // If the key is not found in any environment, it returns an error.
    pub fn set(self: *Environment, key: []const u8, value: RuntimeValue) !void {
        if (self.values.getPtr(key)) |binding| {
            if (!binding.is_mutable) {
                return error.CannotModifyImmutableVariable;
            }
            binding.value = value;
            return;
        } else if (self.parent) |parent_env| {
            try parent_env.set(key, value); // Recurse upward if shadowed
        } else {
            return error.UndeclaredVariable;
        }
    }

    // Defines a new variable in the environment.
    // It checks if the variable already exists and returns an error if it does.
    // If the variable does not exist, it adds a new entry to the environment.
    pub fn define(self: *Environment, key: []const u8, value: RuntimeValue, is_mutable: bool) !void {
        if (self.values.contains(key)) {
            return error.VariableAlreadyDeclared;
        }
        // If the key already exists, we do not allow redefining it.
        // This is to prevent accidental overwriting of existing variables.
        try self.values.put(key, .{
            .value = value,
            .is_mutable = is_mutable,
        });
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
