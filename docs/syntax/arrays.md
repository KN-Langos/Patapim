# Arrays

Arrays are ordered collections that can hold elements of any type, including mixed types. They are dynamic in size and provide various built-in operations.

## Array Creation
```
// Empty array
brr empty = [];

// Array with initial values
brr numbers = [1, 2, 3];

// Mixed-type array
brr mixed = [1, "two", true, (1, 2, 3)];
```

## Basic Operations
### Accessing Elements
```
brr fruits = ["apple", "banana", "cherry"];
brr first = fruits[0];  // "apple" (zero-indexed)
brr last = fruits[fruits.len - 1];  // "cherry"
```

### Modifying Arrays
```
brr colors = ["red", "green"];
colors[1] = "blue";  // ["red", "blue"]
```

### Adding elements
```
colors.push("yellow");      // ["red", "blue", "yellow"]
colors.insert(0, "purple"); // ["purple", "red", "blue", "yellow"]
```

## Array Properties
### len (length)
```
brr arr = [1, 2, 3];
brr length = arr.len;  // 3 (equivalent to arr.length in some languages)
```

## Arrays Are References
Assigning an array or passing it to a function doesn't copy it: both names refer to the same array.

```
brr a = [1, 2];
brr b = a;
b.push(3);
println(a);  // [1,2,3]
```

## Methods
| Method | Returns | Example |
|---|---|---|
| `a.push(x, ...)` | `null`; adds the values at the end | `[1].push(2, 3)` → `[1,2,3]` |
| `a.pop()` | removes and returns the last element; an error if `a` is empty | `[1, 2].pop()` → `2` |
| `a.insert(i, x)` | `null`; inserts `x` before index `i` (`a.len` appends) | `[1, 3].insert(1, 2)` → `[1,2,3]` |
| `a.remove(i)` | removes and returns the element at `i` | `[1, 2, 3].remove(0)` → `1` |
| `a.contains(x)` | whether an element `== x` | `[1, 2].contains(2)` → `true` |
| `a.indexOf(x)` | index of the first element `== x`, or `null` | `["a", "b"].indexOf("b")` → `1` |
| `a.slice(start, end)` | a new array with the elements from `start` up to, not including, `end` | `[1, 2, 3, 4].slice(1, 3)` → `[2,3]` |
| `a.reverse()` | `null`; reverses `a` in place | `[1, 2, 3]` → `[3,2,1]` |
| `a.join(sep)` | a string: the elements, as `print` shows them, with `sep` between | `[1, "a"].join(", ")` → `"1, a"` |
| `a.map(f)` | a new array with `f(x)` for each element | `[1, 2].map((x) -> { return x * 10; })` → `[10,20]` |
| `a.filter(f)` | a new array with the elements for which `f(x)` is true | `[1, 2, 3].filter((x) -> { return x > 1; })` → `[2,3]` |
| `a.reduce(f, initial)` | combines the elements: `f(f(initial, a[0]), a[1])`, ... | `[1, 2, 3].reduce((sum, x) -> { return sum + x; }, 0)` → `6` |
| `a.sort()` | `null`; sorts numbers or strings in ascending order, in place | `[3, 1, 2]` → `[1,2,3]` |
| `a.sort(before)` | `null`; sorts in place, `before(x, y)` is true if `x` belongs before `y` | see below |

Notes:
- `contains` and `indexOf` compare like `==`. Values `==` can't compare, like a string and a number, are not equal.
- `insert`, `remove` and `pop` report an error for an index outside the array, or an empty array. `slice` reports one for bounds outside the array.
- `map`, `filter`, `reduce` and `sort` take any function: a closure, a named function or a built-in (`["1", "2"].map(int)`). Closures can use variables around them.
- `filter` and `sort(before)` treat the function's result like an `if` condition.
- `sort()` without a function takes only numbers (integers and floats mixed) or only strings; anything else is an error. Strings are sorted byte by byte, so `"B"` comes before `"a"`.
- `sort` is stable: equal elements keep their order.
- Methods that change the array (`push`, `insert`, `reverse`, `sort`) return `null`, not the array.

```
struct Person { name, age, }
brr people = [Person { name: "Ola", age: 31 }, Person { name: "Jan", age: 25 }];

people.sort((a, b) -> { return a.age < b.age; });
println(people.map((p) -> { return p.name; }).join(", "));  // Jan, Ola

brr limit = 30;
brr older = people.filter((p) -> { return p.age > limit; });
println(older.len);  // 1
```
