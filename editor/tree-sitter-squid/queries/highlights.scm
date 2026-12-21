["import" "from" "as"] @keyword.control.import
(export_declaration "export" @keyword.control.import)
["data" "type" "is" "effect" "const" "let" "use"] @keyword.storage.type
[(kernel_modifier) (process_modifier)] @keyword.storage.modifier
(entry_kernel_function_header (pub_modifier) @keyword.storage.modifier)
(entry_kernel_binding (pub_modifier) @keyword.storage.modifier)
(entry_process_binding (pub_modifier) @keyword.storage.modifier)
(pub_modifier) @variable
(io_modifier) @variable
((io_function_header
    (io_modifier) @keyword.storage.modifier) @_io_function
  (#match? @_io_function "^(pub[ \t]+)?io[ \t]+"))
((io_function_header
    (pub_modifier) @keyword.storage.modifier) @_io_pub_function
  (#match? @_io_pub_function "^pub[ \t]+io[ \t]+"))
((entry_binding
    (io_modifier) @keyword.storage.modifier) @_io_binding
  (#match? @_io_binding "^io[ \t]+(const|let)"))
(entry_binding (binding_keyword) @keyword.storage.type)
((named_function_header
    (pub_modifier) @keyword.storage.modifier) @_named_function
  (#match? @_named_function "^(pub[ \t]+)?func"))
"func" @keyword.function
((pub_binding (pub_modifier) @keyword.storage.modifier) @_pub
  (#match? @_pub "^pub[ \t]+(io[ \t]+)?(const|let)"))
((pub_effect_header (pub_modifier) @keyword.storage.modifier) @_pub_effect
  (#match? @_pub_effect "^pub[ \t]+effect"))
((type_header . (pub_modifier) @keyword.storage.modifier) @_pub_type
  (#match? @_pub_type "^pub[ \t]+(type|data)"))
(where_clause "where" @keyword.control)
(contract_header ["contract" "trait"] @keyword.storage.type)
(opaque_header "opaque" @keyword.storage.type)
(implementation_header "impl" @keyword.storage.type)
(implementation_header (pub_modifier) @keyword.storage.modifier)
["rec" "own"] @keyword.storage.modifier
["if" "then" "else" "case" "of"] @keyword.control.conditional
["for" "while" "in" "continue"] @keyword.control.repeat
(ever_loop "ever" @keyword.control.repeat)
["return" "break" "yield"] @keyword.control.return
(request_complete_header "complete" @keyword.control)
(handler_header "handler" @keyword.storage.type)
["catch" "finally"] @keyword.control
"abort" @keyword.control.return
["do" "produce" "fork" "region" "test"] @keyword.control

(self) @variable.builtin
(intrinsic) @function.builtin
(boolean) @constant.builtin.boolean
(type_identifier) @type
(type_parameter) @type.parameter
(identifier) @variable
(labeled_produce label: (identifier) @label)
(labeled_for label: (identifier) @label)
(labeled_while label: (identifier) @label)
(labeled_jump label: (identifier) @label)
(named_return_target target: (return_do_target) @keyword.control)
(named_return_target target: (identifier) @function)
((intrinsic) @keyword.control.return (#eq? @keyword.control.return "@panic"))
(binding_annotation (identifier) @keyword.control
  (#eq? @keyword.control "where"))
(integer) @constant.numeric.integer
(float) @constant.numeric.float
(numeric_suffix) @type.builtin
(operator) @operator
["=" "=>" "->"] @operator
[(separator) ":" ","] @punctuation.delimiter
(comment) @comment
"." @punctuation.delimiter
["(" ")" "[" "]" "{" "}"] @punctuation.bracket

(function_binding name: (identifier) @function)
(entry_kernel_function_header name: (identifier) @function)
(entry_kernel_function_header parameter: (identifier) @variable.parameter)
(entry_kernel_function_header parameter: (parenthesized . (identifier) @variable.parameter))
(entry_kernel_function_header parameter: (parenthesized . (keyword "own") . (identifier) @variable.parameter))
(io_function_header name: (identifier) @function)
(io_function_header parameter: (identifier) @variable.parameter)
(io_function_header parameter: (parenthesized . (identifier) @variable.parameter))
(io_function_header parameter: (parenthesized . (keyword "own") . (identifier) @variable.parameter))
(named_function_header name: (identifier) @function)
(named_function_header parameter: (identifier) @variable.parameter)
(named_function_header parameter: (parenthesized . (identifier) @variable.parameter))
(named_function_header parameter: (parenthesized . (keyword "own") . (identifier) @variable.parameter))
(qualified_function_name name: (identifier) @function)
(qualified_function_name owner: (identifier) @namespace)
(operator_name symbol: (operator) @operator)
(backtick_operator "`" @punctuation.delimiter)
(backtick_operator name: (identifier) @function)
(lambda_header parameter: (identifier) @variable.parameter)
(request_complete_header parameter: (identifier) @variable.parameter)
(completion_constructor_pattern (identifier) @variable.parameter)
(lambda_header parameter: (parenthesized . (identifier) @variable.parameter))
(lambda_header parameter: (parenthesized . (keyword "own") . (identifier) @variable.parameter))
(record_field name: (identifier) @variable.other.member)
(type_parameter_field name: (identifier) @variable.other.member)
(member name: (_) @variable.other.member)
(method_call name: (identifier) @function.method)
(declaration_tag callee: (tag_callee (identifier) @attribute))
(declaration_tag callee: (tag_callee (type_identifier) @attribute))
["#" "@"] @punctuation.special
(spread) @operator
(forward_break "$" @punctuation.special)

(byte_string_literal "b\"" @string)
(byte_string_literal "\"" @string)
(byte_escape_sequence) @constant.character.escape
(string_pattern "$\"" @string)
(string_pattern "\"" @string)
(string_pattern_text) @string
(string_pattern_escape) @constant.character.escape
(string_capture ["{" "}"] @punctuation.special)
(string_capture name: (identifier) @variable)
(string_interpolation ["{" "}"] @punctuation.special)
(char_literal) @constant.character
(text_literal "\"" @string)
(text_fragment) @string
(escape_sequence) @constant.character.escape

(constructor_marker) @punctuation.special
(packed_marker) @punctuation.special
(seq_marker) @punctuation.special
(view_marker) @punctuation.special
(staging_marker) @keyword.directive
(constructor_reference qualifier: (_) @namespace)
(constructor_reference name: (type_identifier) @constructor)

; The name in `do try:` may still refer to a monad.
((identifier) @keyword.control . (separator) @_colon
  (#eq? @keyword.control "try")
  (#eq? @_colon ":"))
((keyword "do") . (identifier) @variable (#eq? @variable "try"))
