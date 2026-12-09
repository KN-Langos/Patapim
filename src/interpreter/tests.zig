//! Interpreter regression tests.
//! Each case runs a snippet and checks globals by their `toString()` output,
//! or checks the reported diagnostic (or returned error),
//! or checks what the program printed.
//! When fixing an interpreter bug, add a case for it here.

const std = @import("std");

const diagnostics = @import("../diagnostics.zig");
const Interpreter = @import("Interpreter.zig");
const Lexer = @import("../Lexer.zig");
const Parser = @import("../parse/Parser.zig");

const TestCase = struct {
    src: []const u8,
    expect: []const [2][]const u8 = &.{}, // { global name, expected toString() }
    // Expected diagnostic. Its error is the expected error.
    diagnostic: ?diagnostics.Interpreter = null,
    // Expected error, for errors that don't report a diagnostic (yet).
    err: ?Interpreter.Error = null,
    output: ?[]const u8 = null, // Expected output of `print` / `println`.
    input: []const u8 = "", // What `input` reads.
    // Call depth limit, lowered for recursion tests: the test binary has a small native stack.
    max_call_depth: ?usize = null,
};

const test_cases = [_]TestCase{
    // Built-in functions.
    .{ .src = "println(\"Hello\", 42, true); print(\"a\"); print(\"b\"); println();", .output = "Hello 42 true\nab\n" },
    // len, type, str, int, float, input (#168).
    .{ .src = "brr a = len(\"hé\"); brr b = len([1, 2]); brr c = len((1, 2, 3)); brr d = len(\"\");", .expect = &.{ .{ "a", "3" }, .{ "b", "2" }, .{ "c", "3" }, .{ "d", "0" } } },
    .{ .src = "len(5);", .diagnostic = .argument_type_mismatch },
    .{ .src = "len();", .diagnostic = .argument_count_mismatch },
    .{ .src = "len(\"a\", \"b\");", .diagnostic = .argument_count_mismatch },
    .{ .src = "struct P { x, } enum C { R, } println(type(1), type(1.5), type(true), type(\"s\"), type([1]), type((1, 2)), type(null), type(println), type((x) -> {}), type(P { x: 1 }), type(#{ a: 1 }), type(C), type(C.R));", .output = "int float bool string array tuple null function function P struct enum C\n" },
    .{ .src = "brr a = str(42) + \"!\"; brr b = str([1, \"x\"]); brr c = str(null); brr d = str(\"s\");", .expect = &.{ .{ "a", "42!" }, .{ "b", "[1,x]" }, .{ "c", "null" }, .{ "d", "s" } } },
    .{ .src = "println(int(3.9), int(-3.9), int(true), int(false), int(\"42\"), int(\"-7\"), int(\"0xff\"), int(\"1_000\"), int(5));", .output = "3 -3 1 0 42 -7 255 1000 5\n" },
    // Strings that aren't integers and floats out of range give null.
    .{ .src = "println(int(\"x\"), int(\"\"), int(\" 4\"), int(\"4.5\"), int(1e300), int(-1e300), int(\"99999999999999999999\"));", .output = "null null null null null null null\n" },
    .{ .src = "int(null);", .diagnostic = .argument_type_mismatch },
    .{ .src = "brr a = float(2) + 0.5; brr b = float(\"1.5\"); brr c = float(\"1e3\"); brr d = float(\"no\"); brr e = float(0.25);", .expect = &.{ .{ "a", "2.5" }, .{ "b", "1.5" }, .{ "c", "1000" }, .{ "d", "null" }, .{ "e", "0.25" } } },
    .{ .src = "float(true);", .diagnostic = .argument_type_mismatch },
    .{ .src = "brr a = sqrt(16); brr b = sqrt(2); brr c = sqrt(-1); brr d = sqrt(0.25); brr t = type(sqrt(4));", .expect = &.{ .{ "a", "4" }, .{ "b", "1.4142135623730951" }, .{ "c", "null" }, .{ "d", "0.5" }, .{ "t", "float" } } },
    .{ .src = "sqrt(\"4\");", .diagnostic = .argument_type_mismatch },
    // `input` strips the line ending (also "\r\n") and returns null at the end of the input.
    .{ .src = "brr name = input(\"Name? \"); brr n = int(input()) * 2; brr last = input(); brr end = input(); println(name, n);", .input = "Ada\r\n21\nno newline", .output = "Name? Ada 42\n", .expect = &.{ .{ "last", "no newline" }, .{ "end", "null" } } },
    .{ .src = "brr a = input(); brr b = input();", .input = "\n", .expect = &.{ .{ "a", "" }, .{ "b", "null" } } },
    .{ .src = "input(1);", .diagnostic = .argument_type_mismatch },
    .{ .src = "input(\"a\", \"b\");", .diagnostic = .argument_count_mismatch },
    // Array methods (#167).
    .{ .src = "brr a = [1, 2, 3]; brr p = a.pop(); a.insert(0, 0); a.insert(3, 9); brr r = a.remove(1);", .expect = &.{ .{ "p", "3" }, .{ "r", "1" }, .{ "a", "[0,2,9]" } } },
    .{ .src = "[].pop();", .diagnostic = .pop_empty_array },
    .{ .src = "[1].remove(1);", .diagnostic = .index_out_of_bounds },
    .{ .src = "[1].remove(-1);", .diagnostic = .index_out_of_bounds },
    .{ .src = "[1].insert(2, 0);", .diagnostic = .index_out_of_bounds },
    .{ .src = "[1].insert(\"0\", 0);", .diagnostic = .argument_type_mismatch },
    .{ .src = "[1].insert(0);", .diagnostic = .argument_count_mismatch },
    .{ .src = "brr a = [1, \"x\", 2.0]; brr b = a.contains(2); brr c = a.contains(\"2\"); brr d = a.indexOf(\"x\"); brr e = a.indexOf(5);", .expect = &.{ .{ "b", "true" }, .{ "c", "false" }, .{ "d", "1" }, .{ "e", "null" } } },
    .{ .src = "brr a = [1, 2, 3, 4]; brr b = a.slice(1, 3); b.push(5); brr c = a.slice(4, 4);", .expect = &.{ .{ "a", "[1,2,3,4]" }, .{ "b", "[2,3,5]" }, .{ "c", "[]" } } },
    .{ .src = "[1, 2].slice(1, 3);", .diagnostic = .slice_out_of_bounds },
    .{ .src = "brr a = [1, 2, 3]; a.reverse(); brr j = [1, \"a\", null, [2]].join(\", \"); brr e = [].join(\"-\");", .expect = &.{ .{ "a", "[3,2,1]" }, .{ "j", "1, a, null, [2]" }, .{ "e", "" } } },
    // map, filter and reduce take closures that capture variables, named functions and built-ins.
    .{ .src = "brr k = 10; brr m = [1, 2, 3].map((x) -> { return x * k; }); brr f = [1, 2, 3, 4].filter((x) -> { return x % 2 == 0; }); brr s = [1, 2, 3].reduce((acc, x) -> { return acc + x; }, k);", .expect = &.{ .{ "m", "[10,20,30]" }, .{ "f", "[2,4]" }, .{ "s", "16" } } },
    .{ .src = "fn double(x) { return x * 2; } brr a = [1, 2].map(double); brr b = [\"1\", \"x\"].map(int); brr c = [].reduce(double, 5);", .expect = &.{ .{ "a", "[2,4]" }, .{ "b", "[1,null]" }, .{ "c", "5" } } },
    .{ .src = "[1].map((a, b) -> { return a; });", .diagnostic = .argument_count_mismatch },
    .{ .src = "[1].map(5);", .diagnostic = .not_callable },
    // Functions that change the array visit only the elements it had at the start.
    .{ .src = "brr a = [1, 2]; brr m = a.map((x) -> { a.push(x); return x; });", .expect = &.{ .{ "m", "[1,2]" }, .{ "a", "[1,2,1,2]" } } },
    .{ .src = "brr a = [1, 2, 3]; brr m = a.map((x) -> { a.pop(); return x; });", .expect = &.{.{ "m", "[1,2]" }} },
    // Maps (#133).
    .{ .src = "brr counts = #[]; for (w in [\"a\", \"b\", \"a\"]) { counts[w] = if (counts.has(w)) counts[w] + 1 else 1; }", .expect = &.{.{ "counts", "#[a: 2, b: 1]" }} },
    .{ .src = "enum Color { RED, GREEN } brr m = #[1: \"one\", \"x\": 2, true: null, Color.RED: \"#f00\",]; brr a = m[1]; brr b = m[\"x\"]; brr c = m[Color.RED]; brr d = m[\"nope\"]; brr e = m[Color.GREEN]; brr f = m.has(true); brr g = m.has(false); brr n = m.len; brr l = len(m); brr t = type(m);", .expect = &.{ .{ "m", "#[1: one, x: 2, true: null, Color.RED: #f00]" }, .{ "a", "one" }, .{ "b", "2" }, .{ "c", "#f00" }, .{ "d", "null" }, .{ "e", "null" }, .{ "f", "true" }, .{ "g", "false" }, .{ "n", "4" }, .{ "l", "4" }, .{ "t", "map" } } },
    // Integer and string keys are different keys; so are variants of different enums with the same index.
    .{ .src = "enum A { X } enum B { Y } brr m = #[1: \"int\", \"1\": \"string\", A.X: \"a\", B.Y: \"b\"]; brr a = m[1]; brr b = m[\"1\"]; brr c = m[A.X]; brr d = m[B.Y];", .expect = &.{ .{ "a", "int" }, .{ "b", "string" }, .{ "c", "a" }, .{ "d", "b" } } },
    .{ .src = "brr m = #[\"a\": 1]; m[\"b\"] = 2; m[\"a\"] += 10; m[\"a\"]++; brr k = m.keys(); brr v = m.values(); brr r = m.remove(\"a\"); brr r2 = m.remove(\"zz\"); brr after = m;", .expect = &.{ .{ "k", "[a,b]" }, .{ "v", "[12,2]" }, .{ "r", "12" }, .{ "r2", "null" }, .{ "after", "#[b: 2]" } } },
    // Maps are references; a removed key keeps the others in order.
    .{ .src = "brr m = #[1: 1, 2: 2, 3: 3]; brr n = m; n[4] = 4; n.remove(2); fn add(x) { x[5] = 5; } add(m); brr e = #[]; brr falsy = if (e) 1 else 0; brr truthy = if (m) 1 else 0;", .expect = &.{ .{ "m", "#[1: 1, 3: 3, 4: 4, 5: 5]" }, .{ "falsy", "0" }, .{ "truthy", "1" } } },
    .{ .src = "brr m = #[\"x\": [1]]; m[\"x\"].push(2); brr a = m[\"x\"]; brr inner = #[\"a\": #[\"b\": 1]]; inner[\"a\"][\"b\"] = 2; brr s = #[]; s[\"me\"] = s;", .expect = &.{ .{ "a", "[1,2]" }, .{ "inner", "#[a: #[b: 2]]" }, .{ "s", "#[me: #[...]]" } } },
    // `for` loops over the keys the map had when the loop started.
    .{ .src = "brr m = #[\"a\": 1, \"b\": 2, \"c\": 3]; brr seen = []; for (k in m) { if (k == \"a\") { m.remove(\"b\"); m[\"d\"] = 4; } seen.push(k); } brr sum = 0; for (k in #[1: 0, 2: 0]) { sum += k; }", .expect = &.{ .{ "seen", "[a,b,c]" }, .{ "m", "#[a: 1, c: 3, d: 4]" }, .{ "sum", "3" } } },
    .{ .src = "brr a = #[\"k\": 1][\"k\"]; brr b = #[].len; brr c = #[1: 2].keys();", .expect = &.{ .{ "a", "1" }, .{ "b", "0" }, .{ "c", "[1]" } } },
    .{ .src = "brr m = #[1.5: 2];", .diagnostic = .invalid_map_key },
    .{ .src = "brr m = #[]; m[[1]] = 2;", .diagnostic = .invalid_map_key },
    .{ .src = "brr m = #[]; brr x = m[null];", .diagnostic = .invalid_map_key },
    .{ .src = "brr m = #[]; m.has(1.0);", .diagnostic = .invalid_map_key },
    .{ .src = "brr m = #[\"a\": 1, \"a\": 2];", .diagnostic = .duplicate_map_key },
    .{ .src = "brr m = #[]; m.nope();", .diagnostic = .member_access_on_non_struct },
    .{ .src = "brr a = [3, 1.5, -2, 10]; a.sort(); brr w = [\"pear\", \"B\", \"apple\"]; w.sort(); brr e = []; e.sort();", .expect = &.{ .{ "a", "[-2,1.5,3,10]" }, .{ "w", "[B,apple,pear]" }, .{ "e", "[]" } } },
    .{ .src = "[1, \"a\"].sort();", .diagnostic = .unsortable_array },
    .{ .src = "[null].sort();", .diagnostic = .unsortable_array },
    // A custom sort is stable and works on any elements.
    .{ .src = "struct P { n, k, } brr a = [P { n: 2, k: \"a\" }, P { n: 1, k: \"b\" }, P { n: 2, k: \"c\" }]; a.sort((x, y) -> { return x.n < y.n; }); brr r = a.map((p) -> { return p.k; });", .expect = &.{.{ "r", "[b,a,c]" }} },
    .{ .src = "[2, 1].sort((x, y) -> { return x.nope; });", .diagnostic = .member_access_on_non_struct },
    // Built-ins are shadowed by user definitions; type names are not keywords.
    .{ .src = "fn len(x) { return 7; } brr a = len([1]); brr string = \"s\"; brr int = 3; brr b = int;", .expect = &.{ .{ "a", "7" }, .{ "b", "3" } } },
    .{ .src = "println(1.5, 0.25 + 0.25, [1, 2], (1, \"x\"));", .output = "1.5 0.5 [1,2] (1, x)\n" },
    // Very large and very small floats print with an exponent (#201).
    .{ .src = "println(1e300, -1e300, 1e-10, 1.5e-7, 1e16, 9999999999999998.0, 0.0001, 0.00001, 123456.75, 0.1, 2.0, 0.0);", .output = "1e300 -1e300 1e-10 1.5e-7 1e16 9999999999999998 0.0001 1e-5 123456.75 0.1 2 0\n" },
    .{ .src = "brr a = str(1e300); brr b = \"x\" + 1e-10; brr c = [1e20, 0.5].join(\" \"); brr d = float(str(1.7976931348623157e308)) == 1.7976931348623157e308; brr e = float(str(5e-324)) == 5e-324;", .expect = &.{ .{ "a", "1e300" }, .{ "b", "x1e-10" }, .{ "c", "1e20 0.5" }, .{ "d", "true" }, .{ "e", "true" } } },
    .{ .src = "for (i in 0..3) { println(i); }", .output = "0\n1\n2\n" },
    // Functions print readably (#180).
    .{ .src = "fn f(a, b) {} struct P { x, fn get() {} } brr p = P { x: 1 }; println(f, (x) -> {}, println, p.get, [1].push);", .output = "fn f(a, b) fn(x) builtin println fn get() builtin push\n" },
    .{ .src = "brr p = println; p(\"via variable\");", .output = "via variable\n" },
    // User definitions shadow built-ins.
    .{ .src = "brr called = false; fn print(x) { called = true; } print(1);", .expect = &.{.{ "called", "true" }}, .output = "" },

    // Arithmetic and operators.
    .{ .src = "brr a = 2 + 3 * 4; brr b = (2 + 3) * 4; brr c = 7 / 2; brr d = 7 % 3; brr e = 10 - 2 - 3;", .expect = &.{ .{ "a", "14" }, .{ "b", "20" }, .{ "c", "3" }, .{ "d", "1" }, .{ "e", "5" } } },
    // Mixed integer and float arithmetic.
    .{ .src = "brr a = 1 + 0.5 == 1.5; brr b = 2 * 1.5 == 3;", .expect = &.{ .{ "a", "true" }, .{ "b", "true" } } },
    // Division with a float operand doesn't truncate (#104); integer division still does.
    .{ .src = "brr a = 7.0 / 2.0; brr b = 7 / 2.0; brr c = 7.0 / 2; brr d = -7 / 2;", .expect = &.{ .{ "a", "3.5" }, .{ "b", "3.5" }, .{ "c", "3.5" }, .{ "d", "-3" } } },
    .{ .src = "brr a = 1.0 / 0.0;", .err = error.DivisionByZero },
    // Integer arithmetic wraps around on overflow (#109).
    .{ .src = "brr max = 9223372036854775807; brr a = max + 1; brr b = 0 - max - 2; brr c = max * 2; brr x = max; x += 1;", .expect = &.{ .{ "a", "-9223372036854775808" }, .{ "b", "9223372036854775807" }, .{ "c", "-2" }, .{ "x", "-9223372036854775808" } } },
    .{ .src = "brr min = -9223372036854775807 - 1; brr d = min / -1; brr r = min % -1; brr n = -min; brr q = 7 / -1;", .expect = &.{ .{ "d", "-9223372036854775808" }, .{ "r", "0" }, .{ "n", "-9223372036854775808" }, .{ "q", "-7" } } },
    // Shift amounts use their lowest 6 bits (#109).
    .{ .src = "brr a = 1 << 64; brr b = 1 << 65; brr c = 1 << -1; brr d = -8 >> 1; brr e = 256 >> 68;", .expect = &.{ .{ "a", "1" }, .{ "b", "2" }, .{ "c", "-9223372036854775808" }, .{ "d", "-4" }, .{ "e", "16" } } },
    // Unary minus keeps the operand's type (#105).
    .{ .src = "brr a = -1.5; brr b = -(2.5 * 2); brr c = -3; brr d = -a;", .expect = &.{ .{ "a", "-1.5" }, .{ "b", "-5" }, .{ "c", "-3" }, .{ "d", "1.5" } } },
    .{ .src = "brr a = 6 & 3; brr b = 6 | 3; brr c = 6 ^ 3; brr d = 1 << 4; brr e = 32 >> 2; brr f = ~0;", .expect = &.{ .{ "a", "2" }, .{ "b", "7" }, .{ "c", "5" }, .{ "d", "16" }, .{ "e", "8" }, .{ "f", "-1" } } },
    .{ .src = "brr a = 1 < 2 and 2 >= 2; brr b = !(1 == 1) or false; brr c = 1 != 2 && 3 <= 2;", .expect = &.{ .{ "a", "true" }, .{ "b", "false" }, .{ "c", "false" } } },
    .{ .src = "brr a = 1; a += 4; a *= 3; a -= 1; a /= 2; a %= 4;", .expect = &.{.{ "a", "3" }} },
    .{ .src = "brr s = \"ab\" + \"cd\" + 1; brr eq = \"x\" == \"x\"; brr ne = \"x\" != \"y\";", .expect = &.{ .{ "s", "abcd1" }, .{ "eq", "true" }, .{ "ne", "true" } } },
    // Remainder keeps the dividend's sign; floats are truncated for bitwise operators.
    .{ .src = "brr a = -7 % 2; brr b = 7 % -2; brr c = 7.5 % 2; brr d = 6.9 & 3; brr e = ~2.5; brr f = 4 ^ 1.5;", .expect = &.{ .{ "a", "-1" }, .{ "b", "1" }, .{ "c", "1.5" }, .{ "d", "2" }, .{ "e", "-3" }, .{ "f", "5" } } },
    // Integers and floats compare by value.
    .{ .src = "brr a = 1 < 1.5; brr b = 2.5 >= 2; brr c = 1 == 1.0; brr d = 2 != 2.0; brr e = 3 > 2.5; brr f = 2.0 <= 2;", .expect = &.{ .{ "a", "true" }, .{ "b", "true" }, .{ "c", "true" }, .{ "d", "false" }, .{ "e", "true" }, .{ "f", "true" } } },
    .{ .src = "brr a = true == true; brr b = true != false; brr s = \"x\" + 1.5;", .expect = &.{ .{ "a", "true" }, .{ "b", "true" }, .{ "s", "x1.5" } } },
    // Values of different types can't be compared or combined.
    .{ .src = "brr a = true == 1;", .diagnostic = .invalid_binary_operands },
    .{ .src = "brr a = 1 == \"1\";", .diagnostic = .invalid_binary_operands },
    .{ .src = "brr a = 1 + \"x\";", .diagnostic = .invalid_binary_operands },
    .{ .src = "brr a = true && 1;", .diagnostic = .invalid_binary_operands },
    .{ .src = "brr a = 1.5 << 1;", .diagnostic = .invalid_binary_operands },

    // Variables and scopes.
    .{ .src = "brr x = 1; if (true) { brr x = 2; }", .expect = &.{.{ "x", "1" }} },
    .{ .src = "brr x = 1; if (true) { x = 2; }", .expect = &.{.{ "x", "2" }} },
    .{ .src = "const a = 1; a = 2;", .err = error.CannotModifyImmutableVariable },
    .{ .src = "brr a = b;", .diagnostic = .identifier_not_found },

    // Conditionals.
    .{ .src = "brr a = 0; if (1 > 2) { a = 1; } else if (2 > 1) { a = 2; } else { a = 3; }", .expect = &.{.{ "a", "2" }} },
    .{ .src = "brr a = if (1 == 1) 10 else 20; brr b = if (0) 10 else 20;", .expect = &.{ .{ "a", "10" }, .{ "b", "20" } } },

    // Loops.
    .{ .src = "brr i = 0; while (i < 10) { i += 1; }", .expect = &.{.{ "i", "10" }} },
    // Closures: zero, one and several parameters; they can be stored, passed and returned.
    .{ .src = "brr f = () -> { return 1; }; brr g = (x) -> { return x * 2; }; brr h = (a, b) -> { return a - b; }; brr r = f() + g(10) + h(5, 2);", .expect = &.{.{ "r", "24" }} },
    .{ .src = "fn apply(f, v) { return f(v); } brr r = apply((x) -> { return x + 1; }, 41);", .expect = &.{.{ "r", "42" }} },
    // They capture the scope they are created in, by reference, and keep it alive after it ends.
    .{ .src = "brr base = 10; brr f = (x) -> { return base + x; }; base = 20; brr r = f(1);", .expect = &.{.{ "r", "21" }} },
    .{ .src = "fn counter() { brr n = 0; return () -> { n += 1; return n; }; } brr a = counter(); brr b = counter(); a(); a(); brr ra = a(); brr rb = b();", .expect = &.{ .{ "ra", "3" }, .{ "rb", "1" } } },
    .{ .src = "fn adder(n) { return (x) -> { return (y) -> { return n + x + y; }; }; } brr r = adder(1)(2)(3);", .expect = &.{.{ "r", "6" }} },
    .{ .src = "brr r = 0; if (true) { brr inner = 5; brr f = () -> { return inner; }; r = f; } brr v = r();", .expect = &.{.{ "v", "5" }} },
    // Each for-loop iteration has its own loop variable, so closures keep their iteration's value.
    .{ .src = "brr fs = []; for (i in 0 .. 3) { fs.push(() -> { return i; }); } brr r = fs[0]() * 100 + fs[1]() * 10 + fs[2]();", .expect = &.{.{ "r", "12" }} },
    .{ .src = "brr fs = []; for (s in [\"a\", \"b\"]) { fs.push(() -> { return s; }); } brr r = fs[0]() + fs[1]();", .expect = &.{.{ "r", "ab" }} },
    // Scopes are only created when needed, and for-loop scopes are reused unless captured (#186).
    // Closures captured in some iterations keep their own value; the next iteration gets a new scope.
    .{ .src = "brr fs = []; for (i in 0 .. 5) { if (i % 2 == 0) { fs.push(() -> { return i; }); } } brr r = fs[0]() * 100 + fs[1]() * 10 + fs[2]();", .expect = &.{.{ "r", "24" }} },
    // Reassigning the loop variable doesn't affect the next iteration.
    .{ .src = "brr s = 0; for (i in 0 .. 3) { s += i; i = 100; } for (x in [1, 2]) { s += x; x = 50; }", .expect = &.{.{ "s", "6" }} },
    // Blocks that declare names are still scoped; blocks that don't share the enclosing scope invisibly.
    .{ .src = "if (true) { brr t = 1; } brr t = 2; brr n = 0; while (n < 3) { n += 1; } for (i in 0 .. 3) { brr k = i; }", .expect = &.{ .{ "t", "2" }, .{ "n", "3" } } },
    .{ .src = "fn f() { if (true) { brr a = 1; } brr a = 2; return a; } brr r = f();", .expect = &.{.{ "r", "2" }} },
    // Parameters shadow outer names; wrong argument counts are reported.
    .{ .src = "brr x = 1; brr f = (x) -> { return x; }; brr r = f(7);", .expect = &.{ .{ "r", "7" }, .{ "x", "1" } } },
    .{ .src = "brr f = (a) -> { return a; }; f(1, 2);", .diagnostic = .argument_count_mismatch },
    // Empty and comment-only programs (#172).
    .{ .src = "" },
    .{ .src = "\n\n" },
    .{ .src = "// only a comment" },
    .{ .src = "/* block */" },
    // `and`, `or`, `not` are the same as `&&`, `||`, `!` (#175).
    .{ .src = "brr a = true and false; brr b = false or true; brr c = not true; brr d = not (1 > 2) and true;", .expect = &.{ .{ "a", "false" }, .{ "b", "true" }, .{ "c", "false" }, .{ "d", "true" } } },
    // Member access and indexing on array and anonymous struct literals (#179).
    .{ .src = "brr a = [1, 2, 3].len; brr b = [[1, 2]][0][1]; brr c = #{ x: 5 }.x; brr d = #{ f: (v) -> { return v * 2; } }.f(4);", .expect = &.{ .{ "a", "3" }, .{ "b", "2" }, .{ "c", "5" }, .{ "d", "8" } } },
    // `x++` / `x--` change variables, fields and array elements, and evaluate to the old value (#174).
    .{ .src = "brr i = 0; i++; i++; brr old = i--;", .expect = &.{ .{ "i", "1" }, .{ "old", "2" } } },
    .{ .src = "struct P { x, } brr p = P { x: 1.5 }; p.x++; brr a = [1, 2]; a[1]--; brr x = p.x;", .expect = &.{ .{ "x", "2.5" }, .{ "a", "[1,1]" } } },
    .{ .src = "brr n = 0; for (i in 0 .. 5) { n++; } brr m = 9223372036854775807; m++;", .expect = &.{ .{ "n", "5" }, .{ "m", "-9223372036854775808" } } },
    .{ .src = "brr s = \"a\"; s++;", .diagnostic = .invalid_unary_operand },
    .{ .src = "struct P { x, } const p = P { x: 1 }; p.x++;", .diagnostic = .assign_to_immutable },
    // switch: the first matching case runs, with no fallthrough; `else` if nothing matches.
    .{ .src = "brr r = 0; switch (2) { 1 => r = 10, 2, 3 => r = 20, 2 => r = 30, else => r = 40, }", .expect = &.{.{ "r", "20" }} },
    .{ .src = "brr r = 0; switch (9) { 1 => r = 10, else => { r = 40; } }", .expect = &.{.{ "r", "40" }} },
    .{ .src = "brr r = 0; switch (9) { 1 => r = 10 }", .expect = &.{.{ "r", "0" }} },
    // Switch expressions (#171).
    .{ .src = "enum Color { RED, GREEN, BLUE } fn name(c) { return switch (c) { Color.RED => \"red\", Color.GREEN, Color.BLUE => \"cool\", else => \"other\" }; } brr a = name(Color.RED); brr b = name(Color.BLUE); brr c = name(5);", .expect = &.{ .{ "a", "red" }, .{ "b", "cool" }, .{ "c", "other" } } },
    // A switch expression is an atom: `1 + switch ... * 2` is `1 + (switch ...) * 2`.
    .{ .src = "brr n = 2; brr x = 1 + switch (n) { 1 => 10, 2 => 20, } * 2; brr a = [switch (n) { 2 => \"a\" }]; brr nested = switch (\"hi\") { \"hi\" => switch (n) { 2 => \"in\" } }; brr calls = 0; fn f() { calls += 1; return 2; } brr once = switch (f()) { 1 => 1, 2 => 2 };", .expect = &.{ .{ "x", "41" }, .{ "a", "[a]" }, .{ "nested", "in" }, .{ "calls", "1" }, .{ "once", "2" } } },
    .{ .src = "brr r = switch (9) { 1 => \"one\", else => null };", .expect = &.{.{ "r", "null" }} },
    .{ .src = "brr r = switch (2) { 1 => \"one\" };", .diagnostic = .no_switch_case_matched },
    // `and` / `or` short-circuit (#206).
    .{ .src = "brr calls = 0; fn t() { calls += 1; return true; } brr a = true or t(); brr b = false and t(); brr c = true || t(); brr d = false && t(); brr e = false or t(); brr f = true and t();", .expect = &.{ .{ "a", "true" }, .{ "b", "false" }, .{ "c", "true" }, .{ "d", "false" }, .{ "e", "true" }, .{ "f", "true" }, .{ "calls", "2" } } },
    .{ .src = "brr age = int(\"abc\"); brr bad = age == null or age < 0; brr a = [1, 2]; brr i = 5; brr found = i < a.len and a[i] == 2; brr x = 1; brr ok = x != null and x > 0;", .expect = &.{ .{ "bad", "true" }, .{ "found", "false" }, .{ "ok", "true" } } },
    // Operands must still be booleans when they are evaluated.
    .{ .src = "brr r = 1 or true;", .diagnostic = .invalid_binary_operands },
    .{ .src = "brr r = true and 1;", .diagnostic = .invalid_binary_operands },
    // try / catch / throw (#170).
    .{ .src = "brr m = \"\"; brr c = \"\"; brr v = 1; try { brr x = 1 / 0; } catch (e) { m = e.message; c = e.code; v = e.value; }", .expect = &.{ .{ "m", "Division by zero." }, .{ "c", "I025" }, .{ "v", "null" } } },
    .{ .src = "fn risky(n) { if (n > 2) { throw \"too big: \" + n; } return n; } brr log = []; try { log.push(risky(1)); log.push(risky(5)); log.push(\"not here\"); } catch (e) { log.push(e.message); log.push(e.code); }", .expect = &.{.{ "log", "[1,too big: 5,null]" }} },
    .{ .src = "brr v = null; brr m = \"\"; try { throw [1, 2]; } catch (e) { v = e.value; m = e.message; } brr t = \"\"; try { throw 1; } catch (e) { t = type(e); }", .expect = &.{ .{ "v", "[1,2]" }, .{ "m", "[1,2]" }, .{ "t", "struct" } } },
    // Nested try, rethrowing, and an error in the handler going to the outer catch.
    .{ .src = "brr r = \"\"; try { try { throw \"inner\"; } catch (e) { throw \"rethrown \" + e.message; } } catch (outer) { r = outer.message; } brr r2 = \"\"; try { try { [][0]; } catch { brr y = 1 / 0; } } catch (e) { r2 = e.code; }", .expect = &.{ .{ "r", "rethrown inner" }, .{ "r2", "I025" } } },
    // `break`, `continue` and `return` pass through `try`; the catch block runs only on errors.
    .{ .src = "brr seen = []; for (i in 0..5) { try { if (i == 1) { continue; } if (i == 3) { break; } seen.push(i); } catch { seen.push(\"never\"); } } fn f() { try { return 7; } catch { return 0; } } brr r = f();", .expect = &.{ .{ "seen", "[0,2]" }, .{ "r", "7" } } },
    // Errors in callbacks, and changes made before the error are kept.
    .{ .src = "brr count = 0; brr m = \"\"; try { count = 1; [1, 2].map((x) -> { throw \"in map \" + x; }); count = 2; } catch (e) { m = e.message; }", .expect = &.{ .{ "count", "1" }, .{ "m", "in map 1" } } },
    .{ .src = "brr c = \"\"; try { brr m = #[]; brr x = m[1.5]; } catch (e) { c = e.code; }", .expect = &.{.{ "c", "I047" }} },
    .{ .src = "throw \"boom\";", .diagnostic = .uncaught_throw },
    .{ .src = "fn f() { throw 42; } f();", .diagnostic = .uncaught_throw },
    .{ .src = "brr r = 0; switch (1) { }", .expect = &.{.{ "r", "0" }} },
    // Strings, enums, null, Integer == Float; a value of another type just doesn't match.
    .{ .src = "enum C { A, B, } fn f(x) { switch (x) { 1, \"1\" => { return \"one\"; } C.B => { return \"b\"; } null => { return \"null\"; } 2.0 => { return \"two\"; } } return \"none\"; } brr a = f(\"1\"); brr b = f(C.B); brr c = f(null); brr d = f(2); brr e = f(C.A); brr g = f(true);", .expect = &.{ .{ "a", "one" }, .{ "b", "b" }, .{ "c", "null" }, .{ "d", "two" }, .{ "e", "none" }, .{ "g", "none" } } },
    // The subject is evaluated once; case values only until a match.
    .{ .src = "brr n = 0; fn next() { n += 1; return n; } brr r = 0; switch (next()) { next() => r = 1, 1 => r = 2, next() => r = 3, }", .expect = &.{ .{ "r", "2" }, .{ "n", "2" } } },
    // Case blocks have their own scope; `break` and `continue` apply to the enclosing loop.
    .{ .src = "brr i = 0; brr s = 0; while (i < 10) { i += 1; switch (i) { 2 => { continue; } 5 => { break; } else => { brr t = i; s += t; } } }", .expect = &.{ .{ "i", "5" }, .{ "s", "8" } } },
    .{ .src = "fn f(x) { switch (x) { 1 => { return \"one\"; } } return \"other\"; } brr r = f(1);", .expect = &.{.{ "r", "one" }} },
    // Values of the same type that `==` can't compare are an error.
    .{ .src = "switch ([1]) { [1] => println(1), }", .diagnostic = .invalid_binary_operands },
    // do-while: the body runs before the first check; `continue` goes to the check, `break` ends the loop.
    .{ .src = "brr i = 10; do { i += 1; } while (i < 5);", .expect = &.{.{ "i", "11" }} },
    .{ .src = "brr i = 0; do { i += 1; } while (i < 5);", .expect = &.{.{ "i", "5" }} },
    .{ .src = "brr i = 0; brr s = 0; do { i += 1; if (i == 2) { continue; } s += i; } while (i < 4);", .expect = &.{ .{ "i", "4" }, .{ "s", "8" } } },
    .{ .src = "brr i = 0; do { i += 1; if (i == 3) { break; } } while (true); brr after = i;", .expect = &.{.{ "after", "3" }} },
    .{ .src = "fn f() { do { return 7; } while (true); } brr r = f();", .expect = &.{.{ "r", "7" }} },
    .{ .src = "brr i = 0; loop { i += 1; if (i == 5) { break; } }", .expect = &.{.{ "i", "5" }} },
    .{ .src = "brr s = 0; for (i in 0..5) { s += i; }", .expect = &.{.{ "s", "10" }} },
    .{ .src = "brr s = 0; for (i in 0..10) { if (i == 3) { break; } s += i; }", .expect = &.{.{ "s", "3" }} },
    .{ .src = "brr s = 0; for (v in [1, 2, 3]) { s += v; }", .expect = &.{.{ "s", "6" }} },
    .{ .src = "brr n = 0; for (c in \"abc\") { n += 1; }", .expect = &.{.{ "n", "3" }} },
    // Both range bounds must be integers (#110).
    .{ .src = "for (i in 0..\"x\") { }", .diagnostic = .range_bounds_not_integers },
    .{ .src = "for (i in 1.5..3) { }", .diagnostic = .range_bounds_not_integers },
    // `continue` skips only the current iteration and the program goes on after the loop (#135).
    .{ .src = "brr i = 0; brr s = 0; while (i < 5) { i += 1; if (i == 3) { continue; } s += i; } brr t = 1;", .expect = &.{ .{ "i", "5" }, .{ "s", "12" }, .{ "t", "1" } } },
    .{ .src = "brr s = 0; for (i in 0..5) { if (i == 1) { continue; } s += i; }", .expect = &.{.{ "s", "9" }} },
    .{ .src = "brr s = 0; for (v in [1, 2, 3]) { if (v == 2) { continue; } s += v; }", .expect = &.{.{ "s", "4" }} },
    .{ .src = "brr i = 0; brr s = 0; loop { i += 1; if (i > 4) { break; } if (i == 2) { continue; } s += i; }", .expect = &.{.{ "s", "8" }} },
    // `break` leaves only the innermost loop.
    .{ .src = "brr n = 0; for (i in 0..3) { for (j in 0..10) { if (j == 2) { break; } n += 1; } }", .expect = &.{.{ "n", "6" }} },
    .{ .src = "break;", .diagnostic = .break_outside_loop },
    .{ .src = "brr i = 0; if (true) { continue; }", .diagnostic = .break_outside_loop },
    // A function body is not inside the caller's loop.
    .{ .src = "fn f() { break; } for (i in 0..3) { f(); }", .diagnostic = .break_outside_loop },

    // Arrays.
    .{ .src = "brr a = [1, 2, 3]; brr x = a[1]; a[0] = 9; brr n = a.len;", .expect = &.{ .{ "a", "[9,2,3]" }, .{ "x", "2" }, .{ "n", "3" } } },
    .{ .src = "brr a = [[1], [2, 3]]; a[0].push(4); a.push([5]); brr x = a[1][1];", .expect = &.{ .{ "a", "[[1,4],[2,3],[5]]" }, .{ "x", "3" } } },
    .{ .src = "brr a = [1]; brr x = a[-1];", .diagnostic = .index_out_of_bounds },
    .{ .src = "brr a = [1]; brr x = a[true];", .diagnostic = .index_not_integer },
    // Empty arrays print correctly (#107).
    .{ .src = "brr a = []; brr b = [[], [1]];", .expect = &.{ .{ "a", "[]" }, .{ "b", "[[],[1]]" } } },
    // Index equal to the length is out of bounds (#101).
    .{ .src = "brr a = [1, 2, 3]; brr x = a[3];", .diagnostic = .index_out_of_bounds },
    .{ .src = "brr a = [1, 2, 3]; a[3] = 4;", .diagnostic = .index_out_of_bounds },
    .{ .src = "brr t = (1, 2); brr x = t.2;", .diagnostic = .tuple_index_out_of_bounds },
    .{ .src = "brr a = [1, 2, 3]; brr x = a[2]; brr t = (1, 2); brr y = t.1;", .expect = &.{ .{ "x", "3" }, .{ "y", "2" } } },

    // Functions.
    .{ .src = "fn add(x, y) { return x + y; } brr r = add(2, 3);", .expect = &.{.{ "r", "5" }} },
    .{ .src = "fn fib(n) { if (n < 2) { return n; } return fib(n - 1) + fib(n - 2); } brr r = fib(10);", .expect = &.{.{ "r", "55" }} },
    .{ .src = "fn f() { } brr r = f(); brr n = f() == null;", .expect = &.{ .{ "r", "null" }, .{ "n", "true" } } },
    .{ .src = "brr a = 1; brr r = a();", .diagnostic = .not_callable },
    // `return` inside loops leaves the function (#97).
    .{ .src = "fn w() { brr i = 0; while (i < 3) { return 42; } return 0; } brr r = w();", .expect = &.{.{ "r", "42" }} },
    .{ .src = "fn f() { loop { return 5; } } brr r = f();", .expect = &.{.{ "r", "5" }} },
    .{ .src = "fn f() { for (i in 0..10) { for (j in 0..10) { if (i * j == 6) { return i + j; } } } return 0; } brr r = f();", .expect = &.{.{ "r", "7" }} },
    .{ .src = "fn find(a, x) { for (v in a) { if (v == x) { return true; } } return false; } brr y = find([1, 2], 2); brr n = find([1, 2], 3);", .expect = &.{ .{ "y", "true" }, .{ "n", "false" } } },
    // `return` in a function called inside a loop doesn't end the loop.
    .{ .src = "fn one() { return 1; } brr s = 0; for (i in 0..3) { s += one(); }", .expect = &.{.{ "s", "3" }} },
    .{ .src = "fn f() { return 1; brr x = undefinedName; } brr r = f(); brr after = 2;", .expect = &.{ .{ "r", "1" }, .{ "after", "2" } } },
    // Top-level `return` ends the program.
    .{ .src = "brr a = 1; return; a = 2;", .expect = &.{.{ "a", "1" }} },

    // Values outliving the scope that created them.
    // Arrays returned from a function (#98).
    .{ .src = "fn mk() { brr q = []; for (i in 0..300) { q.push(i); } return q; } brr a = mk(); brr b = []; for (i in 0..300) { b.push(7); } brr x = a[299];", .expect = &.{.{ "x", "299" }} },
    .{ .src = "brr a = []; if (true) { brr inner = [1, 2]; a.push(inner); } brr junk = [9, 9, 9]; brr x = a[0][1];", .expect = &.{.{ "x", "2" }} },
    // Functions keep their defining scope alive (#99).
    .{ .src = "fn mk() { brr k = 5; fn inner() { return k; } return inner; } brr f = mk(); brr junk = [1, 2, 3, 4, 5, 6, 7, 8]; brr r = f();", .expect = &.{.{ "r", "5" }} },
    .{ .src = "fn mk() { brr n = 0; fn inc() { n += 1; return n; } return inc; } brr c = mk(); c(); c(); brr r = c();", .expect = &.{.{ "r", "3" }} },
    .{ .src = "brr fs = []; for (i in 0..3) { brr v = i * 10; fn get() { return v; } fs.push(get); } brr r = fs[1]();", .expect = &.{.{ "r", "10" }} },
    // Each character of a string loop is its own value (#106).
    .{ .src = "brr a = []; for (c in \"abc\") { a.push(c); }", .expect = &.{.{ "a", "[a,b,c]" }} },
    // Scopes that nothing captured are still freed (checked by the leak-detecting test allocator).
    .{ .src = "fn sq(x) { return x * x; } brr s = 0; for (i in 0..1000) { if (true) { s += sq(i); } }", .expect = &.{.{ "s", "332833500" }} },

    // Strings (#134). Lengths and indexes count bytes.
    .{ .src = "brr s = \"hello\"; brr n = s.len; brr c = s[1]; brr l = \"\".len; brr u = \"zó\".len;", .expect = &.{ .{ "n", "5" }, .{ "c", "e" }, .{ "l", "0" }, .{ "u", "3" } } },
    .{ .src = "brr s = \"hello\"; brr a = s.contains(\"ell\"); brr b = s.contains(\"x\"); brr c = s.startsWith(\"he\"); brr d = s.endsWith(\"lo\"); brr e = s.endsWith(\"he\");", .expect = &.{ .{ "a", "true" }, .{ "b", "false" }, .{ "c", "true" }, .{ "d", "true" }, .{ "e", "false" } } },
    .{ .src = "brr s = \"hello\"; brr a = s.indexOf(\"l\"); brr b = s.indexOf(\"x\") == null; brr c = s.slice(1, 3); brr d = s.slice(0, 0); brr e = s.slice(2, 5);", .expect = &.{ .{ "a", "2" }, .{ "b", "true" }, .{ "c", "el" }, .{ "d", "" }, .{ "e", "llo" } } },
    .{ .src = "brr a = \"a,b,,c\".split(\",\"); brr b = \"abc\".split(\"\"); brr c = \"abc\".split(\"x\"); brr n = a.len;", .expect = &.{ .{ "a", "[a,b,,c]" }, .{ "b", "[a,b,c]" }, .{ "c", "[abc]" }, .{ "n", "4" } } },
    .{ .src = "brr a = \"  hi \n\".trim(); brr b = \"MiXeD 1\".toUpper(); brr c = \"MiXeD 1\".toLower();", .expect = &.{ .{ "a", "hi" }, .{ "b", "MIXED 1" }, .{ "c", "mixed 1" } } },
    .{ .src = "brr s = \"  Hello, Patapim  \"; brr parts = s.trim().split(\", \"); brr p = parts[1].toUpper(); brr n = s.len;", .expect = &.{ .{ "p", "PATAPIM" }, .{ "n", "18" } } },
    // Methods keep their own string, also when another string is used in the arguments.
    .{ .src = "brr a = \"abc\"; brr b = \"b\"; brr r = a.contains(b.toUpper().toLower());", .expect = &.{.{ "r", "true" }} },
    .{ .src = "brr s = \"abc\"; brr c = s[3];", .diagnostic = .index_out_of_bounds },
    .{ .src = "brr s = \"abc\"; brr c = s[-1];", .diagnostic = .index_out_of_bounds },
    .{ .src = "brr s = \"abc\"; s[0] = \"x\";", .diagnostic = .string_immutable },
    .{ .src = "brr s = \"abc\".slice(2, 1);", .diagnostic = .slice_out_of_bounds },
    .{ .src = "brr s = \"abc\".slice(0, 4);", .diagnostic = .slice_out_of_bounds },
    .{ .src = "brr s = \"abc\".contains(1);", .diagnostic = .argument_type_mismatch },
    .{ .src = "brr s = \"abc\".contains();", .diagnostic = .argument_count_mismatch },
    .{ .src = "brr s = \"abc\".trim(1);", .diagnostic = .argument_count_mismatch },
    .{ .src = "brr s = \"abc\".nope();", .diagnostic = .member_access_on_non_struct },

    // `null` (#132): equal only to itself, comparable with every type, falsy.
    .{ .src = "brr n = null; brr a = n == null; brr b = null != null; brr c = 1 == null; brr d = null != \"x\"; brr e = [] == null; brr f = n; f = 1;", .expect = &.{ .{ "n", "null" }, .{ "a", "true" }, .{ "b", "false" }, .{ "c", "false" }, .{ "d", "true" }, .{ "e", "false" }, .{ "f", "1" } } },
    .{ .src = "struct P { x, } brr p = P { x: null }; brr a = p.x == null; brr b = p == null; brr t = 0; if (null) { t = 1; } else { t = 2; }", .expect = &.{ .{ "a", "true" }, .{ "b", "false" }, .{ "t", "2" } } },
    .{ .src = "fn find(arr, x) { for (v in arr) { if (v == x) { return v; } } return null; } if (find([1, 2, 3], 5) == null) { println(\"not found\"); } println(find([1, 2, 3], 2), null);", .output = "not found\n2 null\n" },
    .{ .src = "brr a = null + 1;", .diagnostic = .invalid_binary_operands },
    .{ .src = "brr a = null < 1;", .diagnostic = .invalid_binary_operands },
    .{ .src = "brr a = -null;", .diagnostic = .invalid_unary_operand },
    .{ .src = "brr n = null; brr a = n.x;", .diagnostic = .member_access_on_non_struct },
    .{ .src = "brr n = null; brr a = n[0];", .diagnostic = .not_indexable },
    .{ .src = "brr n = null; brr a = n();", .diagnostic = .not_callable },

    // Native functions need a library that exists (#150).
    .{ .src = "native fn f();", .diagnostic = .missing_native_library },
    .{ .src = "native \"does-not-exist.so\" fn f();", .diagnostic = .native_function_load_failed },

    // Enums (#131).
    .{ .src = "enum Color { RED, GREEN, BLUE, } brr c = Color.GREEN; brr a = c == Color.GREEN; brr b = c != Color.RED; brr d = c == null; brr t = 0; if (c == Color.GREEN) { t = 1; }", .expect = &.{ .{ "c", "Color.GREEN" }, .{ "a", "true" }, .{ "b", "true" }, .{ "d", "false" }, .{ "t", "1" } } },
    .{ .src = "enum Color { RED, GREEN } brr cs = [Color.RED, Color.GREEN]; struct P { c, } brr p = P { c: Color.RED }; brr a = p.c == cs[0]; println(cs, Color);", .expect = &.{.{ "a", "true" }}, .output = "[Color.RED,Color.GREEN] enum Color\n" },
    // Methods get the variant as `this`.
    .{ .src = "enum Dir { UP, DOWN, fn flip() { if (this == Dir.UP) { return Dir.DOWN; } return Dir.UP; } fn isUp() { return this == Dir.UP; } } brr d = Dir.UP.flip(); brr e = d.flip().isUp();", .expect = &.{ .{ "d", "Dir.DOWN" }, .{ "e", "true" } } },
    // Variants of different enums are never equal.
    .{ .src = "enum A { X, } enum B { X, } brr e = A.X == B.X;", .expect = &.{.{ "e", "false" }} },
    // Enums work outside the scope where they are declared.
    .{ .src = "fn mk() { enum E { ONE, TWO, fn next() { return E.TWO; } } return E.ONE; } brr n = mk().next();", .expect = &.{.{ "n", "E.TWO" }} },
    .{ .src = "enum Color { RED, } brr c = Color.PINK;", .diagnostic = .unknown_enum_variant },
    .{ .src = "enum Color { RED, } brr c = Color.RED.nope();", .diagnostic = .unknown_field_or_method },
    .{ .src = "enum Color { RED, } brr c = Color.RED == 1;", .diagnostic = .invalid_binary_operands },

    // Tuples.
    .{ .src = "brr t = (1, \"two\", 3); brr x = t.1;", .expect = &.{ .{ "t", "(1, two, 3)" }, .{ "x", "two" } } },

    // Structs.
    .{ .src = "struct P { x, y, fn sum() { return this.x + this.y; } } brr p = P { x: 1, y: 2 }; p.x = 10; brr a = p.x; brr s = p.sum();", .expect = &.{ .{ "a", "10" }, .{ "s", "12" } } },
    .{ .src = "struct P { x, } brr p = P { x: 1 }; brr a = p.nope;", .diagnostic = .unknown_field_or_method },
    // A struct literal must give every field, once (#178).
    .{ .src = "struct P { x, } brr p = P { };", .diagnostic = .missing_struct_fields },
    .{ .src = "struct P { x, y, z, } brr p = P { y: 1 };", .diagnostic = .missing_struct_fields },
    .{ .src = "struct P { x, } brr p = P { x: 1, x: 2 };", .diagnostic = .duplicate_struct_field },
    .{ .src = "struct P { x, y, } brr p = P { y: 2, x: null }; brr a = p.x; brr b = p.y; brr q = #{ }; brr r = #{ a: 1, b: 2 };", .expect = &.{ .{ "a", "null" }, .{ "b", "2" } } },
    .{ .src = "brr q = #{ a: 1, a: 2 };", .diagnostic = .duplicate_struct_field },
    // Methods taken as values stay bound to their target (#185).
    .{ .src = "struct P { x, fn get() { return this.x; } fn inc() { this.x += 1; } } brr p = P { x: 1 }; brr g = p.get; brr i = p.inc; i(); brr r = g(); brr a = [1]; brr push = a.push; push(2); brr t = \"ab\".toUpper;", .expect = &.{ .{ "r", "2" }, .{ "a", "[1,2]" } } },
    .{ .src = "struct P { x, fn inc() { this.x += 1; } } const c = P { x: 1 }; brr i = c.inc; i();", .diagnostic = .assign_to_immutable },
    .{ .src = "struct P { x, } brr p = P { y: 1 };", .diagnostic = .unknown_struct_field },
    // Structs are values: storing one copies it (#119).
    .{ .src = "struct P { x, } brr p = P { x: 1 }; brr q = p; q.x = 2; brr a = p.x; brr b = q.x;", .expect = &.{ .{ "a", "1" }, .{ "b", "2" } } },
    .{ .src = "struct P { x, } fn set(s) { s.x = 5; return s.x; } brr p = P { x: 1 }; brr r = set(p); brr a = p.x;", .expect = &.{ .{ "r", "5" }, .{ "a", "1" } } },
    .{ .src = "struct P { x, } brr p = P { x: 1 }; brr arr = [p]; arr.push(p); p.x = 2; brr a = arr[0].x; brr b = arr[1].x;", .expect = &.{ .{ "a", "1" }, .{ "b", "1" } } },
    .{ .src = "struct P { x, } brr arr = [P { x: 1 }]; for (s in arr) { s.x = 9; } arr[0].x = 5; brr a = arr[0].x;", .expect = &.{.{ "a", "5" }} },
    .{ .src = "struct I { v, } struct O { i, } brr i = I { v: 1 }; brr o = O { i: i }; i.v = 2; brr c = o; c.i.v = 3; o.i.v = 4; brr a = o.i.v; brr b = c.i.v;", .expect = &.{ .{ "a", "4" }, .{ "b", "3" } } },
    // Arrays stay references, also inside structs (#119).
    .{ .src = "struct P { x, } brr a = [1]; brr b = a; b.push(2); brr p = P { x: a }; brr q = p; q.x.push(3); brr n = a.len;", .expect = &.{.{ "n", "3" }} },
    // Methods change the struct they're called on.
    .{ .src = "struct C { n, fn inc() { this.n += 1; } fn inc2() { this.inc(); this.inc(); } } brr c = C { n: 0 }; c.inc(); c.inc2(); brr a = c.n;", .expect = &.{.{ "a", "3" }} },
    // `const` structs can't be changed, also from inner scopes and through methods (#108).
    .{ .src = "struct P { x, } const p = P { x: 1 }; if (true) { p.x = 5; }", .diagnostic = .assign_to_immutable },
    .{ .src = "struct I { v, } struct O { i, } const o = O { i: I { v: 1 } }; o.i.v = 2;", .diagnostic = .assign_to_immutable },
    .{ .src = "struct C { n, fn inc() { this.n += 1; } } const c = C { n: 0 }; c.inc();", .diagnostic = .assign_to_immutable },
    .{ .src = "struct C { n, fn get() { return this.n; } } const c = C { n: 4 }; brr a = c.get();", .expect = &.{.{ "a", "4" }} },
    // Methods work outside the scope where the struct is declared, and use their own struct's methods (#138).
    .{ .src = "fn mk() { struct P { x, fn get() { return this.x; } } return P { x: 7 }; } brr p = mk(); brr r = p.get();", .expect = &.{.{ "r", "7" }} },
    .{ .src = "fn mk() { struct P { x, fn get() { return 1; } } return P { x: 0 }; } struct P { x, fn get() { return 2; } } brr p = mk(); brr r = p.get();", .expect = &.{.{ "r", "1" }} },
    // Member access in call arguments doesn't change the receiver (#100).
    .{ .src = "struct P { x, fn get(n) { return this.x; } } brr a = P { x: 1 }; brr b = P { x: 2 }; brr r = a.get(b.x);", .expect = &.{.{ "r", "1" }} },
    .{ .src = "brr a = []; brr b = [5]; a.push(b[0]); brr n = a.len; brr m = b.len;", .expect = &.{ .{ "n", "1" }, .{ "m", "1" } } },

    // Unknown struct types report a diagnostic (#113).
    .{ .src = "brr a = Nope { x: 1 };", .diagnostic = .unknown_struct_type },
    // Anonymous struct literals accept any fields (#113).
    .{ .src = "brr p = #{ x: 1 }; p.x = 2; brr x = p.x;", .expect = &.{.{ "x", "2" }} },
    .{ .src = "brr p = #{ x: 1 }; brr y = p.y;", .diagnostic = .unknown_field_or_method },
    // Members of non-struct values (#113).
    .{ .src = "brr n = 1; brr y = n.x;", .diagnostic = .member_access_on_non_struct },
    .{ .src = "brr n = 1; n.x = 2;", .diagnostic = .member_access_on_non_struct },

    // Errors in operators are reported as diagnostics (#112).
    .{ .src = "brr x = 1 + true;", .diagnostic = .invalid_binary_operands },
    .{ .src = "brr x = \"a\" < 1;", .diagnostic = .invalid_binary_operands },
    .{ .src = "brr x = 1 / 0;", .diagnostic = .division_by_zero },
    .{ .src = "brr x = 1 % 0;", .diagnostic = .division_by_zero },
    .{ .src = "brr x = 1.5 / 0.0;", .diagnostic = .division_by_zero },
    .{ .src = "brr x = !1;", .diagnostic = .invalid_unary_operand },
    .{ .src = "brr x = -true;", .diagnostic = .invalid_unary_operand },

    // Indexing values that aren't arrays or strings (#102).
    .{ .src = "brr t = true; brr c = t[0];", .diagnostic = .not_indexable },
    .{ .src = "brr n = 1; n[0] = 2;", .diagnostic = .not_indexable },

    // Assigning to a constant and redeclaring a name in the same scope are reported (#173).
    .{ .src = "const k = 1; k = 2;", .diagnostic = .assign_to_immutable },
    .{ .src = "const k = 1; k += 2;", .diagnostic = .assign_to_immutable },
    .{ .src = "const k = 1; k++;", .diagnostic = .assign_to_immutable },
    .{ .src = "const k = 1; fn f() { k = 2; } f();", .diagnostic = .assign_to_immutable },
    .{ .src = "brr x = 1; brr x = 2;", .diagnostic = .already_declared },
    .{ .src = "brr x = 1; const x = 2;", .diagnostic = .already_declared },
    .{ .src = "fn g() { } fn g() { }", .diagnostic = .already_declared },
    .{ .src = "fn g(a, a) { return a; }", .diagnostic = .already_declared },
    .{ .src = "brr f = (a, a) -> { return a; };", .diagnostic = .already_declared },
    .{ .src = "struct P { x, } struct P { y, }", .diagnostic = .already_declared },
    .{ .src = "enum E { A, } enum E { B, }", .diagnostic = .already_declared },
    // Shadowing in an inner scope is allowed.
    .{ .src = "brr x = 1; brr y = 0; if (true) { brr x = 2; y = x; } fn f(x) { return x; } brr z = f(3);", .expect = &.{ .{ "x", "1" }, .{ "y", "2" }, .{ "z", "3" } } },

    // Recursion deeper than the call depth limit is reported (#176).
    .{ .src = "fn f() { return f(); } f();", .diagnostic = .call_depth_exceeded, .max_call_depth = 50 },
    .{ .src = "fn f(n) { if (n == 0) { return 0; } return 1 + f(n - 1); } brr r = f(50);", .expect = &.{.{ "r", "50" }}, .max_call_depth = 51 },
    .{ .src = "fn f(n) { if (n == 0) { return 0; } return 1 + f(n - 1); } brr r = f(51);", .diagnostic = .call_depth_exceeded, .max_call_depth = 51 },
    // The depth goes back down when calls return: many calls in sequence are fine.
    .{ .src = "fn f() { return 1; } brr s = 0; for (i in 0 .. 200) { s += f(); }", .expect = &.{.{ "s", "200" }}, .max_call_depth = 5 },

    // An array that contains itself prints as `[...]` (#177).
    .{ .src = "brr a = []; a.push(a); a.push(1); println(a);", .output = "[[...],1]\n" },
    .{ .src = "brr a = [1]; brr b = [a, a]; println(b);", .output = "[[1],[1]]\n" },
    .{ .src = "struct S { arr, } brr a = []; a.push(S { arr: a }); println(a);", .output = "[S {arr: [...]}]\n" },

    // Function calls check the number of arguments (#103).
    .{ .src = "fn f(a, b) { return a; } brr x = f(1);", .diagnostic = .argument_count_mismatch },
    .{ .src = "fn f(a, b) { return a; } brr x = f(1, 2, 3);", .diagnostic = .argument_count_mismatch },
};

