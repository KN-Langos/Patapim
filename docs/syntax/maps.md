# Maps

A map stores values under keys, for counting, lookup tables and caches.

```
brr ages = #["Ola": 31, "Jan": 25];
println(ages["Ola"]);   // 31

ages["Ewa"] = 40;       // add a key
ages["Jan"] += 1;       // change a value
println(ages);          // #[Ola: 31, Jan: 26, Ewa: 40]
```

## Literals
A map literal is `#[key: value, ...]`. The empty map is `#[]`, and a trailing comma is allowed.

- Keys and values are expressions: `#[name: age * 2]` uses the variable `name` as the key.
- Giving the same key twice in one literal is an error (I048).
- `#[...]` is a map; `#{...}` is an [anonymous struct](structures.md).

## Keys
Keys can be strings, integers, booleans or enum variants:

```
enum Color { RED, GREEN }
brr hex = #[Color.RED: "#f00", Color.GREEN: "#0f0"];
brr names = #[1: "one", 2: "two"];
```

- Other values (floats, `null`, arrays, ...) are rejected with I047. Floats aren't allowed because `NaN` and the difference between `1` and `1.0` make them unreliable keys.
- Values of different types are different keys: `1` and `"1"` are two keys.

## Reading
`m[key]` is the value stored under `key`, or `null` if the map doesn't have the key. Use `m.has(key)` to tell a missing key from a stored `null`:

```
brr m = #["a": null];
m["a"];        // null
m["b"];        // null
m.has("a");    // true
m.has("b");    // false
```

## Methods
| Method | Description |
|---|---|
| `m.len` | the number of keys (also `len(m)`) |
| `m.has(key)` | whether the map has `key` |
| `m.remove(key)` | removes `key`; returns its value, or `null` if it wasn't there |
| `m.keys()` | a new array with the keys |
| `m.values()` | a new array with the values |

## Order and Iteration
Maps keep their keys in the order they were added: printing, `keys()`, `values()` and `for` loops all use it. Removing a key keeps the order of the others, and assigning to an existing key doesn't move it.

`for` loops over the keys:

```
brr counts = #[];
for (w in ["a", "b", "a"]) {
    counts[w] = if (counts.has(w)) counts[w] + 1 else 1;
}
for (w in counts) {
    println(w, counts[w]);   // a 2, then b 1
}
```

The loop goes over the keys the map had when it started, so the body can add and remove keys. A key removed during the loop is still visited.

## References
Like arrays, maps are references: assigning a map to another variable or passing it to a function doesn't copy it.

```
brr a = #["x": 1];
brr b = a;
b["y"] = 2;
println(a);   // #[x: 1, y: 2]
```

An empty map is falsy in conditions, any other map truthy.

## Printing
Maps print as `#[key: value, ...]`, with strings unquoted like in arrays. A map that contains itself prints the inner one as `#[...]`.
