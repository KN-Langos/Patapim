const std = @import("std");

const common = @import("../common.zig");
const Interpreter = @import("Interpreter.zig");
const Error = Interpreter.Error;
const runtime = @import("runtime.zig");
const RuntimeValue = runtime.RuntimeValue;
const Span = common.Span;
const operators = @import("eval/operators.zig");

// Built-in functions available in every program.
// They are looked up only when a name is not defined in any scope,
// so user definitions with the same name shadow them.
pub const builtins = std.StaticStringMap(runtime.IntrinsicFunctionValue).initComptime(.{
    .{ "print", runtime.IntrinsicFunctionValue{ .name = "print", .ptr = print } },
    .{ "println", runtime.IntrinsicFunctionValue{ .name = "println", .ptr = println } },
    .{ "input", runtime.IntrinsicFunctionValue{ .name = "input", .ptr = input } },
    .{ "len", runtime.IntrinsicFunctionValue{ .name = "len", .ptr = len } },
    .{ "type", runtime.IntrinsicFunctionValue{ .name = "type", .ptr = typeName } },
    .{ "str", runtime.IntrinsicFunctionValue{ .name = "str", .ptr = str } },
    .{ "int", runtime.IntrinsicFunctionValue{ .name = "int", .ptr = int } },
    .{ "float", runtime.IntrinsicFunctionValue{ .name = "float", .ptr = float } },
    .{ "sqrt", runtime.IntrinsicFunctionValue{ .name = "sqrt", .ptr = sqrt } },
});

// Methods of arrays, e.g. `a.push(1)`. `len` is a field, see `evalMemberAccess`.
pub const array_methods = std.StaticStringMap(runtime.IntrinsicFunctionValue).initComptime(.{
    .{ "push", runtime.IntrinsicFunctionValue{ .name = "push", .ptr = arrayPush } },
    .{ "pop", runtime.IntrinsicFunctionValue{ .name = "pop", .ptr = arrayPop, .params = &.{} } },
    .{ "insert", runtime.IntrinsicFunctionValue{ .name = "insert", .ptr = arrayInsert } },
    .{ "remove", runtime.IntrinsicFunctionValue{ .name = "remove", .ptr = arrayRemove, .params = &.{.Integer} } },
    .{ "contains", runtime.IntrinsicFunctionValue{ .name = "contains", .ptr = arrayContains } },
    .{ "indexOf", runtime.IntrinsicFunctionValue{ .name = "indexOf", .ptr = arrayIndexOf } },
    .{ "slice", runtime.IntrinsicFunctionValue{ .name = "slice", .ptr = arraySlice, .params = &.{ .Integer, .Integer } } },
    .{ "reverse", runtime.IntrinsicFunctionValue{ .name = "reverse", .ptr = arrayReverse, .params = &.{} } },
    .{ "join", runtime.IntrinsicFunctionValue{ .name = "join", .ptr = arrayJoin, .params = &.{.String} } },
    .{ "map", runtime.IntrinsicFunctionValue{ .name = "map", .ptr = arrayMap } },
    .{ "filter", runtime.IntrinsicFunctionValue{ .name = "filter", .ptr = arrayFilter } },
    .{ "reduce", runtime.IntrinsicFunctionValue{ .name = "reduce", .ptr = arrayReduce } },
    .{ "sort", runtime.IntrinsicFunctionValue{ .name = "sort", .ptr = arraySort } },
});

// Methods of maps, e.g. `m.has(key)`. `len` is a field, see `evalMember`.
pub const map_methods = std.StaticStringMap(runtime.IntrinsicFunctionValue).initComptime(.{
    .{ "has", runtime.IntrinsicFunctionValue{ .name = "has", .ptr = mapHas } },
    .{ "remove", runtime.IntrinsicFunctionValue{ .name = "remove", .ptr = mapRemove } },
    .{ "keys", runtime.IntrinsicFunctionValue{ .name = "keys", .ptr = mapKeys, .params = &.{} } },
    .{ "values", runtime.IntrinsicFunctionValue{ .name = "values", .ptr = mapValues, .params = &.{} } },
});

