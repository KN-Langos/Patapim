//! Central registry of every diagnostic (error) Patapim can report.
//!
//! Each stage of the language has its own enum. The enum value is the diagnostic's number,
//! and the code shown to users is the stage prefix followed by that number, e.g. `I011`.
//!
//! To add a diagnostic:
//! 1. Add an entry to the stage's enum with the next free number.
//!    The compiler rejects duplicate numbers.
//! 2. Add its message, label and Zig error to the `info` switch below the enum.
//!    The message is a format string; its arguments are checked at comptime
//!    at every place the diagnostic is reported.
//! 3. Report it, e.g. `return self.report(.index_out_of_bounds, node.span, .{index});`.
//!
//! Never renumber or reuse a number, so codes stay searchable for users.

const std = @import("std");

const reportz = @import("reportz");

const common = @import("common.zig");

pub const Info = struct {
    // Format string of the main message. Arguments come from the call site.
    message: []const u8,
    // Short text shown next to the highlighted source code.
    label: []const u8,
    // Zig error returned to the caller. Must be in the stage's error set.
    err: anyerror,
};

// Code shown to the user, e.g. `I011`.
pub fn code(comptime diagnostic: anytype) []const u8 {
    return std.fmt.comptimePrint("{s}{d:0>3}", .{ @TypeOf(diagnostic).prefix, @intFromEnum(diagnostic) });
}

// Builds a renderable diagnostic. Message and label are allocated with `allocator`.
pub fn build(
    comptime diagnostic: anytype,
    args: anytype,
    allocator: std.mem.Allocator,
    source_id: []const u8,
    span: common.Span,
) std.mem.Allocator.Error!reportz.reports.Diagnostic {
    const info = comptime diagnostic.info();

    const labels = try allocator.alloc(reportz.reports.Label, 1);
    labels[0] = .{
        .span = span.asReportz(),
        .message = info.label,
        .color = @TypeOf(diagnostic).color,
    };

    return .{
        .source_id = source_id,
        .severity = .@"error",
        .code = comptime code(diagnostic),
        .message = try std.fmt.allocPrint(allocator, info.message, args),
        .labels = labels,
    };
}

pub const Lexer = enum(u16) {
    unterminated_multiline_comment = 1,
    multiple_dots_in_float = 2,
    number_must_end_with_digit = 3,
    invalid_float_literal = 4,
    invalid_integer_literal = 5,
    missing_binary_digits = 6,
    missing_octal_digits = 7,
    missing_hex_digits = 8,
    scientific_notation_unsupported = 9,
    float_in_non_decimal_base = 10,
    misplaced_underscore = 11,
    unterminated_character_literal = 12,
    unterminated_string_literal = 13,
    eof_in_character_literal = 14,
    eof_in_escape_sequence = 15,
    unknown_escape_sequence = 16,
    integer_literal_too_large = 17,

    pub const prefix = "L";
    pub const color: reportz.ansi.AnsiColor = .{ .basic = .magenta };

    pub fn info(comptime self: Lexer) Info {
        const label = "During scanning of this token.";
        return switch (self) {
            .unterminated_multiline_comment => .{ .message = "Unterminated multiline comment.", .label = label, .err = error.UnterminatedMultilineComment },
            .multiple_dots_in_float => .{ .message = "Floating number has multiple dots.", .label = label, .err = error.InvalidNumberLiteral },
            .number_must_end_with_digit => .{ .message = "Last character in numeric literal must be a digit.", .label = label, .err = error.InvalidNumberLiteral },
            .invalid_float_literal => .{ .message = "Invalid float literal. If you see this please open an issue on GitHub.", .label = label, .err = error.InvalidNumberLiteral },
            .invalid_integer_literal => .{ .message = "Invalid integer literal. If you see this please open an issue on GitHub.", .label = label, .err = error.InvalidNumberLiteral },
            .integer_literal_too_large => .{ .message = "Integer literal is too large: integers have 64 bits.", .label = label, .err = error.InvalidNumberLiteral },
            .missing_binary_digits => .{ .message = "Invalid number literal. Expected binary number after '0b'.", .label = label, .err = error.InvalidNumberLiteral },
            .missing_octal_digits => .{ .message = "Invalid number literal. Expected octal number after '0o'.", .label = label, .err = error.InvalidNumberLiteral },
            .missing_hex_digits => .{ .message = "Invalid number literal. Expected hexadecimal number after '0x'.", .label = label, .err = error.InvalidNumberLiteral },
            .scientific_notation_unsupported => .{ .message = "Floating point numbers in scientific notation are not supported.", .label = label, .err = error.InvalidNumberLiteral },
            .float_in_non_decimal_base => .{ .message = "Floating point numbers are only supported in decimal base.", .label = label, .err = error.InvalidNumberLiteral },
            .misplaced_underscore => .{ .message = "Underscore in numeric literal must be between digits.", .label = label, .err = error.InvalidNumberLiteral },
            .unterminated_character_literal => .{ .message = "Unterminated character literal, expected a closing '.", .label = label, .err = error.UnterminatedCharacterLiteral },
            .unterminated_string_literal => .{ .message = "Unterminated string literal.", .label = label, .err = error.UnterminatedStringLiteral },
            .eof_in_character_literal => .{ .message = "Unexpected end of file in character literal.", .label = label, .err = error.InvalidCharacterLiteral },
            .eof_in_escape_sequence => .{ .message = "Unexpected end of file in escape sequence.", .label = label, .err = error.InvalidEscapeSequence },
            .unknown_escape_sequence => .{ .message = "Unknown escape sequence.", .label = label, .err = error.InvalidEscapeSequence },
        };
    }
};

