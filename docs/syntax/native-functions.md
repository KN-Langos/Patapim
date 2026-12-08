# Native Functions

Native functions allow Patapim to call compiled code from shared libraries, enabling high-performance operations and system-level integrations.

## Declaration Syntax
```
// Bind specific function from library
native "lib.so/add" fn myAdd();

// Bind specific function from library with the same name as a function name
native "lib.so" fn add();
```

### Supported Argument Types (Optional)
```
int       // Integer values
float     // Floating-point numbers
bool      // Boolean values
string    // Text data
function  // Callable functions
array     // Ordered collections
tuple     // Fixed-size mixed collections
unknown   // Dynamic typing (default)
```

A typed parameter checks the argument's type before the call. Only **integers, floats, booleans, strings and `null`** can actually be passed to native code (see below); other values are reported as an error at the call.

### Values Passed to Native Code
Native functions receive and return `NativeValue`s. They have a fixed C layout, independent of how the interpreter stores values internally:

| `tag` | Type | `payload` field |
|---|---|---|
| 0 | `null` | none |
| 1 | integer | `integer: i64` |
| 2 | float | `float: f64` |
| 3 | boolean | `boolean: bool` |
| 4 | string | `string: { ptr, len }`, UTF-8 bytes, **not** null-terminated |

```zig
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
```

The same in C:

```c
typedef struct {
    uint32_t tag;  // 0 null, 1 integer, 2 float, 3 boolean, 4 string
    union {
        int64_t integer;
        double floating;
        bool boolean;
        struct { const char *ptr; size_t len; } string;
    } payload;
} NativeValue;
```

- Arguments are only valid during the call. A string argument points into the interpreter's memory: copy it to keep it.
- A returned string is copied by the interpreter when the function returns, so it must stay valid until then (for example a static string, or memory the library keeps).
- `result` starts as `null`; a function that doesn't set it returns `null`.
- A result with an unknown `tag` is reported as an error.

### Function Signature
```zig
export fn functionName(args: [*]const NativeValue, args_len: usize, result: *NativeValue) callconv(.C) void;
```
```c
void functionName(const NativeValue *args, size_t args_len, NativeValue *result);
```

### Complete Example
See [`spec/examples/nativeLib.zig`](../../spec/examples/nativeLib.zig).

#### 1. Patapim Declaration
```
native "nativeLib.dll" fn add(x, y);       // nativeLib.so on Linux
native "nativeLib.dll/add" fn plus(a: int, b: int);

println(add(2, 3));    // 5
```

#### 2. Zig Implementation
```zig
const NativeValue = extern struct { ... }; // as above

export fn add(args: [*]const NativeValue, args_len: usize, result: *NativeValue) callconv(.C) void {
    if (args_len != 2 or args[0].tag != .integer or args[1].tag != .integer) return; // result stays null
    result.* = .{ .tag = .integer, .payload = .{ .integer = args[0].payload.integer + args[1].payload.integer } };
}
```

#### 3. Building the Library
```bash
zig build-lib -dynamic -O ReleaseFast nativeLib.zig
```

## Best Practices
- Check `args_len` and each argument's `tag` before reading its payload.
- Leave `result` as `null`, rather than panicking, to signal invalid arguments: a panic in a native function ends the whole program.
