# Loops

Patapim provides several loop constructs for repetitive operations, each with distinct characteristics and use cases.

## 1. Infinite Loop (loop)
```
loop {
    // Code executes indefinitely
    if (exitCondition) break;
}
```

**Key Features:**

- Runs indefinitely until break is called
- Requires explicit exit condition

**Example:**
```
brr counter = 0;
loop {
    counter++;
    if (counter >= 100) break;
}
```

## 2. While Loop
```
while (condition) {
    // Code executes while condition is truthy
}
```

**Key Features:**

- Checks condition before each iteration
- May execute zero times if condition is initially falsy
- Preferred when iteration count is unknown

**Example:**

```
brr i = 0;
while (i < 5) {
    println(i);
    i += 1;
}
```

### Do-While Loop
```
do {
    // Code executes once, then again while condition is truthy
} while (condition);
```

The body always runs at least once; the condition is checked after each iteration. `continue` jumps to the condition check, and the `;` at the end is required.

```
brr n = 10;
do {
    println(n);   // printed once, although n < 5 is false
    n += 1;
} while (n < 5);
```

## 3. For Loop (Collections)
```
for (element in collection) {
    // Code executes for each element
}
```

**Key Features:**

- Iterates over arrays, strings and [maps](maps.md) (a map gives its keys)
- Provides direct element access (not index)
- Clean syntax for collection processing

**Example:**
```
brr fruits = ["apple", "banana", "cherry"];
for (fruit in fruits) {
    ...
}
```

## 4. For Loop (Range-Based)
```
for (i in start..end) {
    // Code executes for each value in range
}
```

**Key Features:**

- Half-Inclusive range (includes only start)
- Step size is always +1
- Similar to traditional for loops in other languages

**Example:**
```
for (i in 0..4) {
    println(i * 2);  // 0, 2, 4, 6
}
```

## Loop Control Statements
### `break`
- Immediately exits the innermost loop
- Can be used in all loop types
- Often paired with conditional checks

**Example:**

```
while (true) {
    brr input = getInput();
    if (input == "quit") break;
}
```
---

### `continue`
- Skips to the next iteration
- Bypasses remaining code in current iteration
- Useful for filtering items

**Example:**
```
for (num in 1..10) {
    if (num % 2 == 0) continue;
    println(num);  // Only odd numbers
}
```