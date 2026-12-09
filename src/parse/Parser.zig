const std = @import("std");

const reportz = @import("reportz");

const common = @import("../common.zig");
const diagnostics = @import("../diagnostics.zig");
const Lexer = @import("../Lexer.zig");
const Token = Lexer.Token;
const TokenType = Lexer.TokenType;
const ast = @import("ast.zig");

allocator: std.mem.Allocator,
tree: ast.Tree,

// Parser references lexer, because it does not allocate,
// so we parse tokens one by one.
lexer: *Lexer,

// Diagnostics for logging errors.
// These are untouched until the error occurs.
diagnostic_arena: std.heap.ArenaAllocator,
diagnostic_log: std.ArrayList(reportz.reports.Diagnostic),

// ---< Internal fields begin >---
cached_token: ?Token = null,
last_token: ?Token = null,
span_stack: std.ArrayList(usize),
// ---< Internal fields end >---

const Self = @This();
const LOG = std.log.scoped(.parser);

pub const Error = error{
    UnexpectedToken,
    ExpectedStatement,
    NodeNotFound,
    ExpectedExpressionAtom,
    ExpectedComma,
} || Lexer.Error || std.mem.Allocator.Error;

pub fn init(alloc: std.mem.Allocator, lexer: *Lexer) Self {
    return Self{
        .allocator = alloc,
        .tree = tree: {
            var tree: ast.Tree = .init(alloc);
            tree.source_id = lexer.source_id;
            break :tree tree;
        },
        .lexer = lexer,
        .diagnostic_arena = .init(alloc),
        .diagnostic_log = .init(alloc),

        .span_stack = .init(alloc),
    };
}

pub fn deinit(self: *Self, deinit_tree: bool) void {
    if (deinit_tree) // We may want to keep the tree for further passes or interpreter.
        self.tree.deinit();
    self.diagnostic_log.deinit();
    self.diagnostic_arena.deinit();
    self.span_stack.deinit();
}

// ---< Helper and utility functions begin >---

// Reports a diagnostic from `src/diagnostics.zig` at `span`, formatting its message with `args`.
// This should be called in place of `error.*` whenever returning any errors.
fn report(self: *Self, comptime diagnostic: diagnostics.Parser, span: common.Span, args: anytype) Self.Error {
    // This tells the compiler this function is unlikely to be called.
    @branchHint(.cold);

    const built = try diagnostics.build(diagnostic, args, self.diagnostic_arena.allocator(), self.lexer.source_id, span);
    try self.diagnostic_log.append(built);
    return @errorCast(comptime diagnostic.info().err);
}

// Peek at the next token without advancing.
fn peek(self: *Self) !Token {
    if (self.cached_token) |cached|
        return cached;
    self.cached_token = self.lexer.next(self.tree.allocator()) catch |err| {
        // Lexer errors are reported together with parser errors.
        if (self.lexer.diagnostic) |diagnostic| try self.diagnostic_log.append(diagnostic);
        return err;
    };
    return self.cached_token.?; // We may do `.?` because we set it above.
}

// Advance one token forward and return current token.
fn advance(self: *Self) !Token {
    const current_token = try self.peek();
    self.last_token = current_token;
    self.cached_token = null;
    return current_token;
}

// Advance parser by one token and expect token to be of given type.
// If token type does not match, this function will return an error.
// If token type matches, this function will return the token.
// Types of native function parameters, e.g. `native "lib.so" fn f(a: int);`.
const parameter_types = std.StaticStringMap(ast.Type).initComptime(.{
    .{ "int", .Int },
    .{ "float", .Float },
    .{ "bool", .Bool },
    .{ "string", .String },
    .{ "function", .Function },
    .{ "array", .Array },
    .{ "tuple", .Tuple },
});

fn expect(self: *Self, expected_type: TokenType) Self.Error!Token {
    if ((try self.peek()).type == expected_type)
        return try self.advance()
    else {
        @branchHint(.unlikely);
        const invalid_token = try self.advance();
        // The found token is shown as written, or as "end of file".
        const at_end = invalid_token.type == .EOF;
        const quote = if (at_end) "" else "'";
        const found = if (at_end) "end of file" else invalid_token.lexeme;
        return self.report(.invalid_token, .{ .start = invalid_token.span.start, .end = invalid_token.span.end }, .{ expected_type.describe(), quote, found, quote });
    }
}

// Works similarly to `expect` method, but instead of panicking
// if the token does not match it just returns null.
fn maybe(self: *Self, maybe_type: TokenType) Self.Error!?Token {
    return if ((try self.peek()).type == maybe_type)
        try self.advance()
    else
        null;
}

// Push new span beginning to the stack.
// Due to implementation details this function should be called
// **AFTER** parsing first element in a span.
fn pushSpan(self: *Self) std.mem.Allocator.Error!void {
    try self.span_stack.append(self.last_token.?.span.start);
}

// Push new span beginning to the stack.
// Opposed to `pushSpan` method, this one uses next token
// instead of last token.
fn pushSpanOnNextToken(self: *Self) Self.Error!void {
    const next_token = try self.peek();
    try self.span_stack.append(next_token.span.start);
}

// Get current span from the stack.
// This function assumes that stack is not empty.
fn popSpan(self: *Self) common.Span {
    const span_start = self.span_stack.pop().?;
    return .{ .start = span_start, .end = self.spanEnd(span_start) };
}

// End of the current span: the end of the last consumed token.
// Before any token is consumed (an empty or comment-only file), the span is empty.
fn spanEnd(self: *const Self, span_start: usize) usize {
    return if (self.last_token) |token| token.span.end else span_start;
}

// Get current span from the stack without popping it.
fn peekSpan(self: *Self) common.Span {
    const span_start = self.span_stack.getLast();
    return .{ .start = span_start, .end = self.spanEnd(span_start) };
}

fn expectIdentifier(self: *Self) !usize {
    const ident = try self.expect(.IDENTIFIER);
    return self.tree.addNode(.{
        .span = ident.span,
        .kind = .{ .identifier = ident.lexeme },
    });
}

// ---< Helper and utility functions end >---

// Parse whole source returning main "module" node.
pub fn parseWholeSource(self: *Self) !usize {
    var module_statements = std.ArrayList(usize).init(self.tree.allocator());
    errdefer module_statements.deinit(); // This function may fail early.
    var public = std.ArrayList(usize).init(self.tree.allocator());
    errdefer public.deinit();

    try self.pushSpanOnNextToken();
    defer _ = self.popSpan(); // We do not need to keep this span on stack after error.

    while ((try self.peek()).type != .EOF) {
        // `pub` is only valid here, before a top-level definition.
        const pub_token = try self.maybe(.KW_PUB);
        const stmt = try self.parseAnyStatement();
        try module_statements.append(stmt);

        if (pub_token) |token| switch (self.tree.getNodeUnsafe(stmt).kind) {
            .variable, .constant, .function_def, .struct_decl, .enum_decl, .native_function_decl => try public.append(stmt),
            else => return self.report(.misplaced_pub, token.span, .{}),
        };
    }

    const body = try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .code_block = try module_statements.toOwnedSlice() },
    });
    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .module = .{ .body = body, .public = try public.toOwnedSlice() } },
    });
}

// Parse any statement and return its ID.
// This function fails if no statement is possible to parse,
// so ensure there is no EOF before calling this.
pub fn parseAnyStatement(self: *Self) Self.Error!usize {
    try self.pushSpanOnNextToken();
    defer _ = self.popSpan(); // We need span only in case of an error.

    // `pub` before a top-level definition is handled by `parseWholeSource`.
    const next = try self.peek();
    if (next.type == .KW_PUB) return self.report(.misplaced_pub, next.span, .{});

    if (try self.parseMaybeImportStatement()) |stmt| return stmt;
    if (try self.parseMaybeFunctionDefStatement()) |stmt| return stmt;
    if (try self.parseMaybeNativeFunctionDeclStatement()) |stmt| return stmt;
    if (try self.parseMaybeVariableDeclaration()) |stmt| return stmt;
    if (try self.parseMaybeConstantDeclaration()) |stmt| return stmt;
    if (try self.parseMaybeLoop()) |stmt| return stmt;
    if (try self.parseMaybeWhileLoop()) |stmt| return stmt;
    if (try self.parseMaybeDoWhileLoop()) |stmt| return stmt;
    if (try self.parseMaybeSwitchStatement()) |stmt| return stmt;
    if (try self.parseMaybeForLoop()) |stmt| return stmt;
    if (try self.parseMaybeConditionalStatement()) |stmt| return stmt;
    if (try self.parseMaybeStructDeclStatement()) |stmt| return stmt;
    if (try self.parseMaybeEnumDeclStatement()) |stmt| return stmt;
    if (try self.parseMaybeReturnStatement()) |stmt| return stmt;
    if (try self.parseMaybeBreakStatement()) |stmt| return stmt;
    if (try self.parseMaybeTryCatch()) |stmt| return stmt;
    if (try self.parseMaybeThrowStatement()) |stmt| return stmt;
    if (try self.parseMaybeContinueStatement()) |stmt| return stmt;
    // Temporary...
    if (try self.parseMaybeExpressionStatement()) |stmt| return stmt;

    // If nothing has returned up to this point, we assume that there
    // is no statement where it should be and panic.
    return self.report(.expected_statement, self.peekSpan(), .{});
}