fn runTestCase(comptime case: TestCase) !void {
    const expected_err: ?Interpreter.Error = if (case.diagnostic) |d| @errorCast(d.info().err) else case.err;

    const alloc = std.testing.allocator;

    var lexer: Lexer = .{ .source = case.src };
    var parser = Parser.init(alloc, &lexer);
    defer parser.deinit(true);
    const module = try parser.parseWholeSource();

    var interpreter = try Interpreter.init(alloc, &parser.tree);
    defer interpreter.deinit();
    if (case.max_call_depth) |limit| interpreter.max_call_depth = limit;

    var output = std.ArrayList(u8).init(alloc);
    defer output.deinit();
    const output_writer = output.writer();
    interpreter.output = output_writer.any();
    var input = std.io.fixedBufferStream(case.input);
    const input_reader = input.reader();
    interpreter.input = input_reader.any();

    interpreter.interpret(module) catch |err| {
        const expected = expected_err orelse return err;
        try std.testing.expectEqual(expected, err);
        if (case.diagnostic) |d| {
            const log = interpreter.diagnostic_log.items;
            try std.testing.expect(log.len > 0);
            try std.testing.expectEqualStrings(comptime diagnostics.code(d), log[log.len - 1].code.?);
        }
        return;
    };
    if (expected_err) |expected| {
        std.debug.print("expected error {s}, but program succeeded\n", .{@errorName(expected)});
        return error.TestExpectedError;
    }

    if (case.output) |expected| std.testing.expectEqualStrings(expected, output.items) catch |err| {
        std.debug.print("program output\n", .{});
        return err;
    };

    for (case.expect) |pair| {
        const value = interpreter.getGlobal(pair[0]) orelse {
            std.debug.print("global '{s}' not defined\n", .{pair[0]});
            return error.TestExpectedEqual;
        };
        const actual = try value.toString(alloc);
        defer alloc.free(actual);
        std.testing.expectEqualStrings(pair[1], actual) catch |err| {
            std.debug.print("global '{s}'\n", .{pair[0]});
            return err;
        };
    }
}