// Methods of strings, e.g. `s.trim()`. `len` is a field, see `evalMemberAccess`.
// Strings are bytes: lengths and indexes count bytes, not characters.
pub const string_methods = std.StaticStringMap(runtime.IntrinsicFunctionValue).initComptime(.{
    .{ "contains", runtime.IntrinsicFunctionValue{ .name = "contains", .ptr = contains, .params = &.{.String} } },
    .{ "startsWith", runtime.IntrinsicFunctionValue{ .name = "startsWith", .ptr = startsWith, .params = &.{.String} } },
    .{ "endsWith", runtime.IntrinsicFunctionValue{ .name = "endsWith", .ptr = endsWith, .params = &.{.String} } },
    .{ "indexOf", runtime.IntrinsicFunctionValue{ .name = "indexOf", .ptr = indexOf, .params = &.{.String} } },
    .{ "split", runtime.IntrinsicFunctionValue{ .name = "split", .ptr = split, .params = &.{.String} } },
    .{ "trim", runtime.IntrinsicFunctionValue{ .name = "trim", .ptr = trim, .params = &.{} } },
    .{ "toUpper", runtime.IntrinsicFunctionValue{ .name = "toUpper", .ptr = toUpper, .params = &.{} } },
    .{ "toLower", runtime.IntrinsicFunctionValue{ .name = "toLower", .ptr = toLower, .params = &.{} } },
    .{ "slice", runtime.IntrinsicFunctionValue{ .name = "slice", .ptr = slice, .params = &.{ .Integer, .Integer } } },
});

fn arrayPush(this: ?RuntimeValue, values: []const RuntimeValue, interpreter: *Interpreter, _: Span) Error!RuntimeValue {
    var array = this.?.Array;
    for (values) |value| try array.append(try interpreter.copyValue(value));
    return .Null;
}

// Array methods. Argument types listed in `params` are checked by the caller; the others here.
// Methods that call a function (`map`, `filter`, `reduce`) visit only the elements the array
// had when they started, and stop early if the function makes the array shorter.

fn arrayPop(this: ?RuntimeValue, _: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    return this.?.Array.pop() orelse interpreter.report(.pop_empty_array, span, .{});
}

// `a.insert(i, x)`: inserts `x` before index `i`; `i` may be `a.len` to append.
fn arrayInsert(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    const array = this.?.Array;
    try expectArgCount(interpreter, span, args, 2);
    const index = try expectIndex(interpreter, span, args[0], array.items.len + 1);
    try array.insert(index, try interpreter.copyValue(args[1]));
    return .Null;
}

// `a.remove(i)`: removes the element at `i` and returns it.
fn arrayRemove(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    const array = this.?.Array;
    return array.orderedRemove(try expectIndex(interpreter, span, args[0], array.items.len));
}

fn arrayContains(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectArgCount(interpreter, span, args, 1);
    return .{ .Boolean = findElement(this.?.Array.items, args[0]) != null };
}

// Index of the first element equal to the argument (by `==`), or `null`.
fn arrayIndexOf(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectArgCount(interpreter, span, args, 1);
    const index = findElement(this.?.Array.items, args[0]) orelse return .Null;
    return .{ .Integer = @intCast(index) };
}

// Values that `==` can't compare (e.g. a string and a number) are not equal.
fn findElement(items: []const RuntimeValue, value: RuntimeValue) ?usize {
    for (items, 0..) |item, i| {
        if (operators.valuesEqual(item, value) orelse false) return i;
    }
    return null;
}

// `a.slice(start, end)`: a new array with the elements from `start` up to, not including, `end`.
fn arraySlice(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    const items = this.?.Array.items;
    const start = args[0].Integer;
    const end = args[1].Integer;
    if (start < 0 or end < start or end > items.len) {
        return interpreter.report(.slice_out_of_bounds, span, .{ start, end, items.len });
    }
    const result = try newArray(interpreter);
    for (items[@intCast(start)..@intCast(end)]) |item| try result.append(try interpreter.copyValue(item));
    return .{ .Array = result };
}