pub fn parseMaybeExpressionStatement(self: *Self) !?usize {
    // Temporary implementation.
    try self.pushSpanOnNextToken();
    defer _ = self.popSpan();
    const expr_id = try self.parseExpression();
    _ = try self.expect(.SEMICOLON);

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .expr_stmt = expr_id },
    });
}

//parse variable declaration statement and return its ID if parsed.
// For more information please reference `ast.zig -> Variable` struct.
pub fn parseMaybeVariableDeclaration(self: *Self) !?usize {
    if (try self.maybe(.KW_VARIABLE) == null) return null;
    try self.pushSpan();
    defer _ = self.popSpan();
    const var_name = try self.expectIdentifier();
    _ = try self.expect(.ASSIGN);

    const expression = try self.parseExpression();
    _ = try self.expect(.SEMICOLON);
    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .variable = .{
            .name = var_name,
            .expression = expression,
        } },
    });
}

// parse constant declaration statement and return its ID if parsed.
// For more information please reference `ast.zig -> Const` struct.
pub fn parseMaybeConstantDeclaration(self: *Self) !?usize {
    if (try self.maybe(.KW_CONST) == null) return null;
    try self.pushSpan();
    defer _ = self.popSpan();
    const const_name = try self.expectIdentifier();
    _ = try self.expect(.ASSIGN);

    const expression = try self.parseExpression();
    _ = try self.expect(.SEMICOLON);
    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .constant = .{
            .name = const_name,
            .expression = expression,
        } },
    });
}

//parse struct declaration statement and return its ID if parsed
// For more information please reference `ast.zig -> StructDecl` struct.
pub fn parseMaybeStructDeclStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_STRUCT) == null) return null; // This may not be a struct statement.
    try self.pushSpan();
    defer _ = self.popSpan();

    const struct_name = try self.expectIdentifier();

    _ = try self.expect(.LEFT_CURLY);
    var fields = std.ArrayList(usize).init(self.tree.allocator());
    errdefer fields.deinit(); // This may return error early.
    var decls = std.ArrayList(usize).init(self.tree.allocator());
    errdefer decls.deinit(); // This may return error early.

    while (try self.maybe(.RIGHT_CURLY) == null) {
        // This might be a declaration.
        if (try self.parseMaybeFunctionDefStatement()) |fn_def_stmt| {
            try decls.append(fn_def_stmt);
            continue;
        }

        // If not, then we assume this is a field
        const field_name = try self.expectIdentifier();
        try fields.append(field_name);

        // Or potentially exit.
        if (try self.maybe(.COMMA) == null) {
            _ = try self.expect(.RIGHT_CURLY);
            break;
        }
    }

    // Structures may be followed by semicolon.
    _ = try self.maybe(.SEMICOLON);

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .struct_decl = .{
            .name = struct_name,
            .fields = try fields.toOwnedSlice(),
            .decls = try decls.toOwnedSlice(),
        } },
    });
}

//parse enum declaration statement and return its ID if parsed
// For more information please reference `ast.zig -> EnumDecl` struct.
pub fn parseMaybeEnumDeclStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_ENUM) == null) return null; // This may not be an enumeration statement.
    try self.pushSpan();
    defer _ = self.popSpan();

    const struct_name = try self.expectIdentifier();

    _ = try self.expect(.LEFT_CURLY);
    var variants = std.ArrayList(usize).init(self.tree.allocator());
    errdefer variants.deinit(); // This may return error early.
    var decls = std.ArrayList(usize).init(self.tree.allocator());
    errdefer decls.deinit(); // This may return error early.

    while (try self.maybe(.RIGHT_CURLY) == null) {
        // This might be a declaration.
        if (try self.parseMaybeFunctionDefStatement()) |fn_def_stmt| {
            try decls.append(fn_def_stmt);
            continue;
        }

        // If not, then we assume this is a field
        const variant_name = try self.expectIdentifier();
        try variants.append(variant_name);

        // Or potentially exit.
        if (try self.maybe(.COMMA) == null) {
            _ = try self.expect(.RIGHT_CURLY);
            break;
        }
    }

    // Enums may be followed by semicolon.
    _ = try self.maybe(.SEMICOLON);

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .enum_decl = .{
            .name = struct_name,
            .variants = try variants.toOwnedSlice(),
            .decls = try decls.toOwnedSlice(),
        } },
    });
}

// Parse import statement and return its ID if parsed.
// For more information please reference `ast.zig -> Import` struct.
pub fn parseMaybeImportStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_IMPORT) == null) return null; // This may not be an import statement.
    try self.pushSpan();
    defer _ = self.popSpan();
    const source_path = try self.expect(.STRING_LITERAL);
    const source_path_node = try self.tree.addNode(.{
        .span = source_path.span,
        .kind = .{ .string_literal = source_path.literal.string },
    });
    if (try self.maybe(.KW_AS) != null) {
        const import_rename_node = try self.expectIdentifier();
        _ = try self.expect(.SEMICOLON);
        return try self.tree.addNode(.{
            .span = self.peekSpan(),
            .kind = .{ .import = .{
                .source = source_path_node,
                .opt_rename = import_rename_node,
            } },
        });
    } else {
        _ = try self.expect(.SEMICOLON);
        return try self.tree.addNode(.{
            .span = self.peekSpan(),
            .kind = .{ .import = .{
                .source = source_path_node,
            } },
        });
    }
}

// Parse function definition statement and return its ID if parsed.
// For more information please reference `ast.zig -> FunctionDef` struct.
pub fn parseMaybeFunctionDefStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_FUNCTION) == null) return null; // This may not be a fn statement.
    try self.pushSpan();
    defer _ = self.popSpan();
    const fn_name = try self.expectIdentifier();
    _ = try self.expect(.LEFT_PAREN);

    var fn_parameters = std.ArrayList(usize).init(self.tree.allocator());
    errdefer fn_parameters.deinit(); // This may fail early.

    while (try self.maybe(.RIGHT_PAREN) == null) {
        // This may be moved to a separate function,
        // but I do not see any other place parameters are used.
        const param_name = try self.expectIdentifier();
        try self.pushSpan();
        defer _ = self.popSpan();

        const param = try self.tree.addNode(.{
            .span = self.peekSpan(),
            .kind = .{ .parameter = .{
                .name = param_name,
            } },
        });

        try fn_parameters.append(param);

        if (try self.maybe(.COMMA) == null) {
            _ = try self.expect(.RIGHT_PAREN); // If we break we need to check this.
            break;
        }
    }

    const body = try self.parseCodeBlock();

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .function_def = .{
            .name = fn_name,
            .parameters = try fn_parameters.toOwnedSlice(),
            .body = body,
        } },
    });
}

// Parse native function declaration statement and return its ID if parsed.
// For more information please reference `ast.zig -> NativeFunctionDecl` struct.
pub fn parseMaybeNativeFunctionDeclStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_NATIVE) == null) return null; // This may not be a native decl.
    try self.pushSpan();
    defer _ = self.popSpan();

    // ABI part of native function declaration is optional.
    const abi_maybe = try self.maybe(.STRING_LITERAL);
    const abi_node = if (abi_maybe) |abi| try self.tree.addNode(.{
        .span = abi.span,
        .kind = .{ .string_literal = abi.literal.string },
    }) else null;

    _ = try self.expect(.KW_FUNCTION);

    // This is very similar to the code in parseMaybeFunctionDefStatement.
    const fn_name = try self.expectIdentifier();
    _ = try self.expect(.LEFT_PAREN);

    var fn_parameters = std.ArrayList(usize).init(self.tree.allocator());
    errdefer fn_parameters.deinit(); // This may fail early.

    while (try self.maybe(.RIGHT_PAREN) == null) {
        const param_name = try self.expectIdentifier();
        try self.pushSpan();
        defer _ = self.popSpan();

        // Types are optional. Assumed to be `unknown` if not provided.
        var type_value: ast.Type = .Unknown;
        if (try self.maybe(.COLON) != null) {
            // Type names aren't keywords, so `int` and `float` can also be functions.
            const type_name = try self.expect(.IDENTIFIER);
            type_value = parameter_types.get(type_name.lexeme) orelse
                return self.report(.unknown_parameter_type, type_name.span, .{type_name.lexeme});
        }

        const param = try self.tree.addNode(.{
            .span = self.peekSpan(),
            .kind = .{ .native_parameter = .{
                .name = param_name,
                .type = type_value,
            } },
        });

        try fn_parameters.append(param);

        if (try self.maybe(.COMMA) == null) {
            _ = try self.expect(.RIGHT_PAREN); // If we break we need to check this.
            break;
        }
    }
    _ = try self.expect(.SEMICOLON);

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .native_function_decl = .{
            .abi = abi_node,
            .name = fn_name,
            .parameters = try fn_parameters.toOwnedSlice(),
        } },
    });
}

pub fn parseMaybeReturnStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_RETURN) == null) return null; // This may not be a return statement.
    try self.pushSpan();
    defer _ = self.popSpan();

    var expression: ?usize = null;

    if (try self.maybe(.SEMICOLON) == null) {
        // If we do not have semicolon, we expect an expression.
        expression = try self.parseExpression();
        _ = try self.expect(.SEMICOLON);
    }

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .return_stmt = .{
            .value = expression,
        } },
    });
}

// Parse maybe loop statement and return its ID if parsed.
pub fn parseMaybeLoop(self: *Self) !?usize {
    if (try self.maybe(.KW_LOOP) == null) return null; // This may not be a loop statement.
    try self.pushSpan();
    defer _ = self.popSpan();

    const body = try self.parseCodeBlock();

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .loop = .{
            .body = body,
        } },
    });
}