test "Interpreter regression cases" {
    var failed: usize = 0;
    // `inline` so each case is comptime-known, which lets diagnostics be checked by name.
    inline for (test_cases) |case| {
        runTestCase(case) catch |err| {
            std.debug.print("FAILED ({s}):\n  {s}\n\n", .{ @errorName(err), case.src });
            failed += 1;
        };
    }
    try std.testing.expectEqual(0, failed);
}

test "Functions run and report diagnostics in the file they were defined in" {
    const alloc = std.testing.allocator;

    const source_a = "fn ok() { return 1; } fn fail(x) { return x / 0; }";
    var lexer_a: Lexer = .{ .source = source_a, .source_id = "a.brr" };
    var parser_a = Parser.init(alloc, &lexer_a);
    defer parser_a.deinit(true);
    const root_a = try parser_a.parseWholeSource();

    var interpreter = try Interpreter.init(alloc, &parser_a.tree);
    defer interpreter.deinit();
    try interpreter.interpret(root_a);

    // b.brr calls functions defined in a.brr.
    const sources_b = [_][]const u8{ "brr r = fail(1);", "brr r = ok(); brr z = r / 0;" };
    const expected = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "a.brr", source_a, "x / 0" }, // The error inside `fail` is in a.brr,
        .{ "b.brr", sources_b[1], "r / 0" }, // and after `ok` returns, b.brr is current again.
    };
    // Trees must outlive the interpreter (see `Interpreter.tree`), so both stay alive until the end.
    var lexers = [2]Lexer{ .{ .source = sources_b[0], .source_id = "b.brr" }, .{ .source = sources_b[1], .source_id = "b.brr" } };
    var parsers = [2]Parser{ Parser.init(alloc, &lexers[0]), Parser.init(alloc, &lexers[1]) };
    defer for (&parsers) |*parser_b| parser_b.deinit(true);
    for (expected, &parsers) |want, *parser_b| {
        const root_b = try parser_b.parseWholeSource();

        interpreter.tree = &parser_b.tree;
        try std.testing.expectError(error.DivisionByZero, interpreter.interpret(root_b));

        const diagnostic = interpreter.diagnostic_log.getLast();
        try std.testing.expectEqualStrings(want[0], diagnostic.source_id);
        try std.testing.expectEqual(std.mem.indexOf(u8, want[1], want[2]).?, diagnostic.labels[0].span.start);
    }
}

