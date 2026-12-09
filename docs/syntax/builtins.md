# Built-in Functions

Built-in functions are available everywhere, without any declaration or import.

## `print`
Writes all arguments to standard output, separated by spaces. No newline is added.

```
print("Hello", "Patapim");  // Hello Patapim
print(1, 2.5, true);        // 1 2.5 true
```

## `println`
Same as `print`, followed by a newline. Without arguments it prints an empty line.

```
brr name = "Patapim";
println("Hello", name);     // Hello Patapim
println([1, 2], (3, "x"));  // [1,2] (3, x)
println();                  // empty line
```

## `input`
Reads one line from standard input and returns it without the line ending (`\n` or `\r\n`).
With an argument, prints it first as a prompt, without a newline. Returns `null` at the end of the input.

```
brr name = input("Name? ");
println("Hello", name);

brr line = input();
while (line != null) {    // read until the end of the input
    println(line);
    line = input();
}
```

## `len`
The length of a string (in bytes), an array, a tuple or a map. Same as `x.len`.

```
len("hello");     // 5
len("é");         // 2, a string's length counts bytes
len([1, 2, 3]);   // 3
len((1, "a"));    // 2
len(#["a": 1]);   // 1
```

## `type`
The name of a value's type, as a string.

| Value | `type(value)` |
|---|---|
| `1`, `1.5`, `true`, `"s"` | `"int"`, `"float"`, `"bool"`, `"string"` |
| `[1]`, `(1, 2)`, `#[1: 2]`, `null` | `"array"`, `"tuple"`, `"map"`, `"null"` |
| functions, closures, built-ins, native functions | `"function"` |
| a struct, e.g. `Point { x: 1 }` | its name: `"Point"` |
| an anonymous struct, `#{ x: 1 }` | `"struct"` |
| an enum variant, e.g. `Color.RED` | the enum's name: `"Color"` |
| an enum itself, `Color` | `"enum"` |
| an imported module | `"module"` |

```
if (type(x) == "string") { println("x is a string"); }
```

## `str`
Converts any value to a string, exactly as `print` shows it.

```
str(42) + "!";      // "42!"
str([1, "a"]);      // "[1,a]"
str(null);          // "null"
```

## `int`
Converts a float, boolean or string to an integer.

- Floats are truncated toward zero: `int(3.9)` is `3`, `int(-3.9)` is `-3`.
- Booleans: `int(true)` is `1`, `int(false)` is `0`.
- Strings use the same syntax as integer literals: `"42"`, `"-7"`, `"0xff"`, `"0b101"`, `"1_000"`.
- Returns `null` if the string isn't an integer (`"4.5"`, `" 4"`, `"abc"`) or the float doesn't fit in 64 bits.

```
brr n = int(input("How many? "));
if (n == null) { println("Not a number."); }
```

## `float`
Converts an integer or string to a float. Returns `null` if the string isn't a number.

```
float(2);         // 2.0 (printed as 2)
float("1.5");     // 1.5
float("1e3");     // 1000.0 (printed as 1000)
float("abc");     // null
```

Strings are not trimmed: use `s.trim()` first if the text may contain spaces.

## `sqrt`
The square root of an integer or float, as a float. Returns `null` for negative numbers.

```
sqrt(16);     // 4.0 (printed as 4)
sqrt(2);      // 1.4142135623730951
sqrt(-1);     // null
```

More math functions are in the standard library: `import "math.brr" as math;` (see [Standard Library](../stdlib.md)).

## Shadowing
Built-ins behave like names defined outside of the whole program.
A variable or function with the same name hides the built-in in its scope:

```
fn print(x) {
    // custom logging
}
print(1); // calls the function above
```