// Parse maybe while loop statement and return its ID if parsed.
pub fn parseMaybeWhileLoop(self: *Self) !?usize {
    if (try self.maybe(.KW_WHILE) == null) return null; // This may not be a while loop statement.
    try self.pushSpan();
    defer _ = self.popSpan();

    _ = try self.expect(.LEFT_PAREN);
    const condition = try self.parseExpression();
    _ = try self.expect(.RIGHT_PAREN);

    const body = try self.parseCodeBlock();

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .while_loop = .{
            .condition = condition,
            .body = body,
        } },
    });
}

// `do { ... } while (condition);`
pub fn parseMaybeDoWhileLoop(self: *Self) !?usize {
    if (try self.maybe(.KW_DO) == null) return null; // This may not be a do-while loop statement.
    try self.pushSpan();
    defer _ = self.popSpan();

    const body = try self.parseCodeBlock();

    _ = try self.expect(.KW_WHILE);
    _ = try self.expect(.LEFT_PAREN);
    const condition = try self.parseExpression();
    _ = try self.expect(.RIGHT_PAREN);
    _ = try self.expect(.SEMICOLON);

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .while_loop = .{
            .condition = condition,
            .body = body,
            .do_while = true,
        } },
    });
}

// `switch (subject) { 1, 2 => expression, Color.RED => { ... }, else => ... }`
pub fn parseMaybeSwitchStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_SWITCH) == null) return null; // This may not be a switch statement.
    return try self.parseSwitch(false);
}

// The rest of a switch, after the `switch` keyword. In a switch expression every case body
// is an expression, which gives the switch its value.
pub fn parseSwitch(self: *Self, is_expression: bool) Self.Error!usize {
    try self.pushSpan();
    defer _ = self.popSpan();

    _ = try self.expect(.LEFT_PAREN);
    const subject = try self.parseExpression();
    _ = try self.expect(.RIGHT_PAREN);
    _ = try self.expect(.LEFT_CURLY);

    var cases = std.ArrayList(usize).init(self.tree.allocator());
    var has_else = false;
    while (try self.maybe(.RIGHT_CURLY) == null) {
        try self.pushSpanOnNextToken();
        defer _ = self.popSpan();

        var values = std.ArrayList(usize).init(self.tree.allocator());
        if (has_else) return self.report(.misplaced_else, self.peekSpan(), .{});
        if (try self.maybe(.KW_ELSE) != null) {
            has_else = true;
        } else while (true) {
            try values.append(try self.parseExpression());
            if (try self.maybe(.COMMA) == null) break;
        }
        _ = try self.expect(.FAT_ARROW);

        const is_block = (try self.peek()).type == .LEFT_CURLY;
        if (is_block and is_expression) return self.report(.block_in_switch_expression, (try self.peek()).span, .{});
        const body = if (is_block) try self.parseCodeBlock() else try self.parseExpression();
        try cases.append(try self.tree.addNode(.{
            .span = self.peekSpan(),
            .kind = .{ .switch_case = .{ .values = try values.toOwnedSlice(), .body = body } },
        }));

        // Cases are separated by commas; after a block the comma is optional.
        if (try self.maybe(.COMMA) == null and !is_block and (try self.peek()).type != .RIGHT_CURLY)
            _ = try self.expect(.COMMA);
    }

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .switch_statement = .{ .subject = subject, .cases = try cases.toOwnedSlice(), .is_expression = is_expression } },
    });
}

pub fn parseMaybeForLoop(self: *Self) !?usize {
    if (try self.maybe(.KW_FOR) == null) return null; // This may not be a for loop statement.
    try self.pushSpan();
    defer _ = self.popSpan();

    _ = try self.expect(.LEFT_PAREN);
    const binding = try self.expectIdentifier();
    _ = try self.expect(.KW_IN);
    const iterable = try self.parseExpression();
    _ = try self.expect(.RIGHT_PAREN);

    const body = try self.parseCodeBlock();

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .for_loop = .{
            .binding = binding,
            .iterable = iterable,
            .body = body,
        } },
    });
}

// Parse maybe break statement and return its ID if parsed.
pub fn parseMaybeBreakStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_BREAK) == null) return null; // This may not be a break statement.
    try self.pushSpan();
    defer _ = self.popSpan();

    _ = try self.expect(.SEMICOLON);
    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .break_stmt = {} },
    });
}

// `try { ... } catch (e) { ... }` or `try { ... } catch { ... }`.
pub fn parseMaybeTryCatch(self: *Self) !?usize {
    if (try self.maybe(.KW_TRY) == null) return null;
    try self.pushSpan();
    defer _ = self.popSpan();

    const body = try self.parseCodeBlock();
    _ = try self.expect(.KW_CATCH);
    var binding: ?usize = null;
    if (try self.maybe(.LEFT_PAREN) != null) {
        binding = try self.expectIdentifier();
        _ = try self.expect(.RIGHT_PAREN);
    }
    const handler = try self.parseCodeBlock();
    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .try_catch = .{ .body = body, .binding = binding, .handler = handler } },
    });
}

// `throw value;`
pub fn parseMaybeThrowStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_THROW) == null) return null;
    try self.pushSpan();
    defer _ = self.popSpan();

    const value = try self.parseExpression();
    _ = try self.expect(.SEMICOLON);
    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .throw_stmt = value },
    });
}

// Parse maybe continue statement and return its ID if parsed.
pub fn parseMaybeContinueStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_CONTINUE) == null) return null; // This may not be a continue statement.
    try self.pushSpan();
    defer _ = self.popSpan();

    _ = try self.expect(.SEMICOLON);
    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .continue_stmt = {} },
    });
}

// Parse conditional statement and return its ID if parsed.
// For more information please reference `ast.zig -> Conditional` struct.
pub fn parseMaybeConditionalStatement(self: *Self) !?usize {
    if (try self.maybe(.KW_IF) == null) return null; // This may not be a conditional statement.
    return try self.parseConditional(); // This is a recursive function, so it will handle the whole conditional tree.
}

fn parseConditional(self: *Self) !usize {
    try self.pushSpan();
    defer _ = self.popSpan();

    // Check if the next token is `if` keyword (in case of else if to get correct span).
    if ((try self.peek()).type == .KW_IF) {
        _ = try self.expect(.KW_IF);
    }

    _ = try self.expect(.LEFT_PAREN);
    const condition = try self.parseExpression();
    _ = try self.expect(.RIGHT_PAREN);

    const body = try self.parseCodeBlock();

    var else_conditional: ?usize = null;

    if (try self.maybe(.KW_ELSE) != null) {
        if ((try self.peek()).type == .KW_IF) {
            else_conditional = try self.parseConditional(); // This is a recursive call, so it will handle the whole else-if chain.
        } else {
            try self.pushSpan();
            const else_body = try self.parseCodeBlock();

            else_conditional = try self.tree.addNode(.{
                .span = self.peekSpan(),
                .kind = .{
                    .conditional = .{
                        .condition = null, // No condition for else block.
                        .body = else_body,
                        .else_conditional = null,
                    },
                },
            });

            _ = self.popSpan();
        }
    }

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{
            .conditional = .{
                .condition = condition,
                .body = body,
                .else_conditional = else_conditional,
            },
        },
    });
}

// Parse block of code.
// This is basically a statement list inside of `{}` parentheses.
// This function assumes that caller has checked for `{` character already.
pub fn parseCodeBlock(self: *Self) !usize {
    _ = try self.expect(.LEFT_CURLY);
    try self.pushSpan();
    defer _ = self.popSpan();
    var block_contents = std.ArrayList(usize).init(self.tree.allocator());
    errdefer block_contents.deinit();
    while (try self.maybe(.RIGHT_CURLY) == null) {
        const stmt = try self.parseAnyStatement();
        try block_contents.append(stmt);
    }
    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .code_block = try block_contents.toOwnedSlice() },
    });
}

pub fn parseExpression(self: *Self) !usize {
    return try self.parseBinaryExpression(0); // 0 precedence means we can parse any expression.
}