const Program = @import("../Program.zig");

const ImportCase = struct {
    files: []const [2][]const u8, // { path, source }; `main.brr` is run.
    expect: []const [2][]const u8 = &.{}, // { global name, expected toString() }
    output: ?[]const u8 = null,
    code: ?[]const u8 = null, // Expected diagnostic code, from loading or running.
    file: ?[]const u8 = null, // File the diagnostic is in, if not `main.brr`.
    library_paths: []const []const u8 = &.{}, // Library folders, relative to the test's folder.
    stdlib: bool = false, // Whether the standard library (`lib/` in the repository) is a library folder.
};

const lib = "pub fn add(a, b) { return a + b; } pub const PI = 3; pub struct P { x, fn get() { return this.x; } } pub enum C { A, B, }";

const import_cases = [_]ImportCase{
    // Plain imports copy the exports: functions, constants, structs and enums.
    .{ .files = &.{ .{ "lib.brr", lib }, .{ "main.brr", "import \"lib.brr\"; brr r = add(1, 2); brr pi = PI; brr g = P { x: 5 }.get(); brr c = C.B;" } }, .expect = &.{ .{ "r", "3" }, .{ "pi", "3" }, .{ "g", "5" }, .{ "c", "C.B" } } },
    // `as` imports give a namespace.
    .{ .files = &.{ .{ "lib.brr", lib }, .{ "main.brr", "import \"lib.brr\" as lib; brr r = lib.add(1, 2); brr p = lib.P { x: 5 }; brr g = p.get(); brr c = lib.C.A;" } }, .expect = &.{ .{ "r", "3" }, .{ "g", "5" }, .{ "c", "C.A" } } },
    // An imported file's functions use its own top-level scope, and namespaces show its current values.
    .{ .files = &.{ .{ "lib.brr", "pub brr count = 0; pub fn inc() { count += 1; return count; }" }, .{ "main.brr", "import \"lib.brr\" as lib; lib.inc(); brr n = lib.inc(); brr live = lib.count;" } }, .expect = &.{ .{ "n", "2" }, .{ "live", "2" } } },
    // Each file runs once, however often it is imported.
    .{ .files = &.{ .{ "lib.brr", "println(\"loaded\"); pub fn f() { return 1; }" }, .{ "a.brr", "import \"lib.brr\" as lib; pub fn g() { return lib.f(); }" }, .{ "main.brr", "import \"lib.brr\"; import \"a.brr\"; import \"lib.brr\" as again; brr r = f() + g() + again.f();" } }, .expect = &.{.{ "r", "3" }}, .output = "loaded\n" },
    // Paths are relative to the importing file.
    .{ .files = &.{ .{ "sub/b.brr", "pub fn b() { return 2; }" }, .{ "sub/a.brr", "import \"b.brr\"; pub fn a() { return b() * 10; }" }, .{ "main.brr", "import \"sub/a.brr\"; brr r = a();" } }, .expect = &.{.{ "r", "20" }} },
    // Names a file imported are not passed on to files importing it.
    .{ .files = &.{ .{ "lib.brr", lib }, .{ "mid.brr", "import \"lib.brr\"; pub fn mid() { return add(1, 1); }" }, .{ "main.brr", "import \"mid.brr\"; brr r = mid(); brr s = add(1, 1);" } }, .code = diagnostics.code(diagnostics.Analysis.unknown_variable) },
    // Only `pub` definitions are exported; private ones still work inside their file (#159).
    .{ .files = &.{ .{ "lib.brr", "fn helper() { return 2; } pub fn twice(x) { return x * helper(); }" }, .{ "main.brr", "import \"lib.brr\" as lib; import \"lib.brr\"; brr r = lib.twice(3) + twice(1);" } }, .expect = &.{.{ "r", "8" }} },
    .{ .files = &.{ .{ "lib.brr", "fn helper() { return 2; }" }, .{ "main.brr", "import \"lib.brr\" as lib; brr r = lib.helper();" } }, .code = diagnostics.code(diagnostics.Interpreter.private_module_member) },
    .{ .files = &.{ .{ "lib.brr", "fn helper() { return 2; }" }, .{ "main.brr", "import \"lib.brr\"; brr r = helper();" } }, .code = diagnostics.code(diagnostics.Analysis.unknown_variable) },
    .{ .files = &.{ .{ "lib.brr", "struct S { x, }" }, .{ "main.brr", "import \"lib.brr\" as lib; brr s = lib.S { x: 1 };" } }, .code = diagnostics.code(diagnostics.Interpreter.unknown_struct_type) },
    // `pub` is only allowed before top-level definitions.
    .{ .files = &.{.{ "main.brr", "fn f() { pub brr x = 1; }" }}, .code = diagnostics.code(diagnostics.Parser.misplaced_pub) },
    .{ .files = &.{.{ "main.brr", "pub println(1);" }}, .code = diagnostics.code(diagnostics.Parser.misplaced_pub) },
    .{ .files = &.{.{ "main.brr", "pub pub fn f() { }" }}, .code = diagnostics.code(diagnostics.Parser.misplaced_pub) },
    // Library folders are searched after the importing file's folder, in order (#160).
    .{ .files = &.{ .{ "libs/json.brr", "pub fn parse() { return 1; }" }, .{ "main.brr", "import \"json.brr\" as json; brr r = json.parse();" } }, .library_paths = &.{"libs"}, .expect = &.{.{ "r", "1" }} },
    .{ .files = &.{ .{ "libs/u.brr", "pub fn v() { return 1; }" }, .{ "u.brr", "pub fn v() { return 2; }" }, .{ "main.brr", "import \"u.brr\"; brr r = v();" } }, .library_paths = &.{"libs"}, .expect = &.{.{ "r", "2" }} },
    .{ .files = &.{ .{ "libs1/u.brr", "pub fn v() { return 1; }" }, .{ "libs2/u.brr", "pub fn v() { return 2; }" }, .{ "libs2/w.brr", "pub fn w() { return 3; }" }, .{ "main.brr", "import \"u.brr\"; import \"w.brr\"; brr r = v() + w();" } }, .library_paths = &.{ "libs1", "libs2" }, .expect = &.{.{ "r", "4" }} },
    // A library's own imports are relative to the library.
    .{ .files = &.{ .{ "libs/b.brr", "pub fn b() { return 5; }" }, .{ "libs/a.brr", "import \"b.brr\"; pub fn a() { return b(); }" }, .{ "main.brr", "import \"a.brr\"; brr r = a();" } }, .library_paths = &.{"libs"}, .expect = &.{.{ "r", "5" }} },
    .{ .files = &.{ .{ "libs/x.brr", "" }, .{ "main.brr", "import \"nope.brr\";" } }, .library_paths = &.{"libs"}, .code = diagnostics.code(diagnostics.Analysis.import_failed) },
    // Analysis of closures (#73): they see the names of the blocks and loops they are created in.
    .{ .files = &.{.{ "main.brr", "brr fs = []; for (i in 0 .. 2) { brr k = i * 10; fs.push((x) -> { return x + i + k; }); } brr r = fs[1](100);" }}, .expect = &.{.{ "r", "111" }} },
    .{ .files = &.{.{ "main.brr", "brr f = (a) -> { return a + nope; };" }}, .code = diagnostics.code(diagnostics.Analysis.unknown_variable) },
    // Errors.
    .{ .files = &.{ .{ "a.brr", "import \"main.brr\";" }, .{ "main.brr", "import \"a.brr\";" } }, .code = diagnostics.code(diagnostics.Analysis.import_cycle), .file = "a.brr" },
    .{ .files = &.{.{ "main.brr", "import \"main.brr\";" }}, .code = diagnostics.code(diagnostics.Analysis.import_cycle) },
    .{ .files = &.{.{ "main.brr", "import \"nope.brr\";" }}, .code = diagnostics.code(diagnostics.Analysis.import_failed) },
    .{ .files = &.{ .{ "lib.brr", "brr x = ;" }, .{ "main.brr", "import \"lib.brr\";" } }, .code = diagnostics.code(diagnostics.Parser.expected_expression_atom), .file = "lib.brr" },
    .{ .files = &.{ .{ "lib.brr", lib }, .{ "main.brr", "fn add() { } import \"lib.brr\";" } }, .code = diagnostics.code(diagnostics.Interpreter.import_conflict) },
    .{ .files = &.{ .{ "lib.brr", lib }, .{ "main.brr", "import \"lib.brr\" as lib; brr x = lib.nope;" } }, .code = diagnostics.code(diagnostics.Interpreter.unknown_module_member) },
    // Runtime errors inside an imported file are reported in that file.
    .{ .files = &.{ .{ "lib.brr", "pub fn bad() { return 1 / 0; }" }, .{ "main.brr", "import \"lib.brr\"; bad();" } }, .code = diagnostics.code(diagnostics.Interpreter.division_by_zero), .file = "lib.brr" },

    // The standard library, imported from `lib/` (#169).
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"math.brr\" as math; println(math.PI, math.E, math.abs(-3), math.abs(2.5), math.abs(0), math.min(3, 7), math.min(2.5, -1), math.max(3, 7.5), math.max(4, 4));" }}, .output = "3.141592653589793 2.718281828459045 3 2.5 0 3 -1 7.5 4\n" },
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"math.brr\" as math; println(math.clamp(15, 0, 10), math.clamp(-1, 0, 10), math.clamp(5, 0, 10), math.clamp(0.5, 0, 1));" }}, .output = "10 0 5 0.5\n" },
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"math.brr\" as math; println(math.pow(2, 10), math.pow(3, 0), math.pow(-2, 3), math.pow(2, -2), math.pow(2.5, 2), math.pow(2, 62), math.pow(2, 1.5));" }}, .output = "1024 1 -8 0.25 6.25 4611686018427387904 null\n" },
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"math.brr\" as math; println(math.floor(2.7), math.floor(-2.2), math.floor(5), math.floor(-3.0), math.ceil(2.1), math.ceil(-2.7), math.ceil(4));" }}, .output = "2 -3 5 -3 3 -2 4\n" },
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"math.brr\" as math; println(math.round(2.5), math.round(-2.5), math.round(2.4999), math.round(-0.4), math.round(7), type(math.floor(1e300)), type(math.round(1.5)));" }}, .output = "3 -3 2 0 7 float int\n" },
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"strings.brr\" as strings; println(strings.repeat(\"ab\", 3), strings.repeat(\"x\", 0), strings.padLeft(\"7\", 3, \"0\"), strings.padLeft(\"1234\", 3, \"0\"), strings.padRight(\"ab\", 4, \".\") + \"|\", strings.reverse(\"hello\"), strings.reverse(\"\"));" }}, .output = "ababab  007 1234 ab..| olleh \n" },
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"strings.brr\" as strings; println(strings.isDigit(\"0123456789\"), strings.isDigit(\"\"), strings.isDigit(\"12a\"), strings.isDigit(\"-1\"), strings.isAlpha(\"abcXYZ\"), strings.isAlpha(\"a1\"), strings.isAlpha(\"\"));" }}, .output = "true false false false true false false\n" },
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"arrays.brr\" as arrays; println(arrays.range(5), arrays.range(0), arrays.sum([1, 2, 3]), arrays.sum([]), arrays.sum([0.5, 1]), arrays.product([2, 3, 4]), arrays.product([]));" }}, .output = "[0,1,2,3,4] [] 6 0 1.5 24 1\n" },
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"arrays.brr\" as arrays; println(arrays.zip([1, 2, 3], [\"a\", \"b\"]), arrays.zip([], [1]));" }}, .output = "[(1, a),(2, b)] []\n" },
    // Plain imports work too, and a project file with the same name replaces the library.
    .{ .stdlib = true, .files = &.{.{ "main.brr", "import \"math.brr\"; brr r = max(1, 2) + abs(-3);" }}, .expect = &.{.{ "r", "5" }} },
    .{ .stdlib = true, .files = &.{ .{ "math.brr", "pub fn max(a, b) { return 42; }" }, .{ "main.brr", "import \"math.brr\" as math; brr r = math.max(1, 2);" } }, .expect = &.{.{ "r", "42" }} },
};

