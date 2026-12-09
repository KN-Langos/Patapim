# Errors

Runtime errors, like dividing by zero or indexing past the end of an array, normally end the program. `try` / `catch` handles them, and `throw` raises your own.

```
fn parseAge(text) {
    brr age = int(text);
    if (age == null) {
        throw "not an age: " + text;
    }
    return age;
}

try {
    println(parseAge("31"));    // 31
    println(parseAge("abc"));   // jumps to catch
    println("not printed");
} catch (e) {
    println(e.message);         // not an age: abc
}
```

## `try` / `catch`
```
try {
    // code that may fail
} catch (e) {
    // runs only if the code above failed
}
```

- If the `try` block finishes without an error, the `catch` block is skipped.
- On an error, the rest of the `try` block is skipped and the `catch` block runs. Changes made before the error are kept.
- Errors from called functions are caught too, however deep the call, including callbacks like the function given to `map`.
- `(e)` is optional: `catch { ... }` handles the error without looking at it.
- `break`, `continue` and `return` inside `try` work as usual; they are not errors.
- An error in the `catch` block itself goes to the next enclosing `try`, so `catch` can rethrow with `throw`.

## The Error Value
`e` is always a struct with three fields:

| Field | Runtime error | `throw value;` |
|---|---|---|
| `e.message` | the error's message, e.g. `"Division by zero."` | `value` if it is a string, otherwise `value` printed as text |
| `e.code` | the diagnostic code, e.g. `"I025"` | `null` |
| `e.value` | `null` | the thrown value |

```
try {
    brr x = 1 / 0;
} catch (e) {
    println(e.code, e.message);   // I025 Division by zero.
}

try {
    throw #{ field: "age", reason: "negative" };
} catch (e) {
    println(e.value.reason);      // negative
}
```

## `throw`
`throw value;` raises an error with any value: a string, a number, a struct, ...

A `throw` that no `try` catches ends the program like any other runtime error, as I050 `Uncaught error: <value>`.

## What Can Be Caught
Every runtime error of the interpreter (the `I` codes) can be caught, except internal interpreter errors (I001, I004–I008), which mean a bug in Patapim rather than in the program.

These end the program even inside `try`:

- errors found before the program runs: syntax errors (`P` codes), unknown names (A001);
- a module that fails to import (A002, A003);
- running out of memory.

There is no `finally` block yet.