// Parse expression and return its ID if parsed.
pub fn parseBinaryExpression(self: *Self, precedence: u8) !usize {
    var left = try self.parseAtom();

    while (true) {
        const next = try self.peek();
        const nextPrecedence = getPrecedence(next);

        if (nextPrecedence <= precedence) {
            // If next precedence is less than or equal to current precedence,
            // we stop parsing expressions.
            break;
        }

        _ = try self.expect(next.type);

        // Parse the right-hand side of the expression if assignment.
        const right = try parseBinaryExpression(self, if (nextPrecedence == 1) nextPrecedence - 1 else nextPrecedence);

        const left_node = self.tree.getNode(left).?;
        const right_node = self.tree.getNode(right).?;

        left = try self.tree.addNode(.{
            .span = .{
                .start = left_node.span.start,
                .end = right_node.span.end,
            },
            .kind = switch (nextPrecedence) {
                // Assignments:
                1 => blk: {
                    var assign_op: ?ast.Operator = null;

                    switch (next.type) {
                        .ASSIGN => break :blk .{
                            .assignment = .{
                                .target = left,
                                .value = right,
                            },
                        },
                        .ADD_ASSIGN => assign_op = .ADD,
                        .SUB_ASSIGN => assign_op = .SUBTRACT,
                        .MUL_ASSIGN => assign_op = .MULTIPLY,
                        .DIV_ASSIGN => assign_op = .DIVIDE,
                        .MOD_ASSIGN => assign_op = .MODULO,
                        .BITWISE_AND_ASSIGN => assign_op = .BITWISE_AND,
                        .BITWISE_OR_ASSIGN => assign_op = .BITWISE_OR,
                        .BITWISE_XOR_ASSIGN => assign_op = .BITWISE_XOR,
                        else => return error.UnexpectedToken,
                    }

                    const binary_expr_node = try self.tree.addNode(.{
                        .span = .{
                            .start = left_node.span.start,
                            .end = right_node.span.end,
                        },
                        .kind = .{
                            .binary_operator = .{
                                .left = left,
                                .operator = assign_op.?,
                                .right = right,
                            },
                        },
                    });

                    break :blk .{
                        .assignment = .{
                            .target = left,
                            .value = binary_expr_node,
                        },
                    };
                },
                else => .{
                    .binary_operator = .{
                        .left = left,
                        .operator = switch (next.type) {
                            .RANGE => .RANGE,
                            .MULTIPLY => .MULTIPLY,
                            .DIVIDE => .DIVIDE,
                            .MODULO => .MODULO,
                            .ADD => .ADD,
                            .SUBTRACT => .SUBTRACT,
                            .BITSHIFT_RIGHT => .BITSHIFT_RIGHT,
                            .BITSHIFT_LEFT => .BITSHIFT_LEFT,
                            .LESS_THAN => .LESS_THAN,
                            .LESS_EQUAL => .LESS_EQUAL,
                            .GREATER_THAN => .GREATER_THAN,
                            .GREATER_EQUAL => .GREATER_EQUAL,
                            .EQ_EQ => .EQ_EQ,
                            .NOT_EQ => .NOT_EQ,
                            .BITWISE_AND => .BITWISE_AND,
                            .BITWISE_XOR => .BITWISE_XOR,
                            .BITWISE_OR => .BITWISE_OR,
                            .LOGICAL_AND => .LOGICAL_AND,
                            .LOGICAL_OR => .LOGICAL_OR,
                            else => unreachable,
                        },
                        .right = right,
                    },
                },
            },
        });
    }

    return left;
}

pub fn parseAtom(self: *Self) !usize {
    const token = try self.advance();

    return switch (token.type) {
        .INTEGER_LITERAL => try self.tree.addNode(.{
            .span = token.span,
            .kind = .{ .integer_literal = token.literal.integer },
        }),
        .FLOAT_LITERAL => try self.tree.addNode(.{
            .span = token.span,
            .kind = .{ .float_literal = token.literal.float },
        }),
        .STRING_LITERAL => {
            try self.pushSpan();
            defer _ = self.popSpan();

            const string = try self.tree.addNode(.{
                .span = token.span,
                .kind = .{ .string_literal = token.literal.string },
            });

            // String methods and indexing on a literal, e.g. `"a,b".split(",")`.
            const next = try self.peek();
            if (next.type == .DOT or next.type == .LEFT_SQUARE) return try self.parsePostfix(string);
            return string;
        },
        .KW_NULL => try self.tree.addNode(.{
            .span = token.span,
            .kind = .null_literal,
        }),
        .KW_TRUE, .KW_FALSE => try self.tree.addNode(.{
            .span = token.span,
            .kind = .{ .boolean_literal = token.type == .KW_TRUE },
        }),
        .BANG, .BITWISE_NOT, .SUBTRACT => try self.parseUnaryOperator(token),
        .LEFT_PAREN => try self.parseParenthesizedExpr(),
        .LEFT_SQUARE, .HASH => {
            const literal = if (token.type == .LEFT_SQUARE) try self.parseArrayLiteral() else literal: {
                try self.pushSpan();
                defer _ = self.popSpan();
                // `#[...]` is a map, `#{...}` an anonymous struct.
                if (try self.maybe(.LEFT_SQUARE) != null) break :literal try self.parseMapLiteralBody();
                break :literal try self.parseStructLiteralBody(null);
            };

            // Member access and indexing on a literal, e.g. `[1, 2].len` or `#{ a: 1 }.a`.
            const next = try self.peek();
            if (next.type == .DOT or next.type == .LEFT_SQUARE) return try self.parsePostfix(literal);
            return literal;
        },
        .IDENTIFIER => {
            try self.pushSpan();
            defer _ = self.popSpan();

            const ident = try self.tree.addNode(.{
                .span = token.span,
                .kind = .{ .identifier = token.lexeme },
            });
            const variable = try self.tree.addNode(.{
                .span = token.span,
                .kind = .{ .variable_ref = ident },
            });

            const next = try self.peek();
            if (next.type == .INCREMENT or next.type == .DECREMENT or next.type == .DOT or next.type == .LEFT_PAREN or next.type == .LEFT_SQUARE or next.type == .LEFT_CURLY) {
                // This is a function call or member access (or just incrementation/decrementation).
                // We will handle it in a separate function.
                return try self.parsePostfix(variable);
            }

            return variable;
        },
        .KW_IF => {
            return try self.parseInlineConditional();
        },
        .KW_SWITCH => return try self.parseSwitch(true),
        else => return self.report(.expected_expression_atom, token.span, .{}),
    };
}

pub fn parseUnaryOperator(self: *Self, operator_token: Token) Self.Error!usize {
    try self.pushSpan();
    defer _ = self.popSpan();
    const operand = try self.parseAtom();
    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{
            .unary_operator = .{
                .operator = switch (operator_token.type) {
                    .BANG => .NOT,
                    .BITWISE_NOT => .BITWISE_NOT,
                    .SUBTRACT => .SUBTRACT, // Unary minus
                    else => unreachable,
                },
                .operand = operand,
            },
        },
    });
}

pub fn parsePostfix(self: *Self, operand: usize) Self.Error!usize {
    // Postfix expressions start where their operand starts, e.g. at `[` for `[1, 2].len`.
    try self.span_stack.append(self.tree.getNodeUnsafe(operand).span.start);
    defer _ = self.popSpan();

    var expr = operand;

    while (true) {
        const next = try self.peek();

        switch (next.type) {
            .INCREMENT, .DECREMENT => {
                _ = try self.expect(next.type);
                expr = try self.tree.addNode(.{ .span = self.peekSpan(), .kind = .{
                    .unary_operator = .{
                        .operator = switch (next.type) {
                            .INCREMENT => .INCREMENT,
                            .DECREMENT => .DECREMENT,
                            else => unreachable,
                        },
                        .operand = expr,
                    },
                } });
                break;
            },
            .DOT => {
                _ = try self.expect(.DOT);

                // In case of tuple access, we can have a not standard accessor - number not an identifier.
                const member = switch ((try self.peek()).type) {
                    .INTEGER_LITERAL => blk: {
                        const integer_token = try self.expect(.INTEGER_LITERAL);
                        break :blk try self.tree.addNode(.{
                            .span = integer_token.span,
                            .kind = .{ .integer_literal = integer_token.literal.integer },
                        });
                    },
                    else => try self.expectIdentifier(),
                };

                expr = try self.tree.addNode(.{
                    .span = self.peekSpan(),
                    .kind = .{
                        .member_access = .{
                            .target = expr,
                            .member = member,
                        },
                    },
                });
            },
            .LEFT_PAREN => {
                _ = try self.expect(.LEFT_PAREN);
                var args = std.ArrayList(usize).init(self.tree.allocator());
                errdefer args.deinit(); // This may fail early.

                while (try self.maybe(.RIGHT_PAREN) == null) {
                    const arg = try self.parseExpression();
                    try args.append(arg);
                    if (try self.maybe(.COMMA) == null) {
                        _ = try self.expect(.RIGHT_PAREN); // If we break we need to check this.
                        break;
                    }
                }

                expr = try self.tree.addNode(.{
                    .span = self.peekSpan(),
                    .kind = .{ .function_call = .{
                        .target = expr,
                        .arguments = try args.toOwnedSlice(),
                    } },
                });
            },
            .LEFT_SQUARE => {
                _ = try self.expect(.LEFT_SQUARE);
                const index = try self.parseExpression();
                _ = try self.expect(.RIGHT_SQUARE);
                expr = try self.tree.addNode(.{
                    .span = self.peekSpan(),
                    .kind = .{ .indexed_access = .{
                        .target = expr,
                        .index = index,
                    } },
                });
            },
            .LEFT_CURLY => expr = try self.parseStructLiteralBody(expr),
            else => break,
        }
    }

    return expr;
}

// Parse structure literal body.
// This assumes that span is pushed and popped by the caller.
pub fn parseStructLiteralBody(self: *Self, target: ?usize) Self.Error!usize {
    _ = try self.expect(.LEFT_CURLY);

    var fields = std.ArrayList(usize).init(self.tree.allocator());
    errdefer fields.deinit();

    while (try self.maybe(.RIGHT_CURLY) == null) {
        const field_name = try self.expectIdentifier();
        try self.pushSpan();
        defer _ = self.popSpan();

        _ = try self.expect(.COLON);
        const field_value = try self.parseExpression();

        try fields.append(try self.tree.addNode(.{
            .span = self.peekSpan(),
            .kind = .{ .field_def = .{
                .name = field_name,
                .value = field_value,
            } },
        }));

        if (try self.maybe(.COMMA) == null) {
            _ = try self.expect(.RIGHT_CURLY); // If we break we need to check this.
            break;
        }
    }

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .struct_literal = .{
            .target = target,
            .fields = try fields.toOwnedSlice(),
        } },
    });
}

