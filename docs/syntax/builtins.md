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

## Shadowing
Built-ins behave like names defined outside of the whole program.
A variable or function with the same name hides the built-in in its scope:

```
fn print(x) {
    // custom logging
}
print(1); // calls the function above
```
