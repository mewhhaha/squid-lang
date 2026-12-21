// A permissive highlighting grammar for Squid, not a validating compiler parser.
// Shallow headers and balanced delimiters keep unsettled forms highlightable
// without duplicating the compiler's layout or expression grammar.
export default grammar({
  name: "squid",

  extras: ($) => [/\s+/, $.comment],
  word: ($) => $._identifier,

  conflicts: (
    $,
  ) => [
    [$.function_binding, $._syntax],
    [$.import_declaration, $.keyword],
    [$.export_declaration, $.identifier],
    [$.entry_binding, $.identifier],
    [$.entry_process_binding, $.identifier],
    [$.io_function_header, $.identifier],
    [$.io_function_header, $.pub_binding, $.identifier],
    [$.pub_binding, $.identifier],
    [$.pub_effect_header, $.identifier],
    [$.request_complete_header, $.identifier],
    [$.handler_header, $.identifier],
  ],

  rules: {
    source_file: ($) => repeat($._syntax),

    _syntax: ($) =>
      choice(
        $.import_declaration,
        $.export_declaration,
        $.function_binding,
        $.entry_kernel_function_header,
        $.entry_kernel_binding,
        $.entry_process_binding,
        $.io_function_header,
        $.named_function_header,
        $.lambda_header,
        $.type_header,
        $.curried_type_header,
        $.forward_break,
        $.declaration_tag,
        $.constructor_reference,
        $.staging_marker,
        $.where_clause,
        $.contract_header,
        $.opaque_header,
        $.implementation_header,
        $.parenthesized,
        $.bracketed,
        $.array,
        $.packed_array,
        $.seq_array,
        $.view_array,
        $.spread,
        $.braced,
        $.reflected_member,
        $.method_call,
        $.member,
        $.byte_string_literal,
        $.string_pattern,
        $.char_literal,
        $.text_literal,
        $.named_return_target,
        $.labeled_produce,
        $.labeled_for,
        $.labeled_while,
        $.labeled_jump,
        $.intrinsic,
        $.float,
        $.integer,
        $.boolean,
        $.self,
        $.entry_binding,
        $.pub_binding,
        $.pub_effect_header,
        $.ever_loop,
        $.request_effect_header,
        $.request_complete_header,
        $.handler_header,
        $.binding_keyword,
        $.keyword,
        $.identifier,
        $.type_identifier,
        $.backtick_operator,
        $.operator,
        $.separator,
      ),

    import_declaration: ($) =>
      prec.dynamic(
        3,
        seq(
          "import",
          choice(seq("*", "as", $.identifier), $.braced),
          "from",
          $.text_literal,
        ),
      ),

    export_declaration: ($) =>
      prec.dynamic(3, seq("export", $.braced, "from", $.text_literal)),

    function_binding: ($) =>
      prec.dynamic(
        2,
        prec.right(seq(
          choice($.binding_keyword, $.entry_binding, $.pub_binding),
          field(
            "name",
            choice($.identifier, $.qualified_function_name, $.operator_name),
          ),
          optional($.binding_annotation),
          alias("=", $.operator),
          choice($.lambda_header, $.grouped_lambda),
        )),
      ),

    grouped_lambda: ($) =>
      seq(
        "(",
        choice($.lambda_header, $.grouped_lambda),
        repeat($._syntax),
        ")",
      ),

    qualified_function_name: ($) =>
      prec(
        3,
        seq(
          field("owner", choice($.identifier, $.type_identifier)),
          repeat(
            seq(".", field("owner", choice($.identifier, $.type_identifier))),
          ),
          ".",
          field("name", $.identifier),
        ),
      ),

    lambda_header: ($) =>
      prec.right(
        2,
        seq(
          "func",
          field("parameter", $._parameter),
          repeat(seq("->", field("parameter", $._parameter))),
        ),
      ),

    entry_kernel_function_header: ($) =>
      prec.dynamic(
        4,
        prec.right(
          3,
          seq(
            optional(alias("pub", $.pub_modifier)),
            $.kernel_modifier,
            "func",
            field("name", choice($.identifier, $.qualified_function_name)),
            field("parameter", $._parameter),
            repeat(seq("->", field("parameter", $._parameter))),
          ),
        ),
      ),

    entry_kernel_binding: ($) =>
      prec.dynamic(
        2,
        seq(
          optional(alias("pub", $.pub_modifier)),
          $.kernel_modifier,
          "const",
          field("name", $.identifier),
          alias(":", $.separator),
        ),
      ),

    entry_process_binding: ($) =>
      prec.dynamic(
        2,
        seq(
          optional(alias("pub", $.pub_modifier)),
          $.process_modifier,
          "const",
          field("name", $.identifier),
          alias(":", $.separator),
        ),
      ),

    io_function_header: ($) =>
      choice(
        prec.dynamic(
          2,
          seq(
            alias("pub", $.pub_modifier),
            alias("io", $.io_modifier),
            field("name", choice($.identifier, $.qualified_function_name)),
            field("parameter", $._parameter),
            repeat(seq("->", field("parameter", $._parameter))),
            optional($.binding_annotation),
            optional($.where_clause),
            alias("=>", $.operator),
          ),
        ),
        prec.dynamic(
          1,
          seq(
            alias("io", $.io_modifier),
            field("name", choice($.identifier, $.qualified_function_name)),
            field("parameter", $._parameter),
            repeat(seq("->", field("parameter", $._parameter))),
            optional($.binding_annotation),
            optional($.where_clause),
            alias("=>", $.operator),
          ),
        ),
      ),

    named_function_header: ($) =>
      prec.dynamic(
        3,
        prec.right(
          3,
          seq(
            optional(alias("pub", $.pub_modifier)),
            "func",
            field(
              "name",
              choice($.identifier, $.qualified_function_name, $.operator_name),
            ),
            field("parameter", $._parameter),
            repeat(seq("->", field("parameter", $._parameter))),
          ),
        ),
      ),

    operator_name: ($) => prec(2, seq("(", field("symbol", $.operator), ")")),
    backtick_operator: ($) =>
      seq(
        "`",
        field("name", choice($.qualified_function_name, $.identifier)),
        "`",
      ),

    _parameter: ($) =>
      choice(
        $.identifier,
        $.type_identifier,
        $.parenthesized,
        $.bracketed,
        $.braced,
        alias($.completion_constructor_pattern, $.constructor_parameter),
      ),

    binding_keyword: (_) => choice("const", "let"),

    kernel_modifier: (_) => "#kernel",
    process_modifier: (_) => "#process",

    entry_binding: ($) =>
      prec.dynamic(1, seq(alias("io", $.io_modifier), $.binding_keyword)),

    pub_binding: ($) =>
      prec.dynamic(
        1,
        seq(
          alias("pub", $.pub_modifier),
          choice($.entry_binding, $.binding_keyword),
        ),
      ),

    pub_effect_header: ($) =>
      seq(alias("pub", $.pub_modifier), "effect"),

    ever_loop: ($) =>
      seq(choice("for", $.labeled_for), "ever", alias(":", $.separator)),

    labeled_produce: ($) =>
      seq("produce", token.immediate("["), field("label", $.identifier), "]"),

    labeled_for: ($) =>
      seq("for", token.immediate("["), field("label", $.identifier), "]"),

    labeled_while: ($) =>
      seq("while", token.immediate("["), field("label", $.identifier), "]"),

    labeled_jump: ($) =>
      seq(
        choice("break", "continue", "yield"),
        token.immediate("["),
        field("label", $.identifier),
        "]",
      ),

    handler_header: ($) =>
      prec.dynamic(
        2,
        seq("handler", optional(field("name", $.identifier)), alias(":", $.separator)),
      ),

    // Keep request clauses shallow, like function and type headers. `complete`
    // is contextual, so bindings and function parameters can still use it.
    request_effect_header: ($) =>
      prec(
        4,
        seq(
          "effect",
          field(
            "operation",
            choice(
              $.request_operation_name,
              $.parenthesized,
            ),
          ),
        ),
      ),

    request_operation_name: ($) =>
      prec.right(seq(
        choice($.identifier, $.type_identifier),
        repeat(seq(".", choice($.identifier, $.type_identifier))),
      )),

    request_complete_header: ($) =>
      prec.dynamic(
        1,
        seq(
          "complete",
          field(
            "parameter",
            choice(
              $.identifier,
              $.integer,
              $.parenthesized,
              $.bracketed,
              $.braced,
              $.completion_constructor_pattern,
            ),
          ),
          alias("=>", $.operator),
        ),
      ),

    completion_constructor_pattern: ($) =>
      prec.right(
        seq(
          $.constructor_reference,
          optional(choice(
            $.identifier,
            $.integer,
            $.parenthesized,
            $.bracketed,
            $.braced,
            $.completion_constructor_pattern,
          )),
        ),
      ),

    binding_annotation: ($) =>
      seq(
        alias(":", $.separator),
        repeat1(choice(
          $.identifier,
          $.type_identifier,
          $.integer,
          $.char_literal,
          $.text_literal,
          $.parenthesized,
          $.bracketed,
          $.array,
          $.packed_array,
          $.seq_array,
          $.view_array,
          $.braced,
          $.member,
          alias("->", $.operator),
          alias("!", $.operator),
          alias("|", $.operator),
          alias("..=", $.operator),
          alias("..<", $.operator),
          alias("..", $.operator),
        )),
      ),

    // Highlight the contextual clause without treating `where` as a global
    // keyword: `const where` and `func where =>` remain ordinary identifiers.
    where_clause: ($) => prec(4, seq("where", $.braced)),
    contract_header: ($) => prec(4, seq("is", choice("contract", "trait"), "=")),
    opaque_header: ($) => prec(4, seq("is", "opaque", "=")),
    implementation_header: ($) =>
      prec(
        4,
        seq(
          optional(alias("pub", $.pub_modifier)),
          "impl",
          field("name", $.type_identifier),
          optional($._type_parameter),
          repeat(seq("=>", "type", $._type_parameter)),
          alias(":", $.separator),
        ),
      ),

    type_header: ($) =>
      prec.right(
        2,
        seq(
          optional(alias("pub", $.pub_modifier)),
          choice("type", "data"),
          field("name", $.type_identifier),
          optional(field("parameter", $._type_parameter)),
        ),
      ),

    curried_type_header: ($) =>
      prec(1, seq("=>", "type", field("parameter", $._type_parameter))),

    _type_parameter: ($) =>
      choice(
        alias($.identifier, $.type_parameter),
        $.type_parameter_tuple,
        $.type_parameter_array,
        $.type_parameter_record,
      ),

    type_parameter_tuple: ($) =>
      seq("(", commaSeparated($._type_parameter), ")"),
    type_parameter_array: ($) =>
      seq("[", commaSeparated($._type_parameter), "]"),
    type_parameter_record: ($) =>
      seq(
        "{",
        commaSeparated(choice(
          $.type_parameter_field,
          alias($.identifier, $.type_parameter),
        )),
        "}",
      ),
    type_parameter_field: ($) =>
      seq(field("name", $.identifier), ":", $._type_parameter),

    forward_break: (_) =>
      seq(choice("return", "break"), alias(token(/\$[ \t]+/), "$")),

    constructor_marker: (_) => prec(-1, "$"),
    staging_marker: (_) =>
      token(prec(3, choice("#run", "#do", "#for", "#if", "#else", "#fields", "#variants"))),
    constructor_reference: ($) =>
      prec.right(
        2,
        seq(
          $.constructor_marker,
          repeat(seq(
            field(
              "qualifier",
              choice(
                alias(token.immediate(/[a-z_][A-Za-z_0-9]*/), $.identifier),
                alias($._constructor_type_identifier, $.type_identifier),
              ),
            ),
            token.immediate("."),
          )),
          field(
            "name",
            alias($._constructor_type_identifier, $.type_identifier),
          ),
        ),
      ),

    _constructor_type_identifier: (_) => token.immediate(/[A-Z][A-Za-z_0-9]*/),

    declaration_tag: ($) =>
      seq(
        "@",
        "[",
        optional(field("callee", $.tag_callee)),
        repeat($._syntax),
        "]",
      ),
    tag_callee: ($) =>
      prec.right(
        3,
        seq(
          choice($.identifier, $.type_identifier),
          repeat(seq(".", choice($.identifier, $.type_identifier))),
        ),
      ),

    parenthesized: ($) => seq("(", repeat($._syntax), ")"),
    bracketed: ($) => seq("[", repeat($._syntax), "]"),
    array: ($) => prec(2, seq("#", "[", repeat($._syntax), "]")),
    packed_array: ($) =>
      prec(
        3,
        seq(
          alias("%", $.packed_marker),
          alias(token.immediate("["), "["),
          repeat($._syntax),
          "]",
        ),
      ),
    seq_array: ($) =>
      prec(
        3,
        seq(
          alias("~", $.seq_marker),
          alias(token.immediate("["), "["),
          repeat($._syntax),
          "]",
        ),
      ),
    view_array: ($) =>
      prec(
        3,
        seq(
          alias("&", $.view_marker),
          alias(token.immediate("["), "["),
          repeat($._syntax),
          "]",
        ),
      ),
    spread: (_) => "...",
    braced: ($) => seq("{", repeat(choice($.record_field, $._syntax)), "}"),
    record_field: ($) => prec(1, seq(field("name", $.identifier), ":")),
    reflected_member: ($) => prec(2, seq(".", $.parenthesized)),
    method_call: ($) =>
      prec(2, seq(".", field("name", $.identifier), $.parenthesized)),
    member: ($) =>
      seq(
        ".",
        field("name", choice($.identifier, $.type_identifier, $.integer)),
      ),

    byte_string_literal: ($) =>
      seq(
        'b"',
        repeat(choice(
          $.text_fragment,
          $.byte_escape_sequence,
        )),
        '"',
      ),
    byte_escape_sequence: (_) =>
      token.immediate(/\\([ntr0"\\]|x[0-9A-Fa-f]{2})/),
    string_pattern: ($) =>
      seq(
        '$"',
        repeat(choice(
          $.string_pattern_text,
          $.string_pattern_escape,
          $.string_capture,
          $.string_interpolation,
          $.escape_sequence,
        )),
        token.immediate('"'),
      ),
    string_pattern_text: (_) => token.immediate(/[^"\\{}\r\n]+/),
    string_pattern_escape: (_) => token.immediate(choice("{{", "}}")),
    string_capture: ($) =>
      prec(
        2,
        seq(
          token.immediate("{"),
          field("name", alias(token.immediate(/[a-z_][A-Za-z0-9_]*/), $.identifier)),
          token.immediate("}"),
        ),
      ),
    string_interpolation: ($) =>
      prec(
        1,
        seq(
          token.immediate("{"),
          repeat($._syntax),
          "}",
        ),
      ),
    char_literal: (_) =>
      token(/'([^'\\\r\n]|\\(['"\\nrt0]|x[0-9A-Fa-f]{2}))'/),

    text_literal: ($) =>
      seq(
        '"',
        repeat(choice(
          $.text_fragment,
          $.escape_sequence,
        )),
        '"',
      ),
    // Native strings are single-line literals, including any `${...}` text.
    // Keep the accepted escapes in sync with compiler-goose/src/parse/lexer.goose.
    text_fragment: (_) => token.immediate(prec(1, /[^"\\\r\n]+/)),
    escape_sequence: (_) => token.immediate(/\\[ntr"\\]/),

    float: ($) =>
      seq(
        token(
          /[0-9](_?[0-9])*(\.[0-9](_?[0-9])*([eE][+-]?[0-9](_?[0-9])*)?|[eE][+-]?[0-9](_?[0-9])*)/,
        ),
        optional($.numeric_suffix),
      ),
    integer: ($) =>
      seq(
        token(/0[xX][0-9A-Fa-f](_?[0-9A-Fa-f])*|[0-9](_?[0-9])*/),
        optional($.numeric_suffix),
      ),
    numeric_suffix: (_) =>
      token.immediate(/_?(u8|i8|u16|i16|u32|i32|u64|i64|f32|f64)/),
    boolean: (_) => choice("true", "false"),
    self: (_) => "self",
    named_return_target: ($) => seq(
      "return",
      token.immediate("["),
      field("target", choice(
        alias("do", $.return_do_target),
        seq($.identifier, repeat(seq(".", $.identifier))),
      )),
      "]",
    ),
    intrinsic: (_) =>
      token(/@[a-z_][a-z0-9_]*(\.([a-z_][a-z0-9_]*|[A-Z][A-Za-z0-9_]*))*/),
    _identifier: (_) => /[a-z_][A-Za-z0-9_]*/,
    identifier: ($) =>
      choice(
        $._identifier,
        "io",
        "complete",
        "pub",
        "opaque",
        "export",
        "impl",
        "handler",
      ),
    type_identifier: (_) => /[A-Z][A-Za-z0-9_]*/,
    operator: (_) =>
      choice("and", "or", "not", "$", "%", "~", "&", ":=", "=>", "..=", "..<", "..", /[+\-*\/%=!<>|&^~?$]+/),
    separator: (_) => choice(":", ",", ";"),
    keyword: (_) =>
      choice(
        "catch",
        "finally",
        "abort",
        "import",
        "as",
        "data",
        "type",
        "is",
        "effect",
        "use",
        "rec",
        "do",
        "produce",
        "fork",
        "region",
        "own",
        "return",
        "yield",
        "if",
        "then",
        "else",
        "case",
        "of",
        "for",
        "while",
        "in",
        "break",
        "continue",
        "test",
      ),
    comment: (_) => token(/\/\/[^\r\n]*/),
  },
});

function commaSeparated(rule) {
  return optional(seq(rule, repeat(seq(",", rule)), optional(",")));
}