// The rest of a map literal, after `#[`: `key: value, ...]`. Keys are expressions.
pub fn parseMapLiteralBody(self: *Self) Self.Error!usize {
    var entries = std.ArrayList(usize).init(self.tree.allocator());
    errdefer entries.deinit();

    while (try self.maybe(.RIGHT_SQUARE) == null) {
        const key = try self.parseExpression();
        try self.span_stack.append(self.tree.getNodeUnsafe(key).span.start);
        defer _ = self.popSpan();

        _ = try self.expect(.COLON);
        const value = try self.parseExpression();
        try entries.append(try self.tree.addNode(.{
            .span = self.peekSpan(),
            .kind = .{ .map_entry = .{ .key = key, .value = value } },
        }));

        if (try self.maybe(.COMMA) == null) {
            _ = try self.expect(.RIGHT_SQUARE); // If we break we need to check this.
            break;
        }
    }

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .map_literal = .{ .entries = try entries.toOwnedSlice() } },
    });
}

pub fn parseParenthesizedExpr(self: *Self) Self.Error!usize {
    try self.pushSpan();
    defer _ = self.popSpan();

    if (try self.maybe(.RIGHT_PAREN) != null) {
        if (try self.parseMaybeClosure(&.{})) |closure| {
            // If we parsed a closure, we return it instead of an empty expression group.
            return closure;
        }

        const token = try self.peek();

        return self.report(.empty_parentheses, token.span, .{});
    }

    const expr = try self.parseExpression();

    if (try self.maybe(.COMMA) != null) {
        return try parseTuple(self, expr);
    }

    _ = try self.expect(.RIGHT_PAREN);

    // `(x) -> { ... }`: a closure with one parameter.
    if (try self.parseMaybeClosure(&.{expr})) |closure| return closure;

    return self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .expression_group = .{
            .expression = expr,
        } },
    });
}

pub fn parseTuple(self: *Self, first_expression: usize) Self.Error!usize {
    var expressions = std.ArrayList(usize).init(self.tree.allocator());
    errdefer expressions.deinit();

    try expressions.append(first_expression);

    while (try self.maybe(.RIGHT_PAREN) == null) {
        const expression = try self.parseExpression();

        try expressions.append(expression);

        if (try self.maybe(.COMMA) == null) {
            _ = try self.expect(.RIGHT_PAREN);
            break;
        }

        if (try self.maybe(.RIGHT_PAREN) != null) {
            break;
        }
    }

    if (try self.parseMaybeClosure(expressions.items)) |closure| {
        // If we parsed a closure, we return it instead of a tuple.
        return closure;
    }

    return self.tree.addNode(.{ .span = self.peekSpan(), .kind = .{ .tuple = .{
        .expressions = try expressions.toOwnedSlice(),
    } } });
}

// `expressions` are what was parsed between the parentheses, before it was known to be a closure.
// They must be plain names, and become `parameter` nodes like those of functions.
pub fn parseMaybeClosure(self: *Self, expressions: []const usize) !?usize {
    if (try self.maybe(.ARROW) == null) return null; // This may not be a closure.

    const parameters = try self.tree.allocator().alloc(usize, expressions.len);
    for (expressions, parameters) |expression_id, *parameter| {
        const expression = self.tree.getNodeUnsafe(expression_id);
        if (expression.kind != .variable_ref) return self.report(.invalid_closure_parameter, expression.span, .{});
        parameter.* = try self.tree.addNode(.{
            .span = expression.span,
            .kind = .{ .parameter = .{ .name = expression.kind.variable_ref } },
        });
    }

    const body = try self.parseCodeBlock();

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .closure = .{
            .parameters = parameters,
            .body = body,
        } },
    });
}

pub fn parseArrayLiteral(self: *Self) Self.Error!usize {
    try self.pushSpan();
    defer _ = self.popSpan();

    var spread: ?usize = null;
    var elements = std.ArrayList(usize).init(self.tree.allocator());
    errdefer elements.deinit();

    while (try self.maybe(.RIGHT_SQUARE) == null) {
        if (try self.maybe(.SPREAD) != null) {
            spread = try self.parseExpression();
            _ = try self.expect(.RIGHT_SQUARE);
            break;
        }

        const expr = try self.parseExpression();
        try elements.append(expr);

        if (try self.maybe(.COMMA) == null) {
            _ = try self.expect(.RIGHT_SQUARE); // If we break we need to check this.
            break;
        }
    }

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{ .array_literal = .{
            .elements = try elements.toOwnedSlice(),
            .spread = spread,
        } },
    });
}

pub fn parseInlineConditional(self: *Self) Self.Error!usize {
    try self.pushSpan();
    defer _ = self.popSpan();

    _ = try self.expect(.LEFT_PAREN);
    const condition = try self.parseExpression();
    _ = try self.expect(.RIGHT_PAREN);

    const then_expr = try self.parseExpression();

    _ = try self.expect(.KW_ELSE);
    const else_expr = try self.parseExpression();

    return try self.tree.addNode(.{
        .span = self.peekSpan(),
        .kind = .{
            .inline_conditional = .{
                .condition = condition,
                .then_expr = then_expr,
                .else_expr = else_expr,
            },
        },
    });
}

pub fn getPrecedence(op: Token) u8 {
    switch (op.type) {
        .RANGE => return 12,
        .MULTIPLY, .DIVIDE, .MODULO => return 11,
        .ADD, .SUBTRACT => return 10,
        .BITSHIFT_RIGHT, .BITSHIFT_LEFT => return 9,
        .LESS_THAN, .LESS_EQUAL, .GREATER_THAN, .GREATER_EQUAL => return 8,
        .EQ_EQ, .NOT_EQ => return 7,
        .BITWISE_AND => return 6,
        .BITWISE_XOR => return 5,
        .BITWISE_OR => return 4,
        .LOGICAL_AND => return 3,
        .LOGICAL_OR => return 2,
        .ASSIGN, .ADD_ASSIGN, .SUB_ASSIGN, .MUL_ASSIGN, .DIV_ASSIGN, .MOD_ASSIGN, .BITWISE_AND_ASSIGN, .BITWISE_OR_ASSIGN, .BITWISE_XOR_ASSIGN => return 1,
        else => return 0, // No precedence for other tokens.
    }
}

test "parseWholeSource method should parse multiple statements" {
    const source =
        \\import "source.brr";
        \\import "another.brr" as another;
    ;
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const module = try parser.parseWholeSource();
    const module_node = parser.tree.getNodeUnsafe(module);
    try std.testing.expectEqualDeep(common.Span{ .start = 0, .end = 53 }, module_node.span);
    try std.testing.expectEqualDeep("module", @tagName(module_node.kind));
    const body_node = parser.tree.getNodeUnsafe(module_node.kind.module.body);
    try std.testing.expectEqual(2, body_node.kind.code_block.len);
}

test "Parse `import` statement" {
    const source =
        \\import "source.brr";
        \\import "another.brr" as another;
    ;
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const import_1 = (try parser.parseMaybeImportStatement()).?;
    const import_1_node = parser.tree.getNodeUnsafe(import_1);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 20 },
        .kind = .{ .import = .{
            .source = 0,
            .opt_rename = null,
        } },
    }, import_1_node);

    const import_2 = (try parser.parseMaybeImportStatement()).?;
    const import_2_node = parser.tree.getNodeUnsafe(import_2);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 21, .end = 53 },
        .kind = .{ .import = .{
            .source = 2,
            .opt_rename = 3,
        } },
    }, import_2_node);
}

test "Parse function definition statement" {
    const source = "fn lorem(hello, world) {}";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const fn_id = (try parser.parseMaybeFunctionDefStatement()).?;
    const fn_node = parser.tree.getNodeUnsafe(fn_id);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 25 },
        .kind = .{ .function_def = .{
            .name = 0,
            .parameters = &.{ 2, 4 },
            .body = 5,
        } },
    }, fn_node);
}

test "Parse return statement" {
    const source = "return 42; return;";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const return_value_id = (try parser.parseMaybeReturnStatement()).?;
    const return_value_node = parser.tree.getNodeUnsafe(return_value_id);

    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 10 },
        .kind = .{ .return_stmt = .{
            .value = 0,
        } },
    }, return_value_node);

    const return_id = (try parser.parseMaybeReturnStatement()).?;
    const return_node = parser.tree.getNodeUnsafe(return_id);

    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 11, .end = 18 },
        .kind = .{ .return_stmt = .{
            .value = null,
        } },
    }, return_node);
}

test "Parse variable declaration statement" {
    const source = "brr x = 42;";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const var_id = (try parser.parseMaybeVariableDeclaration()).?;
    const var_node = parser.tree.getNodeUnsafe(var_id);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 11 },
        .kind = .{ .variable = .{
            .name = 0,
            .expression = 1,
        } },
    }, var_node);
}

test "Parse constant declaration statement" {
    const source = "const X = 42;";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const const_id = (try parser.parseMaybeConstantDeclaration()).?;
    const const_node = parser.tree.getNodeUnsafe(const_id);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 13 },
        .kind = .{ .constant = .{
            .name = 0,
            .expression = 1,
        } },
    }, const_node);
}

test "Parse native function declaration statement" {
    const source = "native \"C\" fn lorem(hello: int, world);";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const fn_id = (try parser.parseMaybeNativeFunctionDeclStatement()).?;
    const fn_node = parser.tree.getNodeUnsafe(fn_id);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 39 },
        .kind = .{ .native_function_decl = .{
            .abi = 0,
            .name = 1,
            .parameters = &.{ 3, 5 },
        } },
    }, fn_node);
}