fn runImportCase(case: ImportCase) !void {
    const alloc = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for (case.files) |file| {
        if (std.fs.path.dirname(file[0])) |dir| try tmp.dir.makePath(dir);
        try tmp.dir.writeFile(.{ .sub_path = file[0], .data = file[1] });
    }
    const main_path = try tmp.dir.realpathAlloc(alloc, "main.brr");
    defer alloc.free(main_path);

    var program = Program.init(alloc);
    defer program.deinit();
    var library_paths: [5][]const u8 = undefined;
    defer for (library_paths[0..case.library_paths.len]) |path| alloc.free(path);
    for (case.library_paths, 0..) |path, i| library_paths[i] = try tmp.dir.realpathAlloc(alloc, path);
    var path_count = case.library_paths.len;
    if (case.stdlib) {
        library_paths[path_count] = @import("build_options").stdlib_path;
        path_count += 1;
    }
    program.library_paths = library_paths[0..path_count];
    var interpreter: ?Interpreter = null;
    defer if (interpreter) |*i| i.deinit();
    var output = std.ArrayList(u8).init(alloc);
    defer output.deinit();

    const diagnostic = run: {
        const main = program.loadFile(main_path) catch break :run program.diagnostics.getLastOrNull();
        interpreter = try Interpreter.init(alloc, &main.parser.tree);
        const i = &interpreter.?;
        i.program = &program;
        i.output = output.writer().any();
        i.interpret(main.root) catch break :run i.diagnostic_log.getLastOrNull();
        break :run null;
    };

    if (case.code) |code| {
        const found = diagnostic orelse return error.TestExpectedError;
        try std.testing.expectEqualStrings(code, found.code.?);
        try std.testing.expectEqualStrings(case.file orelse "main.brr", std.fs.path.basename(found.source_id));
        return;
    }
    if (diagnostic) |found| {
        std.debug.print("unexpected {s}: {s}\n", .{ found.code.?, found.message });
        return error.TestUnexpectedError;
    }

    if (case.output) |expected| try std.testing.expectEqualStrings(expected, output.items);
    for (case.expect) |pair| {
        const value = interpreter.?.getGlobal(pair[0]) orelse return error.TestExpectedEqual;
        const actual = try value.toString(alloc);
        defer alloc.free(actual);
        try std.testing.expectEqualStrings(pair[1], actual);
    }
}