pub const Parser = enum(u16) {
    invalid_token = 1,
    expected_statement = 2,
    expected_expression_atom = 3,
    empty_parentheses = 4,
    misplaced_pub = 5,
    misplaced_else = 6,
    invalid_closure_parameter = 7,
    unknown_parameter_type = 8,
    block_in_switch_expression = 9,

    pub const prefix = "P";
    pub const color: reportz.ansi.AnsiColor = .{ .basic = .magenta };

    pub fn info(comptime self: Parser) Info {
        return switch (self) {
            .invalid_token => .{ .message = "Expected {s}, found {s}{s}{s}.", .label = "Found this token.", .err = error.InvalidToken },
            .expected_statement => .{ .message = "Expected statement, but found something else.", .label = "Found this instead.", .err = error.ExpectedStatement },
            .expected_expression_atom => .{ .message = "Expected an expression atom.", .label = "Found this instead.", .err = error.ExpectedExpressionAtom },
            .empty_parentheses => .{ .message = "Unexpected empty parentheses.", .label = "Found empty parentheses.", .err = error.UnexpectedToken },
            .unknown_parameter_type => .{ .message = "Unknown type '{s}'. Types are int, float, bool, string, function, array and tuple.", .label = "Unknown type.", .err = error.UnexpectedToken },
            .invalid_closure_parameter => .{ .message = "Closure parameters must be names.", .label = "Not a name.", .err = error.UnexpectedToken },
            .block_in_switch_expression => .{ .message = "A switch used as a value needs an expression in each case, not a block.", .label = "Block here.", .err = error.UnexpectedToken },
            .misplaced_else => .{ .message = "'else' must be the last case of a switch.", .label = "Case after 'else', or a second 'else'.", .err = error.UnexpectedToken },
            .misplaced_pub => .{ .message = "'pub' is only allowed before a top-level fn, struct, enum, const, brr or native declaration.", .label = "Not allowed here.", .err = error.UnexpectedToken },
        };
    }
};

pub const Analysis = enum(u16) {
    unknown_variable = 1,
    import_cycle = 2,
    import_failed = 3,

    pub const prefix = "A";
    pub const color: reportz.ansi.AnsiColor = .{ .basic = .magenta };

    pub fn info(comptime self: Analysis) Info {
        return switch (self) {
            .unknown_variable => .{ .message = "Variable with name '{s}' does not exist here.", .label = "Name referenced here.", .err = error.UnknownVariable },
            .import_cycle => .{ .message = "Import cycle: {s}.", .label = "This import closes the cycle.", .err = error.ImportCycle },
            .import_failed => .{ .message = "Cannot import '{s}': {s}.", .label = "Imported here.", .err = error.ImportFailed },
        };
    }
};