test "Parse struct declaration statement" {
    const source =
        \\struct Foo {
        \\    patapim, sahur,
        \\    fn lorem(hello, world) {}
        \\};
    ;
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);
    const structure = (try parser.parseMaybeStructDeclStatement()).?;
    const struct_node = parser.tree.getNodeUnsafe(structure);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 65 },
        .kind = .{ .struct_decl = .{
            .name = 0,
            .fields = &.{ 1, 2 },
            .decls = &.{9},
        } },
    }, struct_node);
}

test "Parse enum declaration statement" {
    const source =
        \\enum Foo {
        \\    PATAPIM, SAHUR, HELLO_WORLD,
        \\};
    ;
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const enumeration = (try parser.parseMaybeEnumDeclStatement()).?;
    const enum_node = parser.tree.getNodeUnsafe(enumeration);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 46 },
        .kind = .{ .enum_decl = .{
            .name = 0,
            .variants = &.{ 1, 2, 3 },
            .decls = &.{},
        } },
    }, enum_node);
}

test "Parse struct literal expression" {
    const source = "Person { name: \"Patapim\", age: 321, }";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const literal = try parser.parseExpression();
    const struct_node = parser.tree.getNodeUnsafe(literal);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 37 },
        .kind = .{ .struct_literal = .{
            .target = 1,
            .fields = &.{ 4, 7 },
        } },
    }, struct_node);
}

test "Parse tuples (single)" {
    const source = "(a,)";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const tuple = try parser.parseExpression();
    const tuple_node = parser.tree.getNodeUnsafe(tuple);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 4 },
        .kind = .{ .tuple = .{
            .expressions = &.{1},
        } },
    }, tuple_node);
}

test "Parse tuples (multiple)" {
    const source = "(a,b,c)";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const tuple = try parser.parseExpression();
    const tuple_node = parser.tree.getNodeUnsafe(tuple);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 7 },
        .kind = .{ .tuple = .{
            .expressions = &.{ 1, 3, 5 },
        } },
    }, tuple_node);
}

test "Parse tuples (multiple with inside tuple)" {
    const source = "(a,b,(c,d),)";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const tuple = try parser.parseExpression();
    const tuple_node = parser.tree.getNodeUnsafe(tuple);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 12 },
        .kind = .{ .tuple = .{
            .expressions = &.{ 1, 3, 8 },
        } },
    }, tuple_node);
}

test "Parse no-parameter closure" {
    const source = "() -> { return 10; }";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const closure = try parser.parseExpression();
    const closure_node = parser.tree.getNodeUnsafe(closure);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 20 },
        .kind = .{ .closure = .{
            .parameters = &.{},
            .body = 2,
        } },
    }, closure_node);
}

test "Parse closure with parameters" {
    const source = "(a, b) -> { return a + b; }";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const closure_node = parser.tree.getNodeUnsafe(try parser.parseExpression());
    try std.testing.expectEqual(common.Span{ .start = 0, .end = 27 }, closure_node.span);
    const closure = closure_node.kind.closure;
    // Parameters are `parameter` nodes, like those of functions.
    for (closure.parameters, [_][]const u8{ "a", "b" }) |param, name| {
        const name_id = parser.tree.getNodeUnsafe(param).kind.parameter.name;
        try std.testing.expectEqualStrings(name, parser.tree.getNodeUnsafe(name_id).kind.identifier);
    }
    try std.testing.expect(parser.tree.getNodeUnsafe(closure.body).kind == .code_block);
}

test "Parse closure with one parameter" {
    const source = "(x) -> { return x; }";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const closure = parser.tree.getNodeUnsafe(try parser.parseExpression()).kind.closure;
    try std.testing.expectEqual(1, closure.parameters.len);

    // Without `->`, `(x)` is still a parenthesized expression.
    var group_lexer: Lexer = .{ .source = "(x)" };
    var group_parser = Self.init(std.testing.allocator, &group_lexer);
    defer group_parser.deinit(true);
    try std.testing.expect(group_parser.tree.getNodeUnsafe(try group_parser.parseExpression()).kind == .expression_group);
}

test "Closure parameters must be names" {
    inline for (.{ "(1) -> { }", "(a, b + 1) -> { }", "(a.b) -> { }" }) |source| {
        var lexer: Lexer = .{ .source = source };
        var parser = Self.init(std.testing.allocator, &lexer);
        defer parser.deinit(true);
        if (parser.parseExpression()) |_| return error.TestExpectedError else |_| {}
        try std.testing.expectEqualStrings(diagnostics.code(diagnostics.Parser.invalid_closure_parameter), parser.diagnostic_log.getLast().code.?);
    }
}

test "Parse anonymous struct literal expression" {
    const source = "#{ name: \"Patapim\", age: 321, }";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const literal = try parser.parseExpression();
    const struct_node = parser.tree.getNodeUnsafe(literal);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 31 },
        .kind = .{ .struct_literal = .{
            .target = null,
            .fields = &.{ 2, 5 },
        } },
    }, struct_node);
}

test "Parse simple loop statement" {
    const source = "loop {}";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const expr_id = (try parser.parseMaybeLoop()).?;
    const expr_node = parser.tree.getNode(expr_id).?;

    // Root node: loop
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = source.len },
        .kind = .{
            .loop = .{
                .body = 0,
            },
        },
    }, expr_node);
}

test "Parse simple while loop statement" {
    const source = "while(abc > 10) {}";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const expr_id = (try parser.parseMaybeWhileLoop()).?;
    const expr_node = parser.tree.getNode(expr_id).?;

    // Root node: while_loop
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = source.len },
        .kind = .{
            .while_loop = .{
                .condition = 3,
                .body = 4,
            },
        },
    }, expr_node);
}

test "Parse do-while loop statement" {
    const source = "do {} while(abc > 10);";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const expr_id = (try parser.parseMaybeDoWhileLoop()).?;
    const expr_node = parser.tree.getNode(expr_id).?;
    try std.testing.expectEqual(ast.Node{
        .span = .{ .start = 0, .end = source.len },
        .kind = .{ .while_loop = .{ .condition = 4, .body = 0, .do_while = true } },
    }, expr_node);

    // `while (...)` and `;` are required after the body.
    for ([_][]const u8{ "do {}", "do {} while(x)", "do {} (x);" }) |bad| {
        var bad_lexer: Lexer = .{ .source = bad };
        var bad_parser = Self.init(std.testing.allocator, &bad_lexer);
        defer bad_parser.deinit(true);
        if (bad_parser.parseMaybeDoWhileLoop()) |_| return error.TestExpectedError else |_| {}
    }
}

test "Parse switch statement" {
    const source = "switch (x) { 1, 2 => a(), Color.RED => { b(); } \"s\" => c(), else => d() }";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const node = parser.tree.getNode((try parser.parseMaybeSwitchStatement()).?).?;
    try std.testing.expectEqual(common.Span{ .start = 0, .end = source.len }, node.span);
    const cases = node.kind.switch_statement.cases;
    try std.testing.expectEqual(4, cases.len);
    const values = [_]usize{ 2, 1, 1, 0 }; // The `else` case has no values.
    for (cases, values) |case_id, count| {
        try std.testing.expectEqual(count, parser.tree.getNode(case_id).?.kind.switch_case.values.len);
    }
    // A block body is a code block; the others are expressions.
    try std.testing.expect(parser.tree.getNode(parser.tree.getNode(cases[1]).?.kind.switch_case.body).?.kind == .code_block);

    // Empty switch, and a trailing comma.
    for ([_][]const u8{ "switch (x) {}", "switch (x) { 1 => a(), }" }) |good| {
        var good_lexer: Lexer = .{ .source = good };
        var good_parser = Self.init(std.testing.allocator, &good_lexer);
        defer good_parser.deinit(true);
        _ = (try good_parser.parseMaybeSwitchStatement()).?;
    }

    // Missing `,` between expression cases, missing `=>`, statement bodies, and a misplaced `else`.
    const bad_cases = [_]struct { []const u8, ?diagnostics.Parser }{
        .{ "switch (x) { 1 => a() 2 => b() }", null },
        .{ "switch (x) { 1 a() }", null },
        .{ "switch (x) { 1 => break, }", .expected_expression_atom },
        .{ "switch (x) { else => a(), 1 => b() }", .misplaced_else },
        .{ "switch (x) { else => a(), else => b() }", .misplaced_else },
    };
    inline for (bad_cases) |bad| {
        var bad_lexer: Lexer = .{ .source = bad[0] };
        var bad_parser = Self.init(std.testing.allocator, &bad_lexer);
        defer bad_parser.deinit(true);
        if (bad_parser.parseMaybeSwitchStatement()) |_| return error.TestExpectedError else |_| {}
        if (bad[1]) |expected| try std.testing.expectEqualStrings(diagnostics.code(expected), bad_parser.diagnostic_log.getLast().code.?);
    }

    // A switch used as a value takes expressions only (#171).
    var expr_lexer: Lexer = .{ .source = "switch (x) { 1 => { a(); } }" };
    var expr_parser = Self.init(std.testing.allocator, &expr_lexer);
    defer expr_parser.deinit(true);
    if (expr_parser.parseExpression()) |_| return error.TestExpectedError else |_| {}
    try std.testing.expectEqualStrings(diagnostics.code(diagnostics.Parser.block_in_switch_expression), expr_parser.diagnostic_log.getLast().code.?);
}