test "Imports" {
    var failed: usize = 0;
    for (import_cases) |case| {
        runImportCase(case) catch |err| {
            std.debug.print("FAILED ({s}): {s}\n\n", .{ @errorName(err), case.files[case.files.len - 1][1] });
            failed += 1;
        };
    }
    try std.testing.expectEqual(0, failed);
}

const runtime = @import("runtime.zig");

// Native functions for the test below, called through the `NativeValue` layout (#190).
fn nativeAdd(args: [*]const runtime.NativeValue, args_len: usize, result: *runtime.NativeValue) callconv(.C) void {
    if (args_len != 2 or args[0].tag != .integer or args[1].tag != .integer) return;
    result.* = .{ .tag = .integer, .payload = .{ .integer = args[0].payload.integer + args[1].payload.integer } };
}

// Returns its argument unchanged.
fn nativeEcho(args: [*]const runtime.NativeValue, args_len: usize, result: *runtime.NativeValue) callconv(.C) void {
    if (args_len == 1) result.* = args[0];
}

fn nativeBadTag(args: [*]const runtime.NativeValue, args_len: usize, result: *runtime.NativeValue) callconv(.C) void {
    _ = args;
    _ = args_len;
    result.* = .{ .tag = @enumFromInt(99), .payload = .{ .integer = 0 } };
}

