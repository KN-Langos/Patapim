# Strings

Strings hold text and are written in double quotes. They can't be changed: string methods return new strings.

```
brr name = "Patapim";
brr greeting = "Hello, " + name;   // "Hello, Patapim"
brr line = "count: " + 3;          // "count: 3"
```

## Bytes, Not Characters
Lengths and indexes count **bytes**. For plain ASCII text a byte is a character, but other characters take several bytes:

```
brr a = "abc".len;   // 3
brr b = "zó".len;    // 3: 'ó' takes 2 bytes
```

## Length and Indexing
```
brr s = "hello";
brr n = s.len;    // 5
brr c = s[1];     // "e", a one-byte string
s[0] = "j";       // error: strings can't be changed
```

Indexing past the end, or with a negative index, is an error.

Looping over a string goes through its bytes:

```
for (c in "hi") {
    println(c);   // "h", then "i"
}
```

## Methods
| Method | Returns | Example |
|---|---|---|
| `s.contains(sub)` | whether `sub` occurs in `s` | `"hello".contains("ell")` → `true` |
| `s.startsWith(prefix)` | whether `s` starts with `prefix` | `"hello".startsWith("he")` → `true` |
| `s.endsWith(suffix)` | whether `s` ends with `suffix` | `"hello".endsWith("lo")` → `true` |
| `s.indexOf(sub)` | index of the first `sub`, or `null` | `"hello".indexOf("l")` → `2` |
| `s.split(sep)` | array of the parts between each `sep` | `"a,b,,c".split(",")` → `["a", "b", "", "c"]` |
| `s.trim()` | `s` without leading and trailing whitespace | `"  hi \n".trim()` → `"hi"` |
| `s.toUpper()` | `s` in upper case | `"Hi 1".toUpper()` → `"HI 1"` |
| `s.toLower()` | `s` in lower case | `"Hi 1".toLower()` → `"hi 1"` |
| `s.slice(start, end)` | the bytes from `start` up to, not including, `end` | `"hello".slice(1, 3)` → `"el"` |

- `split("")` splits into single bytes: `"abc".split("")` → `["a", "b", "c"]`.
- `toUpper` and `toLower` change only the ASCII letters `a`–`z` and `A`–`Z`.
- `slice` needs `0 <= start <= end <= s.len`; anything else is an error.
- Passing the wrong number or type of arguments is an error, e.g. `"abc".contains(1)`.

Methods can be chained, and work on literals too:

```
brr s = "  Hello, Patapim  ";
brr parts = s.trim().split(", ");
println(parts[1].toUpper(), s.len);   // PATAPIM 18
```
