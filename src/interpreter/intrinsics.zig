const std = @import("std");

const common = @import("../common.zig");
const Interpreter = @import("Interpreter.zig");
const Error = Interpreter.Error;
const runtime = @import("runtime.zig");
const RuntimeValue = runtime.RuntimeValue;
const Span = common.Span;

// Built-in functions available in every program.
// They are looked up only when a name is not defined in any scope,
// so user definitions with the same name shadow them.
pub const builtins = std.StaticStringMap(runtime.IntrinsicFunctionValue).initComptime(.{
    .{ "print", runtime.IntrinsicFunctionValue{ .name = "print", .ptr = print } },
    .{ "println", runtime.IntrinsicFunctionValue{ .name = "println", .ptr = println } },
});

// Methods of arrays, e.g. `a.push(1)`. `len` is a field, see `evalMemberAccess`.
pub const array_methods = std.StaticStringMap(runtime.IntrinsicFunctionValue).initComptime(.{
    .{ "push", runtime.IntrinsicFunctionValue{ .name = "push", .ptr = arrayPush } },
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
