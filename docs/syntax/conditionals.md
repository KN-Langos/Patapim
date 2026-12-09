# Conditionals

Patapim provides flexible conditional statements to control program flow based on boolean expressions.

## Basic If-Else Structure
```
if (condition) {
    // Executes when condition is truthy
} else if (another_condition) {
    // Executes when first condition is falsy 
    // and another_condition is truthy
} else {
    // Executes when all conditions are falsy
}
```

**Key Characteristics:**

- Conditions can be any expression that evaluates to a boolean
- `else if` and `else` blocks are optional
- Braces `{}` are required for block bodies
- Supports nested conditionals

**Example Usage:**
```
if (temperature > 30) {
    showAlert("Hot day!");
} else if (temperature < 10) {
    showAlert("Cold day!");
} else {
    showAlert("Pleasant weather!");
}
```

### Single-Line If Statement
```
if (condition) { single_statement };
```

**Characteristics:** Braces needed even for single statements

## Inline Conditional (Ternary-style)
```
value = if (condition) value_if_true else value_if_false;
```

**Key Points:**

- Returns one of two values based on condition
- More concise than full if-else blocks

**Examples:**
```
// Assigning based on condition
brr status = if (score >= 50) "Pass" else "Fail";
```

```
// Returning from function
fn getDiscount(isMember, price) {
    return price*(if (isMember) 0.2 else 0.1);
}
```

## Switch
`switch` compares a value with each case in order and runs the first case that matches:

```
enum Color { RED, GREEN, BLUE, }

fn describe(x) {
    switch (x) {
        1, 2 => println("small"),
        Color.RED => {
            println("red");
        }
        "hi" => println("greeting"),
        else => println("other"),
    }
}

describe(2);           // small
describe(Color.RED);   // red
describe(9);           // other
```

- **Matching:**
  - A case matches if one of its values equals the subject, as with `==`.
  - A case can list several values, separated by commas.
  - The subject is evaluated once. Case values are evaluated in order, only until a case matches.
  - A value of another type than the subject doesn't match; for `==` comparing different types is an error. Values that `==` can't compare at all, like arrays, are an error.
- **No fallthrough:** only the matching case runs.
- **`else`:** runs if no case matches. It is optional, and must be the last case. Without it, a switch where no case matches does nothing.
- **Case bodies:** a body is either an expression, like `println("small")` or `r = 1`, or a block `{ ... }` with its own scope.
  - Cases are separated by commas. The comma after a block is optional.
  - Statements like `return`, `break` or `continue` go in a block: `3 => { break; }`. They apply to the enclosing function or loop, not to the switch.

### Switch Expressions
A `switch` can also be used as a value. Its value is the value of the matching case:

```
fn name(c) {
    return switch (c) {
        Color.RED => "red",
        Color.GREEN, Color.BLUE => "cool",
        else => "other",
    };
}
```

- Every case body must be an expression. A block is an error (P009).
- If no case matches and there is no `else`, it is an error (I049), so a forgotten case (e.g. a new enum variant) doesn't go unnoticed. Write `else => null` to allow no match.
- A switch expression is a single value, like a parenthesized expression: `1 + switch (n) { 1 => 10, 2 => 20 } * 2` is `1 + (switch ...) * 2`.
- A `switch` at the start of a statement is a switch statement, whose value is unused.

## Truthy and Falsy Values
Patapim evaluates conditions using truthy/falsy rules:

**Falsy values:**

- `false`
- `0`
- `0.0`
- `""` (empty string)
- `[]` (empty array)
- any value of other type

**Truthy values:**

All other values are considered truthy