fn arrayReverse(this: ?RuntimeValue, _: []const RuntimeValue, _: *Interpreter, _: Span) Error!RuntimeValue {
    std.mem.reverse(RuntimeValue, this.?.Array.items);
    return .Null;
}

// `a.join(separator)`: the elements as strings, like `print` shows them, with `separator` between.
fn arrayJoin(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, _: Span) Error!RuntimeValue {
    var result = std.ArrayList(u8).init(interpreter.mem_alloc_arena.allocator());
    for (this.?.Array.items, 0..) |item, i| {
        if (i != 0) try result.appendSlice(args[0].String);
        if (item == .String) {
            try result.appendSlice(item.String);
        } else {
            const text = try item.toString(interpreter.allocator);
            defer interpreter.allocator.free(text);
            try result.appendSlice(text);
        }
    }
    return .{ .String = result.items };
}

// `a.map(f)`: a new array with `f(element)` for each element.
fn arrayMap(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    const array = this.?.Array;
    try expectArgCount(interpreter, span, args, 1);
    const result = try newArray(interpreter);
    const count = array.items.len;
    var i: usize = 0;
    while (i < count and i < array.items.len) : (i += 1) {
        const value = try interpreter.callValue(args[0], &.{array.items[i]}, span);
        try result.append(try interpreter.copyValue(value));
    }
    return .{ .Array = result };
}

// `a.filter(f)`: a new array with the elements for which `f(element)` is true (like an `if` condition).
fn arrayFilter(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    const array = this.?.Array;
    try expectArgCount(interpreter, span, args, 1);
    const result = try newArray(interpreter);
    const count = array.items.len;
    var i: usize = 0;
    while (i < count and i < array.items.len) : (i += 1) {
        const item = array.items[i];
        if (operators.isTruthy(try interpreter.callValue(args[0], &.{item}, span))) try result.append(try interpreter.copyValue(item));
    }
    return .{ .Array = result };
}

// `a.reduce(f, initial)`: `f(f(f(initial, a[0]), a[1]), ...)`; `initial` for an empty array.
fn arrayReduce(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    const array = this.?.Array;
    try expectArgCount(interpreter, span, args, 2);
    var accumulator = args[1];
    const count = array.items.len;
    var i: usize = 0;
    while (i < count and i < array.items.len) : (i += 1) {
        accumulator = try interpreter.callValue(args[0], &.{ accumulator, array.items[i] }, span);
    }
    return accumulator;
}

// `a.sort()` sorts numbers or strings in ascending order. `a.sort(before)` sorts any elements:
// `before(x, y)` is true (like an `if` condition) if `x` belongs before `y`. The sort is stable.
fn arraySort(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    const array = this.?.Array;
    if (args.len > 1) return interpreter.report(.argument_count_mismatch, span, .{ 1, args.len });

    // Sort a copy: the compare function could change the array while it is being sorted.
    const items = try interpreter.allocator.dupe(RuntimeValue, array.items);
    defer interpreter.allocator.free(items);

    if (args.len == 0) {
        const all_strings = items.len > 0 and items[0] == .String;
        for (items) |item| {
            const ok = if (all_strings) item == .String else item == .Integer or item == .Float;
            if (!ok) return interpreter.report(.unsortable_array, span, .{ @tagName(items[0]), @tagName(item) });
        }
        if (all_strings) std.mem.sort(RuntimeValue, items, {}, stringLess) else std.mem.sort(RuntimeValue, items, {}, numberLess);
    } else {
        var context: SortContext = .{ .interpreter = interpreter, .before = args[0], .span = span };
        std.mem.sort(RuntimeValue, items, &context, SortContext.lessThan);
        if (context.err) |err| return err;
    }

    array.clearRetainingCapacity();
    try array.appendSlice(items);
    return .Null;
}