pub const Interpreter = enum(u16) {
    node_not_found = 1,
    identifier_not_found = 2,
    range_bounds_not_integers = 3,
    unsupported_binary_operator = 4,
    unsupported_unary_operator = 5,
    unsupported_node = 6,
    identifier_node_not_found = 7,
    name_not_identifier = 8,
    // 9 and 10 are retired (were duplicates of 2 and 1).
    index_out_of_bounds = 11,
    index_not_integer = 12,
    tuple_index_out_of_bounds = 13,
    unknown_struct_field = 14,
    native_argument_type_mismatch = 15,
    unknown_field_or_method = 16,
    assign_to_immutable = 17,
    break_outside_loop = 18,
    invalid_for_iterable = 19,
    argument_count_mismatch = 20,
    not_callable = 21,
    native_function_load_failed = 22,
    invalid_binary_operands = 23,
    invalid_unary_operand = 24,
    division_by_zero = 25,
    invalid_assignment_target = 26,
    unknown_struct_type = 27,
    not_indexable = 28,
    member_access_on_non_struct = 29,
    argument_type_mismatch = 30,
    string_immutable = 31,
    slice_out_of_bounds = 32,
    missing_native_library = 33,
    unknown_enum_variant = 34,
    import_conflict = 35,
    import_not_loaded = 36,
    unknown_module_member = 37,
    private_module_member = 38,
    already_declared = 39,
    call_depth_exceeded = 40,
    native_argument_unsupported = 41,
    native_invalid_result = 42,
    pop_empty_array = 43,
    unsortable_array = 44,
    missing_struct_fields = 45,
    duplicate_struct_field = 46,
    invalid_map_key = 47,
    duplicate_map_key = 48,
    no_switch_case_matched = 49,
    uncaught_throw = 50,

    pub const prefix = "I";
    pub const color: reportz.ansi.AnsiColor = .{ .basic = .red };

    pub fn info(comptime self: Interpreter) Info {
        return switch (self) {
            .node_not_found => .{ .message = "Node with ID {} does not exist.", .label = "Node ID out of bounds.", .err = error.InvalidNodeId },
            .identifier_not_found => .{ .message = "Identifier '{s}' not found in the current environment.", .label = "Identifier not found.", .err = error.RuntimeError },
            .range_bounds_not_integers => .{ .message = "Range start and end values must be integers, found: {s} and {s}.", .label = "Invalid range start or end value type.", .err = error.InvalidTypeForRange },
            .unsupported_binary_operator => .{ .message = "Unsupported binary operator: {s}.", .label = "Unsupported binary operator.", .err = error.UnsupportedNodeType },
            .unsupported_unary_operator => .{ .message = "Unsupported unary operator: {s}.", .label = "Unsupported unary operator.", .err = error.UnsupportedNodeType },
            .unsupported_node => .{ .message = "Unsupported node type: {s}.", .label = "Unsupported node type.", .err = error.UnsupportedNodeType },
            .identifier_node_not_found => .{ .message = "Identifier with ID {} does not exist.", .label = "Variable name ID out of bounds.", .err = error.InvalidNodeId },
            .name_not_identifier => .{ .message = "Name must be an identifier, found: {s}.", .label = "Invalid name.", .err = error.UnsupportedNodeType },
            .index_out_of_bounds => .{ .message = "Index out of bounds: {d}.", .label = "Index out of bounds.", .err = error.IndexOutOfBounds },
            .index_not_integer => .{ .message = "Index must be an integer, found: {s}.", .label = "Index must be an integer.", .err = error.IndexNotAnInteger },
            .tuple_index_out_of_bounds => .{ .message = "Tuple index out of bounds: {d}.", .label = "Tuple index out of bounds.", .err = error.IndexOutOfBounds },
            .unknown_struct_field => .{ .message = "Field '{s}' does not exist in struct type '{s}'.", .label = "Field does not exist in struct type.", .err = error.RuntimeError },
            .native_argument_type_mismatch => .{ .message = "Native function parameter {d} expects type {s}, but got {s}.", .label = "Argument type mismatch.", .err = error.RuntimeError },
            .unknown_field_or_method => .{ .message = "Field or method '{s}' does not exist in type '{s}'.", .label = "Field or method does not exist.", .err = error.RuntimeError },
            .assign_to_immutable => .{ .message = "Cannot assign to immutable variable '{s}'.", .label = "Variable is immutable.", .err = error.CannotModifyImmutableVariable },
            .break_outside_loop => .{ .message = "'{s}' outside of a loop.", .label = "Not inside a loop.", .err = error.RuntimeError },
            .invalid_for_iterable => .{ .message = "For loop iterable must be an array or a string, found: {s}.", .label = "Invalid iterable type.", .err = error.RuntimeError },
            .argument_count_mismatch => .{ .message = "Function expects {d} arguments, but got {d}.", .label = "Argument count mismatch.", .err = error.RuntimeError },
            .not_callable => .{ .message = "Called value is not a function.", .label = "This is not callable.", .err = error.RuntimeError },
            .native_function_load_failed => .{ .message = "Failed to load native function '{s}' from library '{s}'.", .label = "Failed to load native function.", .err = error.NativeFunctionLoadError },
            .invalid_binary_operands => .{ .message = "Cannot apply '{s}' to {s} and {s}.", .label = "Invalid operand types.", .err = error.InvalidTypeForBinaryOperation },
            .invalid_unary_operand => .{ .message = "Cannot apply '{s}' to {s}.", .label = "Invalid operand type.", .err = error.InvalidTypeForBinaryOperation },
            .division_by_zero => .{ .message = "Division by zero.", .label = "Divisor is zero.", .err = error.DivisionByZero },
            .invalid_assignment_target => .{ .message = "Cannot assign to {s}.", .label = "Not assignable.", .err = error.UnsupportedNodeType },
            .unknown_struct_type => .{ .message = "Struct type '{s}' does not exist.", .label = "Unknown struct type.", .err = error.RuntimeError },
            .not_indexable => .{ .message = "Cannot index a value of type {s}.", .label = "Not indexable.", .err = error.RuntimeError },
            .member_access_on_non_struct => .{ .message = "Cannot access '{s}' on a value of type {s}.", .label = "No such member.", .err = error.RuntimeError },
            .argument_type_mismatch => .{ .message = "Argument {d} must be {s}, but got {s}.", .label = "Wrong argument type.", .err = error.RuntimeError },
            .string_immutable => .{ .message = "Strings can't be changed. Build a new string instead.", .label = "Strings are immutable.", .err = error.RuntimeError },
            .slice_out_of_bounds => .{ .message = "Slice {d}..{d} is out of bounds for length {d}.", .label = "Slice out of bounds.", .err = error.IndexOutOfBounds },
            .missing_native_library => .{ .message = "Native function '{s}' needs a library, e.g. `native \"lib.so\" fn {s}();`.", .label = "No library given.", .err = error.NativeFunctionLoadError },
            .unknown_enum_variant => .{ .message = "Enum '{s}' has no variant '{s}'.", .label = "Unknown variant.", .err = error.RuntimeError },
            .import_conflict => .{ .message = "Cannot import '{s}': a value with that name already exists here.", .label = "Name already defined.", .err = error.RuntimeError },
            .import_not_loaded => .{ .message = "This import was not loaded. Imports must be at the top level of a file.", .label = "Not loaded.", .err = error.RuntimeError },
            .unknown_module_member => .{ .message = "Module '{s}' has no '{s}'.", .label = "Not in this module.", .err = error.RuntimeError },
            .already_declared => .{ .message = "'{s}' is already declared in this scope.", .label = "Declared again here.", .err = error.RuntimeError },
            .native_argument_unsupported => .{ .message = "Cannot pass a value of type {s} to a native function. Native functions take integers, floats, booleans, strings and null.", .label = "Unsupported argument.", .err = error.RuntimeError },
            .pop_empty_array => .{ .message = "Cannot pop from an empty array.", .label = "The array is empty.", .err = error.IndexOutOfBounds },
            .missing_struct_fields => .{ .message = "Missing {s} {s} in struct literal of type '{s}'.", .label = "Every field must be given a value.", .err = error.RuntimeError },
            .duplicate_struct_field => .{ .message = "Field '{s}' is given twice.", .label = "Given again here.", .err = error.RuntimeError },
            .invalid_map_key => .{ .message = "Map keys must be strings, integers, booleans or enum variants, not {s}.", .label = "Invalid key.", .err = error.RuntimeError },
            .uncaught_throw => .{ .message = "Uncaught error: {s}", .label = "Thrown here.", .err = error.RuntimeError },
            .no_switch_case_matched => .{ .message = "No case of the switch matches {s}, and it has no 'else'.", .label = "Switch used as a value.", .err = error.RuntimeError },
            .duplicate_map_key => .{ .message = "Key '{s}' is given twice.", .label = "Given again here.", .err = error.RuntimeError },
            .unsortable_array => .{ .message = "Cannot sort {s} and {s} without a compare function. sort() without one takes only numbers or only strings.", .label = "Pass a compare function: sort((a, b) -> { ... }).", .err = error.RuntimeError },
            .native_invalid_result => .{ .message = "Native function '{s}' returned a value with an unknown tag ({d}).", .label = "Called here.", .err = error.RuntimeError },
            .call_depth_exceeded => .{ .message = "Maximum call depth ({d}) exceeded. Is there a recursion without an end?", .label = "Called here.", .err = error.RuntimeError },
            .private_module_member => .{ .message = "'{s}' in module '{s}' is not public. Mark it `pub` to import it.", .label = "Not public.", .err = error.RuntimeError },
        };
    }
};

test "Diagnostic codes" {
    try std.testing.expectEqualStrings("I011", code(Interpreter.index_out_of_bounds));
    try std.testing.expectEqualStrings("L009", code(Lexer.scientific_notation_unsupported));
    try std.testing.expectEqualStrings("P001", code(Parser.invalid_token));
    try std.testing.expectEqualStrings("A001", code(Analysis.unknown_variable));
}
