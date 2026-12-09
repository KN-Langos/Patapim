# Operators

Patapim provides a comprehensive set of operators for performing operations on variables and values. These operators follow conventional precedence rules and include some language-specific behaviors.

## Operator Categories
### 1. Arithmetic Operators
```
+   Addition        (5 + 3 → 8)
-   Subtraction     (5 - 3 → 2)
*   Multiplication  (5 * 3 → 15)
/   Division        (6 / 3 → 2)
%   Modulus         (5 % 3 → 2)
++  Increment       (x++ → x + 1)
--  Decrement       (x-- → x - 1)
```

**++/-- can only be postfix.** `x++` works on variables, struct fields and array elements holding a number, and evaluates to the value **before** the change, as in C:

```
brr i = 5;
brr old = i++;   // old is 5, i is 6
```

### 2. Comparison Operators
```
==  Equal to              (5 == 5 → true)
!=  Not equal             (5 != 3 → true)
>   Greater than          (5 > 3 → true)
<   Less than             (5 < 3 → false)
>=  Greater or equal      (5 >= 5 → true)
<=  Less or equal         (5 <= 3 → false)
```

`==` and `!=` compare numbers with numbers, and strings and booleans with values of the same type. Any value can be compared with `null`. Other combinations, like `1 == "1"`, are an error.

### 3. Logical Operators
```
&&/and  Logical AND          (true && false → false)
||/or  Logical OR           (true || false → true)
!/not  Logical NOT          (!true → false)
```

The operands must be booleans. `and` and `or` **short-circuit**: the right side is evaluated only if the left side doesn't decide the result already, so it can rely on the left side being true (for `and`) or false (for `or`):

```
if (age == null or age < 0) { ... }        // `age < 0` only runs when age isn't null
if (i < a.len and a[i] == target) { ... }  // a[i] only runs when i is in range
```

### 4. Bitwise Operators
```
&   AND          (5 & 3 → 1)
|   OR           (5 | 3 → 7)
^   XOR          (5 ^ 3 → 6)
~   NOT          (~5 → -6)
<<  Left shift   (5 << 1 → 10)
>>  Right shift  (5 >> 1 → 2)
```

### Integer overflow
Integers are 64-bit and signed. Arithmetic that goes past their range **wraps around** (two's complement), the same as in C, Java or Rust's `wrapping_*` operations:
```
9223372036854775807 + 1    // → -9223372036854775808
-9223372036854775807 - 2   // →  9223372036854775807
```
Shifts use only the lowest 6 bits of the shift amount, so it is always between 0 and 63:
```
1 << 64   // → 1   (64 & 63 = 0)
1 << 65   // → 2
1 << -1   // → -9223372036854775808   (-1 & 63 = 63)
```
`>>` is an arithmetic shift, it keeps the sign (`-8 >> 1 → -4`). Division or modulo by zero is an error, for floats too (`1 / 0.0`, `0.0 / 0.0`).

### 5. Assignment Operators
```
=   Simple assignment    (x = 5)
+=  Add and assign       (x += 3 → x = x + 3)
-=  Subtract and assign  (x -= 2)
*=  Multiply and assign  (x *= 4)
/=  Divide and assign    (x /= 2)
%=  Modulo and assign    (x %= 3)
```

### 6. Other Operators
```
.   Member access      (user.name)
[]  Index access       (array[0])
()  Function call      (myFunction())
..  Range              (for i in 1..5)
```

### 7. String Operators

String concatenation ("hello" + "world" → "helloworld")

**Behavior:**

- Concatenates two strings when both operands are strings
- Converts non-string operands (numbers) to strings automatically:
  ```
  "ID: " + 42;      // "ID: 42"
  "Price: " + 92.12 // "Price: 92.12"
  ```
- Returns runtime error for incompatible types (e.g., array + string)