const SortContext = struct {
    interpreter: *Interpreter,
    before: RuntimeValue,
    span: Span,
    // The first error from the compare function. The sort can't stop, so later compares are skipped.
    err: ?Error = null,

    fn lessThan(self: *SortContext, a: RuntimeValue, b: RuntimeValue) bool {
        if (self.err != null) return false;
        const result = self.interpreter.callValue(self.before, &.{ a, b }, self.span) catch |err| {
            self.err = err;
            return false;
        };
        return operators.isTruthy(result);
    }
};

fn numberLess(_: void, a: RuntimeValue, b: RuntimeValue) bool {
    if (a == .Integer and b == .Integer) return a.Integer < b.Integer;
    return asFloat(a) < asFloat(b);
}

fn asFloat(value: RuntimeValue) f64 {
    return if (value == .Integer) @floatFromInt(value.Integer) else value.Float;
}

fn stringLess(_: void, a: RuntimeValue, b: RuntimeValue) bool {
    return std.mem.order(u8, a.String, b.String) == .lt;
}

fn newArray(interpreter: *Interpreter) Error!*std.ArrayList(RuntimeValue) {
    const alloc = interpreter.mem_alloc_arena.allocator();
    const array = try alloc.create(std.ArrayList(RuntimeValue));
    array.* = .init(alloc);
    return array;
}

fn expectArgCount(interpreter: *Interpreter, span: Span, args: []const RuntimeValue, count: usize) Error!void {
    if (args.len != count) return interpreter.report(.argument_count_mismatch, span, .{ count, args.len });
}

// The argument as an index below `limit`.
fn expectIndex(interpreter: *Interpreter, span: Span, arg: RuntimeValue, limit: usize) Error!usize {
    if (arg != .Integer) return interpreter.report(.argument_type_mismatch, span, .{ 1, "an integer", @tagName(arg) });
    if (arg.Integer < 0 or arg.Integer >= limit) return interpreter.report(.index_out_of_bounds, span, .{arg.Integer});
    return @intCast(arg.Integer);
}

// Map methods (#133).

fn mapHas(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectArgCount(interpreter, span, args, 1);
    return .{ .Boolean = this.?.Map.contains(try mapKey(interpreter, span, args[0])) };
}

// `m.remove(key)`: removes the key and returns its value, or `null` if it wasn't there.
// The other keys keep their order.
fn mapRemove(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectArgCount(interpreter, span, args, 1);
    const removed = this.?.Map.fetchOrderedRemove(try mapKey(interpreter, span, args[0])) orelse return .Null;
    return removed.value;
}

// `m.keys()`: a new array with the keys, in insertion order.
fn mapKeys(this: ?RuntimeValue, _: []const RuntimeValue, interpreter: *Interpreter, _: Span) Error!RuntimeValue {
    const result = try newArray(interpreter);
    for (this.?.Map.keys()) |key| try result.append(key.value());
    return .{ .Array = result };
}

// `m.values()`: a new array with the values, in insertion order.
fn mapValues(this: ?RuntimeValue, _: []const RuntimeValue, interpreter: *Interpreter, _: Span) Error!RuntimeValue {
    const result = try newArray(interpreter);
    for (this.?.Map.values()) |value| try result.append(try interpreter.copyValue(value));
    return .{ .Array = result };
}

// `value` as a map key, or a diagnostic if it can't be one.
pub fn mapKey(interpreter: *Interpreter, span: Span, value: RuntimeValue) Error!runtime.MapKey {
    return runtime.MapKey.from(value) orelse interpreter.report(.invalid_map_key, span, .{@tagName(value)});
}

// Argument types of the string methods are checked by the caller (`params`).

fn contains(this: ?RuntimeValue, args: []const RuntimeValue, _: *Interpreter, _: Span) Error!RuntimeValue {
    return .{ .Boolean = std.mem.indexOf(u8, this.?.String, args[0].String) != null };
}

fn startsWith(this: ?RuntimeValue, args: []const RuntimeValue, _: *Interpreter, _: Span) Error!RuntimeValue {
    return .{ .Boolean = std.mem.startsWith(u8, this.?.String, args[0].String) };
}

