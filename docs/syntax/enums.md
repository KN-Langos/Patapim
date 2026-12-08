# Enums

An enum is a type with a fixed set of named values, its **variants**.

```
enum Color { RED, GREEN, BLUE, }

brr c = Color.GREEN;
if (c == Color.GREEN) {
    println("green");
}
println(c);   // Color.GREEN
```

- Variants are accessed with dot notation: `Color.RED`. Using a variant that doesn't exist is an error.
- `==` and `!=` compare variants. Variants of different enums are never equal, even if they have the same name.
- Comparing a variant with a value of another type is an error, except with `null`.
- Variants are values: they can be stored in variables, arrays and struct fields, passed to functions and returned.

## Methods
An enum can declare methods. Inside a method, `this` is the variant it was called on:

```
enum Direction {
    UP, DOWN,

    fn flip() {
        if (this == Direction.UP) { return Direction.DOWN; }
        return Direction.UP;
    }
}

brr d = Direction.UP.flip();   // Direction.DOWN
```