fn runNative(src: []const u8, output: *std.ArrayList(u8)) !?[]const u8 {
    const alloc = std.testing.allocator;
    var lexer: Lexer = .{ .source = src };
    var parser = Parser.init(alloc, &lexer);
    defer parser.deinit(true);
    const module = try parser.parseWholeSource();

    var interpreter = try Interpreter.init(alloc, &parser.tree);
    defer interpreter.deinit();
    interpreter.output = output.writer().any();
    const any: []const runtime.NativeFunctionValue.Arg = &.{};
    const two: []const runtime.NativeFunctionValue.Arg = &.{ .{ .name = "a", .type = .Unknown }, .{ .name = "b", .type = .Unknown } };
    const one: []const runtime.NativeFunctionValue.Arg = &.{.{ .name = "a", .type = .Unknown }};
    try interpreter.global_env.define(try interpreter.intern("add"), .{ .NativeFunction = &.{ .name = "add", .parameters = two, .fn_ptr = &nativeAdd } }, false);
    try interpreter.global_env.define(try interpreter.intern("echo"), .{ .NativeFunction = &.{ .name = "echo", .parameters = one, .fn_ptr = &nativeEcho } }, false);
    try interpreter.global_env.define(try interpreter.intern("bad"), .{ .NativeFunction = &.{ .name = "bad", .parameters = any, .fn_ptr = &nativeBadTag } }, false);

    interpreter.interpret(module) catch return interpreter.diagnostic_log.getLast().code.?;
    return null;
}

test "Native functions receive and return NativeValues" {
    var output = std.ArrayList(u8).init(std.testing.allocator);
    defer output.deinit();

    try std.testing.expectEqual(null, try runNative("println(add(2, 40), add(\"a\", 1), echo(-7), echo(1.5), echo(true), echo(\"hi\"), echo(\"\"), echo(null));", &output));
    try std.testing.expectEqualStrings("42 null -7 1.5 true hi  null\n", output.items);

    // Values native code can't receive, and results with an unknown tag.
    try std.testing.expectEqualStrings(diagnostics.code(diagnostics.Interpreter.native_argument_unsupported), (try runNative("echo([1]);", &output)).?);
    try std.testing.expectEqualStrings(diagnostics.code(diagnostics.Interpreter.native_argument_unsupported), (try runNative("struct P { x, } echo(P { x: 1 });", &output)).?);
    try std.testing.expectEqualStrings(diagnostics.code(diagnostics.Interpreter.native_invalid_result), (try runNative("bad();", &output)).?);
}

// Every value is copied often, so keep it small (#185).
test "RuntimeValue stays small" {
    try std.testing.expect(@sizeOf(runtime.RuntimeValue) <= 24);
}