fn endsWith(this: ?RuntimeValue, args: []const RuntimeValue, _: *Interpreter, _: Span) Error!RuntimeValue {
    return .{ .Boolean = std.mem.endsWith(u8, this.?.String, args[0].String) };
}

// Index of the first occurrence, or `null` if there is none.
fn indexOf(this: ?RuntimeValue, args: []const RuntimeValue, _: *Interpreter, _: Span) Error!RuntimeValue {
    const index = std.mem.indexOf(u8, this.?.String, args[0].String) orelse return .Null;
    return .{ .Integer = @intCast(index) };
}

// Splits on every occurrence of the separator. An empty separator splits into single bytes.
fn split(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, _: Span) Error!RuntimeValue {
    const string = this.?.String;
    const separator = args[0].String;

    const alloc = interpreter.mem_alloc_arena.allocator();
    const parts = try alloc.create(std.ArrayList(RuntimeValue));
    parts.* = .init(alloc);

    if (separator.len == 0) {
        for (0..string.len) |i| try parts.append(.{ .String = string[i..][0..1] });
    } else {
        var iterator = std.mem.splitSequence(u8, string, separator);
        while (iterator.next()) |part| try parts.append(.{ .String = part });
    }
    return .{ .Array = parts };
}

fn trim(this: ?RuntimeValue, _: []const RuntimeValue, _: *Interpreter, _: Span) Error!RuntimeValue {
    return .{ .String = std.mem.trim(u8, this.?.String, &std.ascii.whitespace) };
}

// Only ASCII letters change case.
fn toUpper(this: ?RuntimeValue, _: []const RuntimeValue, interpreter: *Interpreter, _: Span) Error!RuntimeValue {
    return .{ .String = try std.ascii.allocUpperString(interpreter.mem_alloc_arena.allocator(), this.?.String) };
}

fn toLower(this: ?RuntimeValue, _: []const RuntimeValue, interpreter: *Interpreter, _: Span) Error!RuntimeValue {
    return .{ .String = try std.ascii.allocLowerString(interpreter.mem_alloc_arena.allocator(), this.?.String) };
}

// `s.slice(start, end)`: the bytes from `start` up to, not including, `end`.
fn slice(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    const string = this.?.String;
    const start = args[0].Integer;
    const end = args[1].Integer;
    if (start < 0 or end < start or end > string.len) {
        return interpreter.report(.slice_out_of_bounds, span, .{ start, end, string.len });
    }
    return .{ .String = string[@intCast(start)..@intCast(end)] };
}

// `print(a, b, ...)`: writes all arguments separated by spaces.
pub fn print(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, _: Span) Error!RuntimeValue {
    _ = this;
    try writeValues(interpreter, args, "");
    return .Null;
}

// `println(a, b, ...)`: like `print`, followed by a newline.
pub fn println(this: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, _: Span) Error!RuntimeValue {
    _ = this;
    try writeValues(interpreter, args, "\n");
    return .Null;
}

// `input()` or `input(prompt)`: one line from the input, without the line ending.
// The prompt is printed first, without a newline. `null` at the end of the input.
fn input(_: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    if (args.len > 1) return interpreter.report(.argument_count_mismatch, span, .{ 1, args.len });
    if (args.len == 1) {
        if (args[0] != .String) return typeError(interpreter, span, "a string", args[0]);
        try writeValues(interpreter, args, "");
    }

    const stdin = std.io.getStdIn().reader();
    const reader = interpreter.input orelse stdin.any();
    const line = reader.readUntilDelimiterOrEofAlloc(interpreter.mem_alloc_arena.allocator(), '\n', std.math.maxInt(usize)) catch
        return error.InputError;
    return .{ .String = std.mem.trimRight(u8, line orelse return .Null, "\r") };
}

