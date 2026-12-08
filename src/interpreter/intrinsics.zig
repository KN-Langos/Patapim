const std = @import("std");

const Interpreter = @import("Interpreter.zig");
const Error = Interpreter.Error;
const runtime = @import("runtime.zig");

// Built-in functions available in every program.
// They are looked up only when a name is not defined in any scope,
// so user definitions with the same name shadow them.
pub const builtins = std.StaticStringMap(runtime.IntrinsicFunctionValue).initComptime(.{
    .{ "print", runtime.IntrinsicFunctionValue{ .ptr = print } },
    .{ "println", runtime.IntrinsicFunctionValue{ .ptr = println } },
});

pub fn arrayPush(this: ?runtime.RuntimeValue, values: []const runtime.RuntimeValue, interpreter: *Interpreter) Error!runtime.RuntimeValue {
    _ = interpreter;
    var array = this.?.Array;
    // TODO: Handle errors.
    try array.appendSlice(values);
    return .Void;
}

// `print(a, b, ...)`: writes all arguments separated by spaces.
pub fn print(this: ?runtime.RuntimeValue, args: []const runtime.RuntimeValue, interpreter: *Interpreter) Error!runtime.RuntimeValue {
    _ = this;
    try writeValues(interpreter, args, "");
    return .Void;
}

// `println(a, b, ...)`: like `print`, followed by a newline.
pub fn println(this: ?runtime.RuntimeValue, args: []const runtime.RuntimeValue, interpreter: *Interpreter) Error!runtime.RuntimeValue {
    _ = this;
    try writeValues(interpreter, args, "\n");
    return .Void;
}

fn writeValues(interpreter: *Interpreter, args: []const runtime.RuntimeValue, end: []const u8) Error!void {
    const stdout = std.io.getStdOut().writer();
    const out = interpreter.output orelse stdout.any();

    for (args, 0..) |arg, i| {
        const text = try arg.toString(interpreter.allocator);
        defer interpreter.allocator.free(text);
        out.print("{s}{s}", .{ if (i == 0) "" else " ", text }) catch return error.OutputError;
    }
    out.writeAll(end) catch return error.OutputError;
}