test "Parse simple for loop statement" {
    const source = "for(i in 1 .. 10) {}";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const expr_id = (try parser.parseMaybeForLoop()).?;
    const expr_node = parser.tree.getNode(expr_id).?;

    // Root node: for_loop
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = source.len },
        .kind = .{
            .for_loop = .{
                .binding = 0,
                .iterable = 3,
                .body = 4,
            },
        },
    }, expr_node);
}

test "Parse break statement" {
    const source = "break;continue;";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const break_id = (try parser.parseMaybeBreakStatement()).?;
    const break_node = parser.tree.getNodeUnsafe(break_id);

    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 6 },
        .kind = .{
            .break_stmt = {},
        },
    }, break_node);

    const continue_id = (try parser.parseMaybeContinueStatement()).?;
    const continue_node = parser.tree.getNodeUnsafe(continue_id);

    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 6, .end = source.len },
        .kind = .{
            .continue_stmt = {},
        },
    }, continue_node);
}

test "Parse conditional statement chain" {
    const source = "if (a) {} else if (b) {} else {}";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const if_id = (try parser.parseMaybeConditionalStatement()).?;
    const if_node = parser.tree.getNodeUnsafe(if_id);

    const expected = ast.Node{
        .span = .{ .start = 0, .end = source.len },
        .kind = .{
            .conditional = .{
                .condition = 1, // "a"
                .body = 2, // "{}"
                .else_conditional = 8, // points to the else-if conditional
            },
        },
    };

    try std.testing.expectEqualDeep(expected, if_node);

    const else_if_node = parser.tree.getNodeUnsafe(8);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 10, .end = source.len },
        .kind = .{
            .conditional = .{
                .condition = 4, // "b"
                .body = 5, // "{}"
                .else_conditional = 7, // final else
            },
        },
    }, else_if_node);

    const else_node = parser.tree.getNodeUnsafe(7);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 25, .end = source.len },
        .kind = .{
            .conditional = .{
                .condition = null, // else block
                .body = 6, // "{}"
                .else_conditional = null,
            },
        },
    }, else_node);
}

test "Parse inline conditional expression" {
    const source = "if(x) 1 else 2";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const expr_id = try parser.parseExpression();
    const expr_node = parser.tree.getNodeUnsafe(expr_id);

    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = source.len },
        .kind = .{
            .inline_conditional = .{
                .condition = 1, // index of node "x"
                .then_expr = 2, // index of node 1
                .else_expr = 3, // index of node 2
            },
        },
    }, expr_node);
}

test "Parse code block" {
    const source = "{import \"hello.brr\";}";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const block = try parser.parseCodeBlock();
    const block_node = parser.tree.getNodeUnsafe(block);
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 21 },
        .kind = .{ .code_block = &.{1} },
    }, block_node);
}

test "Parse broken simple addition expression expecting error" {
    const source = "2 + ";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    try std.testing.expectError(
        error.ExpectedExpressionAtom,
        parser.parseExpression(),
    );
    const log = parser.diagnostic_log.items;
    try std.testing.expectEqual(1, log.len);
    try std.testing.expectEqualStrings(diagnostics.code(diagnostics.Parser.expected_expression_atom), log[0].code.?);
}

test "Lexer errors are added to the parser's diagnostic log" {
    const source = "brr s = \"unterminated;";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    try std.testing.expectError(error.UnterminatedStringLiteral, parser.parseWholeSource());
    const log = parser.diagnostic_log.items;
    try std.testing.expectEqual(1, log.len);
    try std.testing.expectEqualStrings(diagnostics.code(diagnostics.Lexer.unterminated_string_literal), log[0].code.?);
    try std.testing.expectEqual(1, log[0].labels.len);
}

// Messages show tokens as they are written, and number mistakes as normal errors (#180).
test "Diagnostics name tokens and numbers readably" {
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "brr a = 1", "P001", "Expected ';', found end of file." },
        .{ "brr a = (1;", "P001", "Expected ')', found ';'." },
        .{ "while true {}", "P001", "Expected '(', found 'true'." },
        .{ "brr a = 0x;", "L008", "Invalid number literal. Expected hexadecimal number after '0x'." },
        .{ "brr a = 0b2;", "L006", "Invalid number literal. Expected binary number after '0b'." },
        .{ "brr a = 0o", "L007", "Invalid number literal. Expected octal number after '0o'." },
        .{ "brr a = 99999999999999999999;", "L017", "Integer literal is too large: integers have 64 bits." },
        .{ "native \"lib.so\" fn f(a: integer);", "P008", "Unknown type 'integer'. Types are int, float, bool, string, function, array and tuple." },
    };
    for (cases) |case| {
        var lexer: Lexer = .{ .source = case[0] };
        var parser = Self.init(std.testing.allocator, &lexer);
        defer parser.deinit(true);

        try std.testing.expect(std.meta.isError(parser.parseWholeSource()));
        const diagnostic = parser.diagnostic_log.getLast();
        try std.testing.expectEqualStrings(case[1], diagnostic.code.?);
        try std.testing.expectEqualStrings(case[2], diagnostic.message);
    }
}

test "Parse simple addition expression" {
    const source = "2 + 2";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    // Parse the expression
    const expr_id = try parser.parseExpression();
    const expr_node = parser.tree.getNode(expr_id).?;

    // Verify root node structure
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 5 },
        .kind = .{
            .binary_operator = .{
                .left = 0, // Left operand ID
                .operator = .ADD,
                .right = 1, // Right operand ID
            },
        },
    }, expr_node);

    // Verify left operand (first '2')
    const left_node = parser.tree.getNode(expr_node.kind.binary_operator.left).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 1 },
        .kind = .{ .integer_literal = 2 },
    }, left_node);

    // Verify right operand (second '2')
    const right_node = parser.tree.getNode(expr_node.kind.binary_operator.right).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 4, .end = 5 },
        .kind = .{ .integer_literal = 2 },
    }, right_node);
}

test "Parse expression with parentheses" {
    const source = "(2 + 3) * 4";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    // Parse the expression
    const expr_id = try parser.parseExpression();
    const expr_node = parser.tree.getNode(expr_id).?;

    // Root node: *
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 11 },
        .kind = .{
            .binary_operator = .{
                .left = 3,
                .operator = .MULTIPLY,
                .right = 4,
            },
        },
    }, expr_node);

    // Left operand: (2 + 3)
    const left_mul = parser.tree.getNode(3).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 7 },
        .kind = .{
            .expression_group = .{
                .expression = 2,
            },
        },
    }, left_mul);

    // Inside parentheses: 2 + 3
    const in_brackets = parser.tree.getNode(2).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 1, .end = 6 },
        .kind = .{
            .binary_operator = .{
                .left = 0,
                .operator = .ADD,
                .right = 1,
            },
        },
    }, in_brackets);

    // Right operand: 4
    const right_mul = parser.tree.getNode(4).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 10, .end = 11 },
        .kind = .{ .integer_literal = 4 },
    }, right_mul);

    // Left operand of +
    const left_add = parser.tree.getNode(0).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 1, .end = 2 },
        .kind = .{ .integer_literal = 2 },
    }, left_add);

    // Right operand of +
    const right_add = parser.tree.getNode(1).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 5, .end = 6 },
        .kind = .{ .integer_literal = 3 },
    }, right_add);
}