// `len(x)`: the length of a string (in bytes), array or tuple, like `x.len`.
fn len(_: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectOneArgument(interpreter, span, args);
    return .{ .Integer = @intCast(switch (args[0]) {
        .String => |string| string.len,
        .Array => |array| array.items.len,
        .Tuple => |tuple| tuple.len,
        .Map => |map| map.count(),
        else => return typeError(interpreter, span, "a string, array, tuple or map", args[0]),
    }) };
}

// `type(x)`: the name of the value's type, e.g. "int" or the name of its struct.
fn typeName(_: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectOneArgument(interpreter, span, args);
    return .{ .String = switch (args[0]) {
        .Integer => "int",
        .Float => "float",
        .Boolean => "bool",
        .String => "string",
        .Array => "array",
        .Tuple => "tuple",
        .Null => "null",
        .Function, .NativeFunction, .IntrinsicFunction => "function",
        .Struct => |value| if (value.type) |struct_type| struct_type.name else "struct",
        .Enum => "enum",
        .EnumVariant => |variant| variant.type.name,
        .Module => "module",
        .Map => "map",
    } };
}

// `str(x)`: `x` as a string, exactly as `print` shows it.
fn str(_: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectOneArgument(interpreter, span, args);
    if (args[0] == .String) return args[0];
    return .{ .String = try args[0].toString(interpreter.mem_alloc_arena.allocator()) };
}

// `int(x)`: an integer from a float (truncated), a boolean or a string ("42", "-7", "0xff").
// `null` if the string isn't an integer, or the float is out of range.
fn int(_: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectOneArgument(interpreter, span, args);
    return switch (args[0]) {
        .Integer => args[0],
        .Boolean => |b| .{ .Integer = @intFromBool(b) },
        // Bounds as floats: -2^63 is exact, 2^63 is the first float too large for an i64.
        .Float => |f| if (f >= -0x1p63 and f < 0x1p63) .{ .Integer = @intFromFloat(f) } else .Null,
        .String => |s| if (std.fmt.parseInt(i64, s, 0)) |i| .{ .Integer = i } else |_| .Null,
        else => typeError(interpreter, span, "a float, bool or string", args[0]),
    };
}

// `float(x)`: a float from an integer or a string ("1.5", "-2", "1e3"). `null` if the string isn't a number.
fn float(_: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectOneArgument(interpreter, span, args);
    return switch (args[0]) {
        .Float => args[0],
        .Integer => |i| .{ .Float = @floatFromInt(i) },
        .String => |s| if (std.fmt.parseFloat(f64, s)) |f| .{ .Float = f } else |_| .Null,
        else => typeError(interpreter, span, "an integer or string", args[0]),
    };
}

// `sqrt(x)`: the square root of an integer or float, as a float. `null` for negative numbers.
fn sqrt(_: ?RuntimeValue, args: []const RuntimeValue, interpreter: *Interpreter, span: Span) Error!RuntimeValue {
    try expectOneArgument(interpreter, span, args);
    const x: f64 = switch (args[0]) {
        .Integer => |i| @floatFromInt(i),
        .Float => |f| f,
        else => return typeError(interpreter, span, "a number", args[0]),
    };
    return if (x < 0) .Null else .{ .Float = @sqrt(x) };
}

fn expectOneArgument(interpreter: *Interpreter, span: Span, args: []const RuntimeValue) Error!void {
    if (args.len != 1) return interpreter.report(.argument_count_mismatch, span, .{ 1, args.len });
}

fn typeError(interpreter: *Interpreter, span: Span, expected: []const u8, got: RuntimeValue) Error {
    return interpreter.report(.argument_type_mismatch, span, .{ 1, expected, @tagName(got) });
}

fn writeValues(interpreter: *Interpreter, args: []const RuntimeValue, end: []const u8) Error!void {
    const stdout = std.io.getStdOut().writer();
    const out = interpreter.output orelse stdout.any();

    for (args, 0..) |arg, i| {
        const text = try arg.toString(interpreter.allocator);
        defer interpreter.allocator.free(text);
        out.print("{s}{s}", .{ if (i == 0) "" else " ", text }) catch return error.OutputError;
    }
    out.writeAll(end) catch return error.OutputError;
}
