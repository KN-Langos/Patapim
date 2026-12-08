// An example native library for Patapim (see docs/syntax/native-functions.md).
// Build it with `zig build-lib -dynamic -O ReleaseFast nativeLib.zig`, then:
//     native "nativeLib.dll" fn add(x, y);   // nativeLib.so on Linux
//     println(add(2, 3));                     // 5

// The values native functions receive and return. Must match `runtime.NativeValue`.
pub const NativeValue = extern struct {
    tag: Tag,
    payload: extern union {
        integer: i64,
        float: f64,
        boolean: bool,
        string: extern struct { ptr: [*]const u8, len: usize },
    },

    pub const Tag = enum(u32) { null = 0, integer = 1, float = 2, boolean = 3, string = 4, _ };
};

// Adds two integers. Returns null for anything else.
export fn add(args: [*]const NativeValue, args_len: usize, result: *NativeValue) callconv(.C) void {
    if (args_len != 2 or args[0].tag != .integer or args[1].tag != .integer) return;
    result.* = .{ .tag = .integer, .payload = .{ .integer = args[0].payload.integer +% args[1].payload.integer } };
}

// Returns a greeting. The string is static, so it stays valid after the call.
export fn greeting(args: [*]const NativeValue, args_len: usize, result: *NativeValue) callconv(.C) void {
    _ = args;
    _ = args_len;
    const text = "Hello from native code!";
    result.* = .{ .tag = .string, .payload = .{ .string = .{ .ptr = text.ptr, .len = text.len } } };
}
