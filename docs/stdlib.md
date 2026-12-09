# Standard Library

The standard library is a set of Patapim files in the `lib/` folder. `zig build` installs it next to the Patapim executable (`zig-out/bin/lib/`), where imports look for it, so it can be imported from any project:

```
import "math.brr" as math;
println(math.max(3, 7));    // 7
```

A file of the same name in your project, or in a folder listed in `PATAPIM_PATH`, is found first and replaces the library file (see [Imports](syntax/imports.md)).

The library is written in Patapim itself, so the files in `lib/` are also examples of Patapim code.

## `math.brr`
| Name | Description | Example |
|---|---|---|
| `PI`, `E` | the constants π and e | `math.PI` → `3.141592653589793` |
| `abs(x)` | absolute value | `math.abs(-3)` → `3` |
| `min(a, b)`, `max(a, b)` | the smaller / larger of two numbers | `math.max(3, 7.5)` → `7.5` |
| `clamp(x, low, high)` | `x` limited to `low..high`, both included | `math.clamp(15, 0, 10)` → `10` |
| `pow(base, exp)` | `base` to the power of the integer `exp`; a negative `exp` gives a float; `null` if `exp` isn't an integer | `math.pow(2, 10)` → `1024`, `math.pow(2, -2)` → `0.25` |
| `floor(x)`, `ceil(x)` | the nearest integer below / above | `math.floor(-2.2)` → `-3`, `math.ceil(2.1)` → `3` |
| `round(x)` | the nearest integer; halves round away from zero | `math.round(2.5)` → `3`, `math.round(-2.5)` → `-3` |

- `floor`, `ceil` and `round` return integers. A float too large to be an integer (beyond about 9.2e18) is returned unchanged.
- Integer results of `pow` wrap around past 64 bits, like the `*` operator.
- The square root is the built-in [`sqrt(x)`](syntax/builtins.md#sqrt).

## `strings.brr`
Strings are bytes (see [Strings](syntax/strings.md)): lengths and widths count bytes, and `reverse` reverses bytes, so it is only right for ASCII text.

| Function | Description | Example |
|---|---|---|
| `repeat(s, n)` | `s` repeated `n` times | `strings.repeat("ab", 3)` → `"ababab"` |
| `padLeft(s, width, fill)` | `fill` added in front until `s` is `width` long | `strings.padLeft("7", 3, "0")` → `"007"` |
| `padRight(s, width, fill)` | `fill` added after until `s` is `width` long | `strings.padRight("ab", 4, ".")` → `"ab.."` |
| `reverse(s)` | `s` backwards | `strings.reverse("hello")` → `"olleh"` |
| `isDigit(s)` | whether `s` is not empty and has only the digits 0-9 | `strings.isDigit("123")` → `true` |
| `isAlpha(s)` | whether `s` is not empty and has only ASCII letters | `strings.isAlpha("abc")` → `true` |

`padLeft` and `padRight` return strings already `width` long unchanged; `fill` should be one character.

## `arrays.brr`
See also the [array methods](syntax/arrays.md#methods) (`map`, `filter`, `reduce`, `sort`, ...).

| Function | Description | Example |
|---|---|---|
| `range(n)` | the integers from 0 up to, not including, `n` | `arrays.range(4)` → `[0,1,2,3]` |
| `sum(a)` | the sum of the elements; 0 if empty | `arrays.sum([1, 2, 3])` → `6` |
| `product(a)` | the product of the elements; 1 if empty | `arrays.product([2, 3, 4])` → `24` |
| `zip(a, b)` | tuples of elements at the same index, as long as the shorter array | `arrays.zip([1, 2], ["a", "b"])` → `[(1, a),(2, b)]` |

## Adding to the Library
Add a `.brr` file to `lib/`, mark what it exports with `pub`, and add cases for every exported function to the import tests in `src/interpreter/tests.zig` (`.stdlib = true`). Then document it on this page.
