# Closures

A closure is a function without a name, written as an expression. It can use the variables of the scope it is created in, even after that scope has ended.

## Syntax
```
brr greet = () -> {
    return "Hello there";
};

brr double = (x) -> {
    return x * 2;
};

brr add = (a, b) -> {
    return a + b;
};

println(greet(), double(4), add(1, 3));   // Hello there 8 4
```

- Parameters are plain names, as in `fn`.
- The body is always a block; use `return` to return a value.
- A closure is a value like any function: it can be stored in variables, arrays and struct fields, passed to functions and returned from them.

```
fn apply(f, value) {
    return f(value);
}

apply((x) -> { return x + 1; }, 41);   // 42
```

## Capturing Variables
A closure uses the variables around it **by reference**: it sees their current values, and can change them.

```
brr base = 10;
brr addToBase = (value) -> {
    return base + value;
};
base = 20;
println(addToBase(1));   // 21
```

The variables stay alive as long as the closure does, even after the function or block that created them has ended. Each call of that function creates new variables:

```
fn makeCounter() {
    brr count = 0;
    return () -> {
        count += 1;
        return count;
    };
}

brr a = makeCounter();
brr b = makeCounter();
a();
a();
println(a(), b());   // 3 1
```

Each iteration of a `for` loop has its own loop variable, so closures created in a loop keep the value of their iteration:

```
brr fs = [];
for (i in 0 .. 3) {
    fs.push(() -> { return i; });
}
println(fs[0](), fs[1](), fs[2]());   // 0 1 2
```
