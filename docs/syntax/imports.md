# Imports

A program can be split into several files. `import` makes the definitions of another file available.

```
// lib/math.brr
pub fn square(x) { return x * x; }
pub const TAU = 6;
```

```
// main.brr
import "lib/math.brr" as math;

println(math.square(4), math.TAU);   // 16 6
```

## Two Forms
**`import "file.brr" as name;`** gives the file a name. Its definitions are reached through it: `math.square(4)`, `math.Point { x: 1 }`, `math.Color.RED`.

**`import "file.brr";`** copies the file's definitions into the importing file, so they are used without a prefix:

```
import "lib/math.brr";

println(square(3));   // 9
```

Importing a name that is already defined in the importing file is an error. Use the `as` form to avoid clashes.

## What a File Exports
Only top-level definitions marked **`pub`**: functions, structures, enums, constants, variables and native functions. Everything else stays private to the file, but can still be used by its own functions:

```
// lib/math.brr
fn clamp01(x) { if (x < 0) { return 0; } if (x > 1) { return 1; } return x; }
pub fn smooth(x) { brr t = clamp01(x); return t * t * (3 - 2 * t); }
```

```
import "lib/math.brr" as math;
math.smooth(0.5);    // fine
math.clamp01(2);     // error: 'clamp01' in module 'lib/math.brr' is not public
```

`pub` is only allowed before a top-level definition. Methods of a public structure or enum are available wherever the structure or enum is.

Names a file imported itself are **not** passed on. If `a.brr` imports `lib.brr`, a file importing `a.brr` doesn't see the definitions of `lib.brr`; it has to import `lib.brr` itself.

## Paths
Paths are relative to the file containing the `import`, not to the directory the program was started from. `import "util.brr";` in `lib/math.brr` imports `lib/util.brr`.

If the file isn't there, it is looked up in the **library folders**, in order:
1. each folder in the `PATAPIM_PATH` environment variable, separated by `;` on Windows and `:` elsewhere, like `PATH`;
2. the `lib` folder next to the Patapim executable, which holds the [standard library](../stdlib.md).

```
// PATAPIM_PATH=/home/me/patapim-libs
import "json.brr" as json;   // finds /home/me/patapim-libs/json.brr
```

The first folder containing the file wins, so a project can replace a library with its own file of the same name. A library's own imports are relative to the library. If the file isn't found anywhere, the error lists the folders that were searched.

## How Imports Run
- An imported file runs once, the first time it is imported, however many files import it.
- Its code runs in its own scope. Its functions keep using that scope, so a function changing one of the file's variables changes it for everyone.
- `name.x` always shows the current value of `x` in the imported file. `import "file.brr";` copies values at the time of the import.
- Imports must be at the top level of a file, not inside functions or blocks.

## Errors
- Importing a file that doesn't exist or can't be read.
- An import cycle, e.g. `a.brr` imports `b.brr`, which imports `a.brr`. The error shows the whole chain.
- Errors inside an imported file are shown in that file.