test "Parse complex expression with operators" {
    const source = "-2 == 8 * 4 / (2 + abc++) || a > ~b + 3";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const expr_id = try parser.parseExpression();
    const expr_node = parser.tree.getNode(expr_id).?;

    // IDs assigned in order:
    //
    // 0: integer_literal 2
    // 1: unary_operator -2
    // 2: integer_literal 8
    // 3: integer_literal 4
    // 4: binary_operator 8 * 4
    // 5: integer_literal 2
    // 6: identifier "abc"
    // 7: unary_operator abc++
    // 8: binary_operator 2 + abc++
    // 9: brackets (2 + abc++)
    // 10: binary_operator (8*4) / (2 + abc++)
    // 11: binary_operator (-2) == (...)
    // 12: identifier "a"
    // 13: unary_operator ~b
    // 14: identifier "b"
    // 15: binary_operator (~b) + 3
    // 16: integer_literal 3
    // 17: binary_operator a > (...)
    // 18: binary_operator (...) || (...)

    //
    // Now we validate from the top down:
    //

    // Top: OR
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = source.len },
        .kind = .{
            .binary_operator = .{
                .left = 12,
                .operator = .LOGICAL_OR,
                .right = 20,
            },
        },
    }, expr_node);

    // Left of OR: ==
    const eq_node = parser.tree.getNode(12).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 25 },
        .kind = .{
            .binary_operator = .{
                .left = 1,
                .operator = .EQ_EQ,
                .right = 11,
            },
        },
    }, eq_node);

    // Right of OR: >
    const gt_node = parser.tree.getNode(20).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 29, .end = 39 },
        .kind = .{
            .binary_operator = .{
                .left = 14,
                .operator = .GREATER_THAN,
                .right = 19,
            },
        },
    }, gt_node);

    // Left operand of ==
    const minus2 = parser.tree.getNode(1).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 2 },
        .kind = .{
            .unary_operator = .{
                .operator = .SUBTRACT,
                .operand = 0,
            },
        },
    }, minus2);

    // literal 2
    const lit2 = parser.tree.getNode(0).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 1, .end = 2 },
        .kind = .{ .integer_literal = 2 },
    }, lit2);

    // Right operand of ==
    const div_node = parser.tree.getNode(11).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 6, .end = 25 },
        .kind = .{
            .binary_operator = .{
                .left = 4,
                .operator = .DIVIDE,
                .right = 10,
            },
        },
    }, div_node);

    // 8 * 4
    const mul_node = parser.tree.getNode(4).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 6, .end = 11 },
        .kind = .{
            .binary_operator = .{
                .left = 2,
                .operator = .MULTIPLY,
                .right = 3,
            },
        },
    }, mul_node);

    // 8 literal
    const lit8 = parser.tree.getNode(2).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 6, .end = 7 },
        .kind = .{ .integer_literal = 8 },
    }, lit8);

    // 4 literal
    const lit4 = parser.tree.getNode(3).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 10, .end = 11 },
        .kind = .{ .integer_literal = 4 },
    }, lit4);

    // (2 + abc++)
    const plus_node_in_brackets = parser.tree.getNode(10).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 14, .end = 25 },
        .kind = .{
            .expression_group = .{
                .expression = 9,
            },
        },
    }, plus_node_in_brackets);

    const plus_node = parser.tree.getNode(9).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 15, .end = 24 },
        .kind = .{
            .binary_operator = .{
                .left = 5,
                .operator = .ADD,
                .right = 8,
            },
        },
    }, plus_node);

    // literal 2
    const lit2b = parser.tree.getNode(5).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 15, .end = 16 },
        .kind = .{ .integer_literal = 2 },
    }, lit2b);

    // abc++
    const inc_node = parser.tree.getNode(8).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 19, .end = 24 },
        .kind = .{
            .unary_operator = .{
                .operator = .INCREMENT,
                .operand = 7,
            },
        },
    }, inc_node);

    // abc identifier
    const id_abc = parser.tree.getNode(6).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 19, .end = 22 },
        .kind = .{ .identifier = "abc" },
    }, id_abc);

    // Left of >: a
    const id_a = parser.tree.getNode(13).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 29, .end = 30 },
        .kind = .{ .identifier = "a" },
    }, id_a);

    // (~b) + 3
    const plus_b3 = parser.tree.getNode(19).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 33, .end = 39 },
        .kind = .{
            .binary_operator = .{
                .left = 17,
                .operator = .ADD,
                .right = 18,
            },
        },
    }, plus_b3);

    // ~b
    const not_b = parser.tree.getNode(17).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 33, .end = 35 },
        .kind = .{
            .unary_operator = .{
                .operator = .BITWISE_NOT,
                .operand = 16,
            },
        },
    }, not_b);

    // identifier b
    const id_b = parser.tree.getNode(15).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 34, .end = 35 },
        .kind = .{ .identifier = "b" },
    }, id_b);

    // 3 literal
    const lit3 = parser.tree.getNode(18).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 38, .end = 39 },
        .kind = .{ .integer_literal = 3 },
    }, lit3);
}

test "Parse assignment" {
    const source = "a += b = 2";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    // Parse the expression
    const expr_id = try parser.parseExpression();
    const expr_node = parser.tree.getNode(expr_id).?;

    // Root node: assignment '+='
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 10 },
        .kind = .{
            .assignment = .{
                .target = 1,
                .value = 6,
            },
        },
    }, expr_node);

    // target of '+=': identifier 'a'
    const target_add_assign = parser.tree.getNode(0).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 1 },
        .kind = .{ .identifier = "a" },
    }, target_add_assign);

    // value of '+=': assignment '=' and later '+'
    const value_add_assign = parser.tree.getNode(6).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 10 },
        .kind = .{
            .binary_operator = .{
                .left = 1,
                .operator = .ADD,
                .right = 5,
            },
        },
    }, value_add_assign);

    // Left operand of '+='
    const value_add_assign_expr = parser.tree.getNode(5).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 5, .end = 10 },
        .kind = .{
            .assignment = .{
                .target = 3,
                .value = 4,
            },
        },
    }, value_add_assign_expr);

    // target of '=': identifier 'b'
    const target_assign = parser.tree.getNode(2).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 5, .end = 6 },
        .kind = .{ .identifier = "b" },
    }, target_assign);

    // value of '=': integer literal 2
    const value_assign = parser.tree.getNode(4).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 9, .end = 10 },
        .kind = .{ .integer_literal = 2 },
    }, value_assign);
}

// This test is split up for readability and maintanance purposes.
test "Parse indexed access postfix expression" {
    const source = "a[1][2].b[3]";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const expr_id = try parser.parseExpression();
    const expr_node = parser.tree.getNode(expr_id).?;

    // postfix [3] on member_access .b
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 12 },
        .kind = .{
            .indexed_access = .{
                .target = 7,
                .index = 8,
            },
        },
    }, expr_node);

    // member_access .b applied to indexed_access [2]
    const member_b = parser.tree.getNode(7).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 9 },
        .kind = .{
            .member_access = .{
                .target = 5, // indexed_access [2]
                .member = 6, // identifier b
            },
        },
    }, member_b);

    // indexed_access [2] applied to indexed_access [1]
    const indexed_2 = parser.tree.getNode(5).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 7 },
        .kind = .{
            .indexed_access = .{
                .target = 3, // indexed_access [1]
                .index = 4, // indexed_access [2]
            },
        },
    }, indexed_2);
}

test "Parse complex postfix expression" {
    const source = "abc().def.ghi().j++;";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const expr_id = try parser.parseExpression();
    const expr_node = parser.tree.getNode(expr_id).?;

    // postfix ++ on member_access ( .j )
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 19 },
        .kind = .{
            .unary_operator = .{
                .operator = .INCREMENT,
                .operand = 9, // member_access .j
            },
        },
    }, expr_node);

    // member_access .j applied to function_call ghi()
    const member_j = parser.tree.getNode(9).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 17 },
        .kind = .{
            .member_access = .{
                .target = 7, // function_call ghi()
                .member = 8, // identifier j
            },
        },
    }, member_j);

    // identifier j
    const ident_j = parser.tree.getNode(8).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 16, .end = 17 },
        .kind = .{ .identifier = "j" },
    }, ident_j);

    // function_call ghi()
    const func_ghi = parser.tree.getNode(7).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 15 },
        .kind = .{
            .function_call = .{
                .target = 6, // member_access .ghi
                .arguments = &[_]usize{},
            },
        },
    }, func_ghi);

    // member_access .ghi applied to member_access .def
    const member_ghi = parser.tree.getNode(6).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 13 },
        .kind = .{
            .member_access = .{
                .target = 4, // member_access .def
                .member = 5, // identifier ghi
            },
        },
    }, member_ghi);

    // identifier ghi
    const ident_ghi = parser.tree.getNode(5).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 10, .end = 13 },
        .kind = .{ .identifier = "ghi" },
    }, ident_ghi);

    // member_access .def applied to function_call abc()
    const member_def = parser.tree.getNode(4).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 9 },
        .kind = .{
            .member_access = .{
                .target = 2, // function_call abc()
                .member = 3, // identifier def
            },
        },
    }, member_def);

    // identifier def
    const ident_def = parser.tree.getNode(3).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 6, .end = 9 },
        .kind = .{ .identifier = "def" },
    }, ident_def);

    // function_call abc()
    const func_abc = parser.tree.getNode(2).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 5 },
        .kind = .{
            .function_call = .{
                .target = 1, // identifier abc
                .arguments = &[_]usize{},
            },
        },
    }, func_abc);

    // identifier abc
    const ident_abc = parser.tree.getNode(0).?;
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 3 },
        .kind = .{ .identifier = "abc" },
    }, ident_abc);
}

test "Parse empty and comment-only sources" {
    for ([_][]const u8{ "", "\n\n", "// comment", "/* comment */" }) |source| {
        var lexer: Lexer = .{ .source = source };
        var parser = Self.init(std.testing.allocator, &lexer);
        defer parser.deinit(true);

        const root = try parser.parseWholeSource();
        const body = parser.tree.getNodeUnsafe(parser.tree.getNodeUnsafe(root).kind.module.body);
        try std.testing.expectEqual(0, body.kind.code_block.len);
    }
}

test "Parse postfix expressions on literals" {
    const source = "[1, 2].len";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    // The member access spans the whole expression, starting at `[`.
    const node = parser.tree.getNodeUnsafe(try parser.parseExpression());
    try std.testing.expect(node.kind == .member_access);
    try std.testing.expectEqual(common.Span{ .start = 0, .end = source.len }, node.span);
}

test "Parse array literal expression" {
    // Separated by `;`: without it, `[1, 2,]` would index the first array.
    const source = "[1, 2, ...a]; [1, 2,]";
    var lexer: Lexer = .{ .source = source };
    var parser = Self.init(std.testing.allocator, &lexer);
    defer parser.deinit(true);

    const expr_id = try parser.parseExpression();
    const expr_node = parser.tree.getNode(expr_id).?;

    // Check amount of elements (should be 2) and non-null spread.
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 0, .end = 12 },
        .kind = .{
            .array_literal = .{
                .elements = &.{ 0, 1 },
                .spread = 3,
            },
        },
    }, expr_node);

    _ = try parser.expect(.SEMICOLON);
    const expr_id_2 = try parser.parseExpression();
    const expr_node_2 = parser.tree.getNode(expr_id_2).?;

    // Check amount of elements (should be 2) and non-null spread.
    try std.testing.expectEqualDeep(ast.Node{
        .span = .{ .start = 14, .end = 21 },
        .kind = .{
            .array_literal = .{
                .elements = &.{ 5, 6 },
                .spread = null,
            },
        },
    }, expr_node_2);
}
