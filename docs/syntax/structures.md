# Structures

Structures are user-defined types that group named fields and methods together. They provide type-safe data organization with attached behavior.

## Structure Creation
```
// Basic structure definition
struct Point {
    x,
    y,

    fn sum() {
        return this.x + this.y;
    }
}


// Instantiation
brr p = Point { x: 10, y: 20 };
```

**Structure Characteristics:**

- Named Fields: Elements accessed by name instead of position
- Mutable: Fields can be modified after creation (if not constant)
- Methods: Can contain attached functions
- Complete: A struct literal must give every field a value, in any order. A missing field, an unknown field or a field given twice is an error:

```
struct Point { x, y, }
brr a = Point { y: 2, x: 1 };   // OK: any order
brr b = Point { x: 1 };         // error[I045]: Missing field 'y' in struct literal of type 'Point'.
brr c = Point { x: 1, y: 2, z: 3 };  // error[I014]: Field 'z' does not exist in struct type 'Point'.
brr d = Point { x: 1, x: 2, y: 3 };  // error[I046]: Field 'x' is given twice.
```

  Use `null` for a field that has no value yet: `Point { x: 1, y: null }`.

## Accessing Elements
Structures use dot notation with field names:

```
brr point = Point { x: 5, y: 12 };

// Field access
brr x = point.x;       // 5
point.y = 20;          // Modification

// Method call
brr sum = point.sum(); // 25 (5 + 20)
```


## Structures Are Values
Assigning a structure, passing it to a function, or storing it in an array or another structure makes a copy. Changing the copy doesn't change the original:

```
brr a = Point { x: 1, y: 2 };
brr b = a;
b.x = 10;     // a.x is still 1

fn move(p) { p.x = 0; }
move(a);      // a.x is still 1
```

Methods work on the structure they are called on, so `this.x = 0` inside a method changes it.

A `const` structure can't be changed at all: neither its fields (also nested ones) nor through methods that change `this`.

```
const origin = Point { x: 0, y: 0 };
origin.x = 1;      // error: Cannot assign to immutable variable 'origin'.
brr s = origin.sum(); // fine: `sum` doesn't change `this`
```

Arrays are references, also inside a structure: copying a structure shares the arrays in its fields.

## Common Use Cases
### 1. Complex Data Entities
```
struct User {
    name,
    age,
    isActive,

    fn activate() {
        this.isActive = true;
    }
}
```

### 2. Mathematical Objects
```
struct Vec3 {
    x, y, z,

    fn dot(other) {
        return this.x*other.x + this.y*other.y + this.z*other.z;
    }
}
```

### 3. Stateful Operations
```
struct Counter {
    count,

    fn increment() {
        this.count += 1;
    }
}

brr c = Counter { count: 0 };
c.increment();
```

## Comparison with Tuples
| Feature        | Tuples               | Structures          |
|----------------|----------------------|---------------------|
| Element Access | Positional (value.0) | Named (value.field) |
| Mutability     | Immutable❌         | Mutable✅           |
| Methods        | No❌                | Yes✅               |
| Use Case       | Temporary groupings  | Domain entities     |