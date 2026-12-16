#![forbid(unsafe_code)]

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

#[derive(Clone, Debug, PartialEq)]
pub enum JsonValue {
    Null,
    Bool(bool),
    Number(f64),
    Str(String),
    Array(Vec<JsonValue>),
    Object(BTreeMap<String, JsonValue>),
}

impl From<&str> for JsonValue {
    fn from(value: &str) -> Self {
        Self::Str(value.into())
    }
}

impl From<String> for JsonValue {
    fn from(value: String) -> Self {
        Self::Str(value)
    }
}

impl From<u64> for JsonValue {
    fn from(value: u64) -> Self {
        Self::Number(value as f64)
    }
}

impl JsonValue {
    pub fn as_object(&self) -> Option<&BTreeMap<String, JsonValue>> {
        match self {
            JsonValue::Object(m) => Some(m),
            _ => None,
        }
    }

    pub fn as_array(&self) -> Option<&[JsonValue]> {
        match self {
            JsonValue::Array(a) => Some(a),
            _ => None,
        }
    }

    pub fn as_str(&self) -> Option<&str> {
        match self {
            JsonValue::Str(s) => Some(s),
            _ => None,
        }
    }

    pub fn as_u64(&self) -> Option<u64> {
        match self {
            JsonValue::Number(n) if *n >= 0.0 && *n < u64::MAX as f64 && n.fract() == 0.0 => {
                Some(*n as u64)
            }
            _ => None,
        }
    }

    pub fn as_bool(&self) -> Option<bool> {
        match self {
            Self::Bool(value) => Some(*value),
            _ => None,
        }
    }

    pub fn to_json(&self) -> String {
        let mut text = String::new();
        self.write_json(&mut text);
        text
    }

    fn write_json(&self, out: &mut String) {
        use std::fmt::Write as _;
        match self {
            Self::Null => out.push_str("null"),
            Self::Bool(value) => {
                let _ = write!(out, "{value}");
            }
            Self::Number(value) if value.is_finite() => {
                let _ = write!(out, "{value}");
            }
            Self::Number(_) => out.push_str("null"),
            Self::Str(value) => out.push_str(&json_escape(value)),
            Self::Array(items) => {
                out.push('[');
                for (i, item) in items.iter().enumerate() {
                    if i != 0 {
                        out.push(',');
                    }
                    item.write_json(out);
                }
                out.push(']');
            }
            Self::Object(fields) => {
                out.push('{');
                for (i, (key, value)) in fields.iter().enumerate() {
                    if i != 0 {
                        out.push(',');
                    }
                    out.push_str(&json_escape(key));
                    out.push(':');
                    value.write_json(out);
                }
                out.push('}');
            }
        }
    }

    pub fn get(&self, key: &str) -> Option<&JsonValue> {
        self.as_object()?.get(key)
    }
}

pub fn parse_json(input: &str) -> Result<JsonValue, String> {
    let mut p = JsonParser {
        bytes: input.as_bytes(),
        pos: 0,
    };
    p.skip_ws();
    let v = p.parse_value(0)?;
    p.skip_ws();
    if p.pos != p.bytes.len() {
        return Err("trailing characters in JSON".to_string());
    }
    Ok(v)
}

struct JsonParser<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> JsonParser<'a> {
    fn skip_ws(&mut self) {
        while self.pos < self.bytes.len() {
            match self.bytes[self.pos] {
                b' ' | b'\t' | b'\r' | b'\n' => self.pos += 1,
                _ => break,
            }
        }
    }

    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    fn parse_value(&mut self, depth: usize) -> Result<JsonValue, String> {
        if depth > 128 {
            return Err("JSON nesting exceeds 128 levels".into());
        }
        self.skip_ws();
        match self.peek() {
            Some(b'{') => self.parse_object(depth + 1),
            Some(b'[') => self.parse_array(depth + 1),
            Some(b'"') => self.parse_string().map(JsonValue::Str),
            Some(b't') => self.expect_lit(b"true", JsonValue::Bool(true)),
            Some(b'f') => self.expect_lit(b"false", JsonValue::Bool(false)),
            Some(b'n') => self.expect_lit(b"null", JsonValue::Null),
            Some(b'-' | b'0'..=b'9') => self.parse_number(),
            _ => Err(format!("unexpected JSON token at byte {}", self.pos)),
        }
    }

    fn expect_lit(&mut self, lit: &[u8], val: JsonValue) -> Result<JsonValue, String> {
        if self.bytes[self.pos..].starts_with(lit) {
            self.pos += lit.len();
            Ok(val)
        } else {
            Err(format!("invalid JSON literal at byte {}", self.pos))
        }
    }

    fn parse_object(&mut self, depth: usize) -> Result<JsonValue, String> {
        self.pos += 1; // '{'
        let mut map = BTreeMap::new();
        self.skip_ws();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Ok(JsonValue::Object(map));
        }
        loop {
            self.skip_ws();
            let key = self.parse_string()?;
            self.skip_ws();
            if self.peek() != Some(b':') {
                return Err(format!("expected ':' at byte {}", self.pos));
            }
            self.pos += 1;
            let val = self.parse_value(depth)?;
            if map.insert(key, val).is_some() {
                return Err("duplicate JSON object key".into());
            }
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b'}') => {
                    self.pos += 1;
                    return Ok(JsonValue::Object(map));
                }
                _ => return Err(format!("expected ',' or '}}' at byte {}", self.pos)),
            }
        }
    }

    fn parse_array(&mut self, depth: usize) -> Result<JsonValue, String> {
        self.pos += 1; // '['
        let mut items = Vec::new();
        self.skip_ws();
        if self.peek() == Some(b']') {
            self.pos += 1;
            return Ok(JsonValue::Array(items));
        }
        loop {
            items.push(self.parse_value(depth)?);
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b']') => {
                    self.pos += 1;
                    return Ok(JsonValue::Array(items));
                }
                _ => return Err(format!("expected ',' or ']' at byte {}", self.pos)),
            }
        }
    }

    fn parse_string(&mut self) -> Result<String, String> {
        if self.peek() != Some(b'"') {
            return Err(format!("expected '\"' at byte {}", self.pos));
        }
        self.pos += 1;
        let mut out = String::new();
        while self.pos < self.bytes.len() {
            let b = self.bytes[self.pos];
            self.pos += 1;
            if b == b'"' {
                return Ok(out);
            }
            if b == b'\\' {
                if self.pos >= self.bytes.len() {
                    return Err("unterminated escape".to_string());
                }
                let esc = self.bytes[self.pos];
                self.pos += 1;
                match esc {
                    b'"' => out.push('"'),
                    b'\\' => out.push('\\'),
                    b'/' => out.push('/'),
                    b'b' => out.push('\u{0008}'),
                    b'f' => out.push('\u{000c}'),
                    b'n' => out.push('\n'),
                    b'r' => out.push('\r'),
                    b't' => out.push('\t'),
                    b'u' => {
                        if self.pos + 4 > self.bytes.len() {
                            return Err("truncated \\u escape".to_string());
                        }
                        let hex = std::str::from_utf8(&self.bytes[self.pos..self.pos + 4])
                            .map_err(|_| "invalid hex escape".to_string())?;
                        let code = u32::from_str_radix(hex, 16)
                            .map_err(|_| "invalid hex escape".to_string())?;
                        self.pos += 4;
                        if (0xD800..=0xDBFF).contains(&code)
                            && self.pos + 6 <= self.bytes.len()
                            && &self.bytes[self.pos..self.pos + 2] == b"\\u"
                        {
                            let low_hex =
                                std::str::from_utf8(&self.bytes[self.pos + 2..self.pos + 6])
                                    .map_err(|_| "invalid surrogate".to_string())?;
                            let low = u32::from_str_radix(low_hex, 16)
                                .map_err(|_| "invalid surrogate".to_string())?;
                            if (0xDC00..=0xDFFF).contains(&low) {
                                self.pos += 6;
                                let combined = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
                                out.push(
                                    char::from_u32(combined)
                                        .ok_or("invalid JSON surrogate pair")?,
                                );
                                continue;
                            }
                        }
                        out.push(char::from_u32(code).ok_or("unpaired JSON surrogate")?);
                    }
                    _ => return Err(format!("unknown escape \\{}", esc as char)),
                }
            } else if b < 0x20 {
                return Err("unescaped control character in JSON string".into());
            } else if b < 0x80 {
                out.push(b as char);
            } else {
                let start = self.pos - 1;
                let rest = &self.bytes[start..];
                let width = if b & 0xE0 == 0xC0 {
                    2
                } else if b & 0xF0 == 0xE0 {
                    3
                } else if b & 0xF8 == 0xF0 {
                    4
                } else {
                    return Err("invalid UTF-8 in JSON string".to_string());
                };
                if width > rest.len() {
                    return Err("truncated UTF-8 in JSON string".to_string());
                }
                let s = std::str::from_utf8(&rest[..width])
                    .map_err(|_| "invalid UTF-8 in JSON string".to_string())?;
                out.push_str(s);
                self.pos = start + width;
            }
        }
        Err("unterminated JSON string".to_string())
    }

    fn parse_number(&mut self) -> Result<JsonValue, String> {
        let start = self.pos;
        if self.peek() == Some(b'-') {
            self.pos += 1;
        }
        let digits = |parser: &mut Self| {
            let start = parser.pos;
            while parser.peek().is_some_and(|b| b.is_ascii_digit()) {
                parser.pos += 1;
            }
            parser.pos > start
        };
        if self.peek() == Some(b'0') {
            self.pos += 1;
        } else if !digits(self) {
            return Err("invalid JSON number".into());
        }
        if self.peek() == Some(b'.') {
            self.pos += 1;
            if !digits(self) {
                return Err("invalid JSON fractional part".into());
            }
        }
        if matches!(self.peek(), Some(b'e' | b'E')) {
            self.pos += 1;
            if matches!(self.peek(), Some(b'+' | b'-')) {
                self.pos += 1;
            }
            if !digits(self) {
                return Err("invalid JSON exponent".into());
            }
        }
        let s = std::str::from_utf8(&self.bytes[start..self.pos])
            .map_err(|_| "invalid number".to_string())?;
        let n = s
            .parse::<f64>()
            .map_err(|_| format!("invalid JSON number `{s}`"))?;
        Ok(JsonValue::Number(n))
    }
}

pub fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

#[derive(Clone, Debug)]
pub struct RawDiagnostic {
    pub raw: JsonValue,
    pub code: String,
    pub filename: String,
    pub start: usize,
    pub end: usize,
    pub message: String,
}

pub fn parse_compiler_diagnostics(stdout: &str) -> Vec<RawDiagnostic> {
    let mut out = Vec::new();
    for line in stdout.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Ok(val) = parse_json(trimmed)
            && val.get("kind").and_then(|v| v.as_str()) == Some("diagnostic")
        {
            let code = val
                .get("code")
                .and_then(|v| v.as_str())
                .unwrap_or("error")
                .to_string();
            let filename = val
                .get("filename")
                .and_then(|v| v.as_str())
                .unwrap_or("<input>")
                .to_string();
            let start = val.get("start").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
            let end = val
                .get("end")
                .and_then(|v| v.as_u64())
                .unwrap_or(start as u64) as usize;
            let message = val
                .get("message")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            out.push(RawDiagnostic {
                raw: val,
                code,
                filename,
                start,
                end,
                message,
            });
        }
    }
    out
}

/// Handbook topics and the raw compiler codes they explain.
pub const DIAGNOSTIC_CATALOG: &[(&str, &[&str])] = &[
    (
        "SYNTAX_ERROR",
        &[
            "GPU_FRONTEND_SYNTAX_ERROR",
            "syntax",
            "syntax_error",
            "expected_token",
            "expected_expression",
            "expected_type",
            "expected_pattern",
            "unexpected_token",
            "invalid_literal",
            "private_marker",
        ],
    ),
    ("UNMATCHED_DELIMITER", &["GPU_FRONTEND_MALFORMED_DELIMITER"]),
    (
        "LEXICAL_ERROR",
        &[
            "GPU_FRONTEND_LEXICAL_ERROR",
            "lexical_error",
            "LEX_UNEXPECTED_CHARACTER",
            "unterminated_string",
            "unterminated_comment",
            "GPU_FRONTEND_UNTERMINATED_STRING",
            "GPU_FRONTEND_UNTERMINATED_COMMENT",
            "integer_range",
            "float_range",
            "float_literal",
            "invalid_utf8",
            "string_literal",
            "string_escape",
            "reserved_layout",
            "reserved_selector_marker",
            "reserved_import_marker",
            "reserved_clause_marker",
            "layout_tab",
            "layout_indent",
            "layout_suite",
            "layout_dedent",
        ],
    ),
    ("UNSUPPORTED_EXPRESSION", &["unsupported_expression"]),
    ("UNKNOWN_VALUE", &["unknown_value", "unknown_name"]),
    ("MISSING_MEMBER", &["missing_member"]),
    (
        "UNKNOWN_RECORD_FIELD",
        &[
            "unknown_record_field",
            "missing_field",
            "unknown_field",
            "missing_record_field",
            "record_constructor",
        ],
    ),
    (
        "AMBIGUOUS_MEMBER",
        &[
            "ambiguous_member",
            "ambiguous_operator",
            "ambiguous_associated",
            "ambiguous_qualified",
            "ambiguous_state",
            "missing_associated",
        ],
    ),
    (
        "MISSING_IMPLEMENTATION",
        &[
            "missing_implementation",
            "incompatible_implementation",
            "undetermined_implementation",
            "orphan_implementation",
            "overlapping_implementation",
            "recursive_evidence",
            "recursive_associated_type",
            "associated_limit",
            "missing_type_member",
            "associated_arity",
            "missing_predicate",
        ],
    ),
    (
        "UNKNOWN_CONSTRUCTOR",
        &[
            "unknown_constructor",
            "constructor_marker",
            "constructor_arity",
            "recursive_tag",
        ],
    ),
    ("TYPE_MISMATCH", &["type_mismatch"]),
    ("UNSUPPORTED_TYPE", &["unsupported_type", "unresolved_type"]),
    (
        "INFINITE_TYPE",
        &[
            "infinite_type",
            "type_arity",
            "type_parameter",
            "type_argument",
            "duplicate_type_parameter",
            "duplicate_type_field",
            "recursive_type_alias",
            "recursive_contract",
            "contract_arity",
            "annotation_kind_mismatch",
            "invalid_annotation",
            "skolem_escape",
            "rank_mismatch",
            "higher_rank_constraint",
            "invalid_constraint",
            "package_expected",
            "package_witness_mismatch",
            "package_escape",
        ],
    ),
    ("SPENT_VALUE", &["spent_value", "use_after_move"]),
    ("ALIASED_UPDATE", &["aliased_update", "borrow_conflict"]),
    ("OWN_ARGUMENT", &["own_argument"]),
    ("RESULT_NOT_OWNED", &["result_not_owned"]),
    ("PARALLEL_MUTABLE_CAPTURE", &["parallel_mutable_capture"]),
    ("DEPENDENT_LAZY_USE", &["dependent_lazy_use"]),
    ("ENTRY_TYPE", &["entry_type"]),
    (
        "EFFECT_MISMATCH",
        &[
            "effect_mismatch",
            "const_effect",
            "let_effect",
            "initializer_effect",
        ],
    ),
    (
        "SEALED_EFFECT",
        &[
            "sealed_effect",
            "unknown_effect",
            "effect_arity",
            "effect_family",
            "effect_member",
            "invalid_effect_annotation",
            "infinite_effect",
            "operation_signature",
            "operation_target",
            "invalid_provider",
            "invalid_state_provider",
            "resolver_required",
            "type_constructor_required",
            "effect_identity_scope",
            "capability_escape",
            "open_effect_descriptor",
            "unsupported_polymorphic_effect_label",
        ],
    ),
    (
        "KERNEL_EFFECTFUL",
        &[
            "kernel_effectful",
            "spark_effectful",
            "spark_capture",
            "spark_generator",
        ],
    ),
    (
        "KERNEL_TYPE",
        &["kernel_type", "kernel_callable", "simd_lane_literal"],
    ),
    ("NO_ENTRY", &["no_entry", "entry_let_type", "entry_module"]),
    (
        "NON_EXHAUSTIVE_MATCH",
        &["non_exhaustive_match", "refutable_pattern"],
    ),
    (
        "FUNCTION_RETURN_REQUIRED",
        &[
            "function_return_required",
            "invalid_return",
            "return_outside_function",
        ],
    ),
    (
        "DUPLICATE_NAME",
        &[
            "duplicate_name",
            "duplicate_field",
            "duplicate_record_field",
            "duplicate_pattern_binding",
        ],
    ),
    ("UNKNOWN_REBINDING", &["unknown_rebinding"]),
    (
        "PRIVATE_ACCESS",
        &[
            "private_access",
            "private_identity_escape",
            "abstract_representation_access",
            "descriptor_private",
            "std_only_intrinsic",
        ],
    ),
    (
        "CONTROL_FLOW_ERROR",
        &[
            "break_scope",
            "continue_scope",
            "unreachable_statement",
            "non_exiting_fallback",
            "return_outside_block",
            "return_across_continuation",
            "case_arm_return",
            "guard_fallthrough",
            "dead_rebinding",
            "call_arity",
            "intrinsic_arity",
            "unknown_intrinsic",
            "function_target",
            "literal_required",
            "pattern_arity",
            "pattern_bindings",
            "value_pattern_type",
            "alternative_bindings",
            "product_arity",
            "product_index",
            "product_index_literal",
            "unknown_product_shape",
        ],
    ),
    (
        "STORAGE_ERROR",
        &[
            "storage_unsupported",
            "storage_borrow_conflict",
            "storage_escape",
            "ownership_unproved",
            "collector_free_unproved",
            "own_parameter",
            "own_function_value",
            "lent_result_value",
            "kept_value",
            "duplicate_owner",
            "borrow_escape",
            "once_reused",
            "multiplicity_unknown",
            "cleanup_not_safe",
            "usage_evidence_mismatch",
            "usage_analysis_limit",
        ],
    ),
    (
        "COMPTIME_ERROR",
        &[
            "const_panic",
            "const_runtime_dependency",
            "cycle",
            "initialization_cycle",
            "constant_fuel",
            "constant_recursion",
            "constant_expression",
            "integer_divide_by_zero",
            "array_bounds",
            "backend_const_only",
            "stage_unavailable",
            "code_shape_mismatch",
            "cross_stage_authority",
            "staging_budget",
            "generated_binding_escape",
        ],
    ),
    (
        "IMPORT_ERROR",
        &[
            "import_path",
            "missing_file",
            "import_cycle",
            "duplicate_alias",
            "invalid_alias",
            "invalid_prelude",
            "unknown_export",
            "module_loader_required",
            "dependency_failed",
            "source_validation",
            "resolution_budget",
            "declaration_modifier",
            "unknown_modifier",
            "unsupported_attribute",
        ],
    ),
    ("ASSET_IMPORT", &["asset_import"]),
    (
        "IO_ERROR",
        &[
            "Io",
            "io_error",
            "source_limit",
            "file_limit",
            "backend_limit",
            "inference_budget",
            "nesting_limit",
            "table_limit",
            "complexity",
        ],
    ),
    ("TYPED_HOLE", &["typed_hole"]),
    (
        "UNSUPPORTED",
        &[
            "unsupported",
            "unchecked",
            "unresolved_binding",
            "invalid_call",
            "invalid_operator",
            "unknown_operator",
            "operator_associativity",
            "operator_header_order",
            "operator_precedence",
            "duplicate_operator",
            "unsupported_prefix",
            "semantic",
            "invalid_numeric_proof",
            "unbound_alias_row",
            "requests_scope",
            "yield_scope",
        ],
    ),
];

pub fn diagnostic_topic(raw: &str) -> Option<&'static str> {
    let raw = raw.trim();
    DIAGNOSTIC_CATALOG
        .iter()
        .find_map(|(topic, codes)| {
            (topic.eq_ignore_ascii_case(raw)
                || codes.iter().any(|code| code.eq_ignore_ascii_case(raw)))
            .then_some(*topic)
        })
        .or_else(|| {
            let canonical = canonical_code(raw);
            DIAGNOSTIC_CATALOG
                .iter()
                .find_map(|(topic, _)| (*topic == canonical).then_some(*topic))
        })
}

pub fn canonical_code(raw: &str) -> String {
    match raw {
        "spent_value" | "use_after_move" | "used_after_move" => "SPENT_VALUE".to_string(),
        "aliased_update" | "borrowed_mutation" => "ALIASED_UPDATE".to_string(),
        "own_argument" => "OWN_ARGUMENT".to_string(),
        "result_not_owned" => "RESULT_NOT_OWNED".to_string(),
        "parallel_mutable_capture" => "PARALLEL_MUTABLE_CAPTURE".to_string(),
        "dependent_lazy_use" => "DEPENDENT_LAZY_USE".to_string(),
        "type_mismatch" => "TYPE_MISMATCH".to_string(),
        "unknown_name" | "unknown_value" | "unbound_identifier" => "UNKNOWN_VALUE".to_string(),
        "missing_member" | "unknown_member" => "MISSING_MEMBER".to_string(),
        "unknown_record_field" | "missing_record_field" => "UNKNOWN_RECORD_FIELD".to_string(),
        "GPU_FRONTEND_SYNTAX_ERROR" | "syntax" | "syntax_error" | "unexpected_token" => {
            "SYNTAX_ERROR".to_string()
        }
        "GPU_FRONTEND_MALFORMED_DELIMITER" | "unmatched_delimiter" => {
            "UNMATCHED_DELIMITER".to_string()
        }
        "GPU_FRONTEND_LEXICAL_ERROR"
        | "GPU_FRONTEND_UNTERMINATED_STRING"
        | "GPU_FRONTEND_UNTERMINATED_COMMENT"
        | "lexical_error" => "LEXICAL_ERROR".to_string(),
        "effect_mismatch" | "unhandled_effect" => "EFFECT_MISMATCH".to_string(),
        "non_exhaustive_match" => "NON_EXHAUSTIVE_MATCH".to_string(),
        "entry_type" | "entry_let_type" => "ENTRY_TYPE".to_string(),
        "no_entry" => "NO_ENTRY".to_string(),
        other => other.to_ascii_uppercase(),
    }
}

pub fn byte_to_line_col(source: &str, byte_offset: usize) -> (usize, usize, usize, usize) {
    let bytes = source.as_bytes();
    let clamped = byte_offset.min(bytes.len());
    let mut line = 1usize;
    let mut line_start = 0usize;
    for (i, &b) in bytes[..clamped].iter().enumerate() {
        if b == b'\n' {
            line += 1;
            line_start = i + 1;
        }
    }
    let mut line_end = clamped;
    while line_end < bytes.len() && bytes[line_end] != b'\n' {
        line_end += 1;
    }
    let prefix = String::from_utf8_lossy(&bytes[line_start..clamped]);
    let col = prefix.chars().count() + 1;
    (line, col, line_start, line_end)
}

pub fn format_diagnostics(diags: &[RawDiagnostic]) -> String {
    let mut blocks = Vec::with_capacity(diags.len());
    for d in diags {
        let code = canonical_code(&d.code);
        let mut lines = vec![format!("[{code}] {}", d.message)];
        if let Some(source) =
            diagnostic_source(&d.raw).or_else(|| fs::read_to_string(Path::new(&d.filename)).ok())
        {
            let (line, col, line_start, line_end) = byte_to_line_col(&source, d.start);
            lines.push(format!("at {}:{line}:{col}", d.filename));
            let line_text = source
                .get(line_start..line_end)
                .unwrap_or("")
                .trim_end_matches('\r');
            let line_num = line.to_string();
            let pad = " ".repeat(line_num.len());
            lines.push(format!(" {line_num} | {line_text}"));
            let span_end = d.end.max(d.start + 1).min(line_end.max(d.start + 1));
            let span_chars = source
                .get(d.start.min(line_end)..span_end.min(source.len()))
                .map(|s| s.chars().count())
                .unwrap_or(1)
                .max(1);
            let carets = format!(
                "{}{}",
                " ".repeat(col.saturating_sub(1)),
                "^".repeat(span_chars)
            );
            lines.push(format!(" {pad} | {carets}"));
        } else {
            lines.push(format!("at {}:{}-{}", d.filename, d.start, d.end));
        }
        if let Some(provenance) = d.raw.get("provenance")
            && let (Some(input), Some(generator), Some(stage), Some(phase)) = (
                provenance.get("input").and_then(JsonValue::as_str),
                provenance.get("generator").and_then(JsonValue::as_str),
                provenance.get("stage").and_then(JsonValue::as_str),
                provenance.get("phase").and_then(JsonValue::as_str),
            )
        {
            lines.push(format!("from {input} via {generator} ({stage} {phase})"));
        }
        if let Some(enriched) = enrich_diagnostic(&d.raw) {
            if let Some(related) = enriched.get("related").and_then(JsonValue::as_array) {
                for span in related {
                    if let (Some(path), Some(line), Some(col)) = (
                        span.get("filename").and_then(JsonValue::as_str),
                        span.get("line").and_then(JsonValue::as_u64),
                        span.get("col").and_then(JsonValue::as_u64),
                    ) {
                        lines.push(format!("note: related at {path}:{line}:{col}"));
                    }
                }
            }
            if let Some(fix) = enriched.get("fix").and_then(JsonValue::as_str) {
                lines.push(format!("fix: {fix}"));
            }
        }
        lines.push(format!(
            "doc: squid explain {}",
            diagnostic_topic(&d.code).unwrap_or(&code)
        ));
        blocks.push(lines.join("\n"));
    }
    blocks.join("\n\n")
}

pub struct DiagnosticEdit {
    pub title: String,
    pub start: usize,
    pub end: usize,
    pub new_text: String,
}

fn identifier_char(ch: char) -> bool {
    ch.is_alphanumeric() || ch == '_'
}

fn diagnostic_offset(record: &JsonValue, key: &str) -> Option<usize> {
    usize::try_from(record.get(key)?.as_u64()?).ok()
}

fn complete_case(
    details: &JsonValue,
    source: &str,
    start: usize,
    end: usize,
) -> Option<DiagnosticEdit> {
    let arm = diagnostic_offset(details, "last_arm")?;
    let columns = diagnostic_offset(details, "columns")?;
    if arm < start || arm >= end || columns == 0 || columns > end - arm {
        return None;
    }
    let arm_line = source.get(..arm)?.rfind('\n').map_or(0, |i| i + 1);
    let indent = source.get(arm_line..arm)?;
    if indent.is_empty() || !indent.bytes().all(|b| matches!(b, b' ' | b'\t')) {
        return None;
    }
    let mut last = arm;
    let mut cursor = arm;
    for line in source.get(arm..end)?.split_inclusive('\n') {
        let trimmed = line.trim();
        if !trimmed.is_empty() && !trimmed.starts_with("//") {
            last = cursor + line.trim_end().len();
        }
        cursor += line.len();
    }
    let line_end = source
        .get(last..)?
        .find('\n')
        .map_or(source.len(), |i| last + i);
    let (offset, newline) = if line_end > 0 && source.as_bytes()[line_end - 1] == b'\r' {
        (line_end - 1, "\r\n")
    } else {
        (line_end, "\n")
    };

    let patterns = details.get("patterns")?.as_str()?;
    let (title, new_text) = if patterns.is_empty() {
        let pattern = format!("x{}", ", _".repeat(columns - 1));
        (
            "Add catch-all arm",
            format!("{newline}{indent}{pattern} => @todo"),
        )
    } else {
        let new_text = patterns
            .lines()
            .map(|pattern| format!("{newline}{indent}{pattern} => @todo"))
            .collect::<String>();
        ("Add missing match arms", new_text)
    };
    Some(DiagnosticEdit {
        title: title.into(),
        start: offset,
        end: offset,
        new_text,
    })
}

pub fn compiler_quick_fix(record: &JsonValue, source: &str) -> Option<DiagnosticEdit> {
    let code = canonical_code(record.get("code")?.as_str()?);
    let start = diagnostic_offset(record, "start")?;
    let mut end = diagnostic_offset(record, "end")?;
    if end == start {
        end += source
            .get(start..)?
            .chars()
            .take_while(|c| identifier_char(*c) || *c == '$')
            .map(char::len_utf8)
            .sum::<usize>();
    }
    let snippet = source.get(start..end)?;
    let edit = |title: &str, start, end, new_text: &str| {
        Some(DiagnosticEdit {
            title: title.into(),
            start,
            end,
            new_text: new_text.into(),
        })
    };
    let origin = || {
        let begin = diagnostic_offset(record, "origin_start")?;
        let end = diagnostic_offset(record, "origin_end")?;
        Some((begin, end, source.get(begin..end)?))
    };
    let subject = || {
        source.get(
            diagnostic_offset(record, "subject_start")?..diagnostic_offset(record, "subject_end")?,
        )
    };
    let origin_kind = record.get("origin_kind").and_then(JsonValue::as_str);
    let name_end = |text: &str, name: &str| {
        if name.is_empty() || !name.chars().all(identifier_char) {
            return None;
        }
        text.match_indices(name).find_map(|(i, _)| {
            let end = i + name.len();
            (!text[..i].ends_with(identifier_char)
                && !text[end..].starts_with(|c| identifier_char(c) || c == '.'))
            .then_some(end)
        })
    };
    match code.as_str() {
        "NON_EXHAUSTIVE_MATCH" => complete_case(record.get("details")?, source, start, end),
        "SYNTAX_ERROR" if snippet == "fn" => {
            let (_, _, _, line_end) = byte_to_line_col(source, start);
            let (signature, _) = source.get(end..line_end)?.split_once("=>")?;
            if signature.contains(['{', ','])
                || signature.split("->").skip(1).any(|s| {
                    s.trim_start()
                        .strip_prefix('(')
                        .and_then(|param| param.split_once(')'))
                        .is_none_or(|(param, _)| !param.is_empty() && !param.contains(':'))
                })
            {
                return None;
            }
            edit("Replace `fn` with `func`", start, end, "func")
        }
        "UNSUPPORTED_EXPRESSION" if snippet.starts_with('[') => {
            edit("Convert to owned array literal `#[...]`", start, start, "#")
        }
        "UNKNOWN_VALUE" | "UNKNOWN_CONSTRUCTOR" => {
            let replacement = if snippet == "None" {
                "$Nothing"
            } else {
                record
                    .get("message")?
                    .as_str()?
                    .split_once("did you mean `")?
                    .1
                    .split_once("`?")?
                    .0
            };
            edit(
                &format!("Replace with `{replacement}`"),
                start,
                end,
                replacement,
            )
        }
        "MISSING_MEMBER" if snippet.ends_with(".len") => {
            let explanation = record.get("details")?.get("explanation")?;
            let receiver = explanation
                .get("candidates")?
                .as_array()?
                .first()?
                .get("operand")?
                .as_str()?;
            if explanation.get("member")?.as_str()? != "len"
                || !["#[", "Array ", "&["]
                    .into_iter()
                    .any(|prefix| receiver.trim_start().starts_with(prefix))
            {
                return None;
            }
            edit("Replace `.len` with `.length`", end - 3, end, "length")
        }
        "SPENT_VALUE" if origin_kind == Some("moved") => {
            let (begin, end, moved) = origin()?;
            if moved.contains('.')
                && moved
                    .split('.')
                    .all(|part| !part.is_empty() && part.chars().all(identifier_char))
                && !moved.ends_with(".copy")
            {
                let (_, _, line_start, _) = byte_to_line_col(source, begin);
                let before = source.get(line_start..begin)?;
                let preceding = before.split_whitespace().next_back().unwrap_or("");
                if before.ends_with([' ', '\t'])
                    && preceding.ends_with(|c| identifier_char(c) || matches!(c, ')' | ']'))
                    && !matches!(
                        preceding,
                        "return"
                            | "break"
                            | "if"
                            | "then"
                            | "else"
                            | "in"
                            | "and"
                            | "or"
                            | "not"
                            | "let"
                            | "const"
                            | "use"
                            | "case"
                            | "of"
                    )
                {
                    return edit(
                        "Pass a copy at the move site",
                        begin,
                        end,
                        &format!("({moved}.copy)"),
                    );
                }
                return edit("Pass a copy at the move site", end, end, ".copy");
            }
            let at = begin + name_end(moved, subject()?)?;
            edit("Pass a copy at the move site", at, at, ".copy")
        }
        "ALIASED_UPDATE" if origin_kind == Some("borrowed") => {
            let (begin, end, borrow) = origin()?;
            let right = borrow.split_once('=')?.1;
            let at = end - right.len() + name_end(right, subject()?)?;
            debug_assert!(at >= begin);
            edit("Snapshot the value at the borrow site", at, at, ".copy")
        }
        "ALIASED_UPDATE" | "OWN_ARGUMENT" if origin_kind == Some("parameter") => {
            let (begin, _, param) = origin()?;
            let (name, ty) = param
                .trim()
                .strip_prefix('(')?
                .strip_suffix(')')?
                .split_once(':')?;
            let ty = ty.trim_start();
            if name.trim().is_empty()
                || !name.trim().chars().all(identifier_char)
                || ty.starts_with("own ")
            {
                return None;
            }
            let (prefix, suffix) = param.split_once(':')?;
            let at = begin + prefix.len() + 1 + suffix.len() - suffix.trim_start().len();
            edit("Mark the parameter as `own`", at, at, "own ")
        }
        "TYPE_MISMATCH" if snippet.starts_with("return ") => {
            let msg = record.get("message")?.as_str()?;
            let ctor = if msg.contains("wrap the value in `$Just (...)`") {
                "$Just"
            } else if msg.contains("wrap the value in `$Ok (...)`") {
                "$Ok"
            } else {
                return None;
            };
            let rest = snippet.strip_prefix("return ")?;
            let leading_ws = rest.len() - rest.trim_start().len();
            let expr = rest.trim();
            if expr.is_empty() || expr.contains('\n') {
                return None;
            }
            let expr_start = start + "return ".len() + leading_ws;
            let expr_end = expr_start + expr.len();
            let wrapped = if expr.chars().all(|c| identifier_char(c) || c == '.') {
                format!("{ctor} {expr}")
            } else {
                format!("{ctor} ({expr})")
            };
            edit(
                &format!("Wrap return value in `{ctor}`"),
                expr_start,
                expr_end,
                &wrapped,
            )
        }
        "RESULT_NOT_OWNED"
            if origin_kind != Some("weakened")
                && !snippet.is_empty()
                && !snippet.ends_with(".copy")
                && !snippet.starts_with("@copy") =>
        {
            let copy = if snippet.chars().all(|c| identifier_char(c) || c == '.') {
                format!("@copy {snippet}")
            } else {
                format!("@copy ({snippet})")
            };
            edit("Return a copy", start, end, &copy)
        }
        _ => None,
    }
}

fn diagnostic_source(record: &JsonValue) -> Option<String> {
    if let Some(source) = record.get("virtual_source").and_then(JsonValue::as_str) {
        return Some(source.into());
    }
    fs::read_to_string(record.get("filename")?.as_str()?).ok()
}

fn diagnostic_span(
    filename: &str,
    source: Option<&str>,
    start: usize,
    end: usize,
    label: &str,
) -> JsonValue {
    let mut fields = BTreeMap::from([
        ("filename".into(), filename.into()),
        ("startByte".into(), (start as u64).into()),
        ("endByte".into(), (end as u64).into()),
        ("label".into(), label.into()),
    ]);
    if let Some(source) = source {
        let (line, col, ..) = byte_to_line_col(source, start);
        let (end_line, end_col, ..) = byte_to_line_col(source, end);
        for (key, value) in [
            ("line", line),
            ("col", col),
            ("endLine", end_line),
            ("endCol", end_col),
        ] {
            fields.insert(key.into(), (value as u64).into());
        }
    }
    JsonValue::Object(fields)
}

pub fn enrich_diagnostic(record: &JsonValue) -> Option<JsonValue> {
    let raw_code = record.get("code")?.as_str()?;
    let code = canonical_code(raw_code);
    let message = record.get("message")?.as_str()?;
    let filename = record.get("filename")?.as_str()?;
    let start = diagnostic_offset(record, "start")?;
    let end = diagnostic_offset(record, "end")?;
    let source = diagnostic_source(record);
    let mut related = Vec::new();
    if let (Some(origin), Some(end)) = (
        diagnostic_offset(record, "origin_start"),
        diagnostic_offset(record, "origin_end"),
    ) && origin < end
    {
        related.push(diagnostic_span(
            filename,
            source.as_deref(),
            origin,
            end,
            record
                .get("origin_kind")
                .and_then(JsonValue::as_str)
                .unwrap_or("origin"),
        ));
    }
    if let Some(location) = record.get("related")
        && let (Some(path), Some(start), Some(end)) = (
            location.get("filename").and_then(JsonValue::as_str),
            diagnostic_offset(location, "start"),
            diagnostic_offset(location, "end"),
        )
    {
        let related_source = if path == filename {
            source.clone()
        } else {
            fs::read_to_string(path).ok()
        };
        related.push(diagnostic_span(
            path,
            related_source.as_deref(),
            start,
            end,
            "related location",
        ));
    }
    let context = record
        .get("details")
        .and_then(|details| details.get("contexts"))
        .and_then(JsonValue::as_array);
    if let Some(contexts) = context {
        for context in contexts {
            if let Some(span) = context.get("span")
                && let (Some(start), Some(end)) = (
                    diagnostic_offset(span, "start"),
                    diagnostic_offset(span, "end"),
                )
                && start < end
            {
                related.push(diagnostic_span(
                    filename,
                    source.as_deref(),
                    start,
                    end,
                    context
                        .get("kind")
                        .and_then(JsonValue::as_str)
                        .unwrap_or("related context"),
                ));
            }
        }
    }
    let scope = source.as_deref().and_then(|text| {
        let mut start = start.min(text.len());
        while !text.is_char_boundary(start) {
            start -= 1;
        }
        let (_, _, _, line_end) = byte_to_line_col(text, start);
        text[..line_end].lines().rev().find_map(|line| {
            let (keyword, rest) = line.split_once(' ')?;
            if !matches!(
                keyword,
                "io" | "func" | "test" | "const" | "type" | "effect"
            ) {
                return None;
            }
            let name = rest
                .trim_start()
                .split(|c: char| c.is_whitespace() || c == '(')
                .next()?;
            (!name.is_empty()).then(|| format!("{keyword} {name}"))
        })
    });
    let repair = source
        .as_deref()
        .and_then(|source| compiler_quick_fix(record, source));
    let fix = repair
        .as_ref()
        .map(|edit| match edit.new_text.as_str() {
            ".copy" => edit.title.clone(),
            text => format!("{} (`{text}`)", edit.title),
        })
        .or_else(|| diagnostic_advice(&code, record, source.as_deref(), start, end));
    let headline = if message.is_empty() {
        record
            .get("actual_token")
            .and_then(JsonValue::as_str)
            .map_or_else(String::new, |token| {
                format!("Unexpected {}", humanize_token(token))
            })
    } else {
        message.to_owned()
    };
    let quick_fixes = repair
        .into_iter()
        .map(|edit| {
            JsonValue::Object(BTreeMap::from([
                ("title".into(), edit.title.into()),
                ("startByte".into(), (edit.start as u64).into()),
                ("endByte".into(), (edit.end as u64).into()),
                ("newText".into(), edit.new_text.into()),
                ("complete".into(), JsonValue::Bool(true)),
            ]))
        })
        .collect();
    let mut enriched = record.as_object()?.clone();
    enriched.extend([
        ("schemaVersion".into(), 1u64.into()),
        ("severity".into(), "error".into()),
        ("canonicalCode".into(), code.clone().into()),
        ("rawCode".into(), raw_code.into()),
        ("headline".into(), headline.into()),
        (
            "scope".into(),
            scope.map_or(JsonValue::Null, JsonValue::from),
        ),
        (
            "primarySpan".into(),
            diagnostic_span(filename, source.as_deref(), start, end, message),
        ),
        ("related".into(), JsonValue::Array(related)),
        ("quickFixes".into(), JsonValue::Array(quick_fixes)),
        ("fix".into(), fix.map_or(JsonValue::Null, JsonValue::from)),
        (
            "docRef".into(),
            format!(
                "squid explain {}",
                diagnostic_topic(raw_code).unwrap_or(&code)
            )
            .into(),
        ),
    ]);
    Some(JsonValue::Object(enriched))
}

pub fn enrich_compiler_output(stdout: &str) -> String {
    let mut output = String::new();
    for line in stdout.split_inclusive('\n') {
        if let Ok(record) = parse_json(line)
            && record.get("kind").and_then(JsonValue::as_str) == Some("diagnostic")
            && let Some(diagnostic) = enrich_diagnostic(&record)
        {
            output.push_str(&diagnostic.to_json());
            if line.ends_with('\n') {
                output.push('\n');
            }
        } else {
            output.push_str(line);
        }
    }
    output
}

pub fn humanize_token(token: &str) -> String {
    match token {
        "fat_arrow" => "'=>'".into(),
        "colon_equal" => "':='".into(),
        "eof" => "end of file".into(),
        other => other
            .strip_prefix("kw_")
            .filter(|word| !word.is_empty())
            .map_or_else(|| other.into(), |word| format!("'{word}'")),
    }
}

pub fn diagnostic_hint(record: &JsonValue, source: &str) -> Option<String> {
    let raw_code = record.get("code")?.as_str()?;
    let code = canonical_code(raw_code);
    let start = diagnostic_offset(record, "start")?;
    let end = diagnostic_offset(record, "end")?;
    diagnostic_advice(&code, record, Some(source), start, end)
}

fn diagnostic_origin_location(record: &JsonValue, source: Option<&str>) -> Option<(usize, String)> {
    let source = source?;
    let start = diagnostic_offset(record, "origin_start")
        .or_else(|| record.get("details").and_then(|d| diagnostic_offset(d, "origin_start")))?;
    let end = diagnostic_offset(record, "origin_end")
        .or_else(|| record.get("details").and_then(|d| diagnostic_offset(d, "origin_end")))?;
    if start >= end || end > source.len() {
        return None;
    }
    let (line, ..) = byte_to_line_col(source, start);
    let raw = source.get(start..end)?.lines().next()?.trim();
    let snippet = if raw.chars().count() > 48 {
        let head: String = raw.chars().take(45).collect();
        format!("{head}...")
    } else {
        raw.to_string()
    };
    Some((line, snippet))
}

fn format_copy_suggestion(expr: &str) -> String {
    if expr.chars().any(char::is_whitespace) {
        format!("@copy ({expr})")
    } else {
        format!("@copy {expr}")
    }
}

fn diagnostic_advice(
    code: &str,
    record: &JsonValue,
    source: Option<&str>,
    start: usize,
    end: usize,
) -> Option<String> {
    let snippet = source
        .and_then(|source| source.get(start..end))
        .unwrap_or("");
    let origin_kind = record
        .get("origin_kind")
        .and_then(JsonValue::as_str)
        .or_else(|| {
            record
                .get("details")
                .and_then(|d| d.get("origin_kind"))
                .and_then(JsonValue::as_str)
        });
    match code {
        "UNKNOWN_VALUE" | "UNSUPPORTED_TYPE" if snippet.trim() == "str" => {
            Some("Use `String` for UTF-8 strings or `Text` for Unicode scalar sequences.".into())
        }
        "UNKNOWN_RECORD_FIELD" => Some("Select a field declared on the record.".into()),
        "MISSING_MEMBER" => {
            let explanation = record.get("details")?.get("explanation")?;
            let operand = explanation.get("candidates")?.as_array()?.first()?.get("operand")?.as_str()?;
            // Inferred method requirements can be discharged at a caller.
            // Its highlighted span may contain only the callee name.
            if let Some(member) = explanation.get("member").and_then(JsonValue::as_str)
                && !snippet.ends_with(&format!(".{member}"))
            {
                return Some(format!("The call requires `.{member}` on `{operand}`. Check the receiver in the called function."));
            }
            let fields: Vec<_> = operand.strip_prefix('{')?.strip_suffix('}')?
                .split(',').filter_map(|field| field.split_once(':').map(|(name, _)| name.trim())).collect();
            (!fields.is_empty()).then(|| format!("Available fields: {}.", fields.join(", ")))
        }
        "KERNEL_EFFECTFUL" => Some("Keep `#kernel` and `#process` pure. Handle effects outside the kernel or process.".into()),
        "ENTRY_TYPE" => Some("Use an ABI-8 scalar or packet such as `#[U32]` at a raw `io` boundary. Use `#kernel` or `#process` for supported structured types.".into()),
        "DEPENDENT_LAZY_USE" => Some("Use strict `use x <- ...` for dependent steps, or read the earlier `<~` binding in a separate statement before starting the next `<~` batch.".into()),
        "OWN_ARGUMENT" | "RESULT_NOT_OWNED" if origin_kind == Some("weakened") => {
            let tail = if code == "RESULT_NOT_OWNED" {
                "or return a deep copy."
            } else {
                "or pass a copy."
            };
            match diagnostic_origin_location(record, source) {
                Some((line, origin_snippet)) if !origin_snippet.is_empty() => Some(format!(
                    "Container lost deep ownership when storing shared value `{origin_snippet}` at line {line}; copy it there (`{}`) {tail}",
                    format_copy_suggestion(&origin_snippet)
                )),
                Some((line, _)) => Some(format!(
                    "Container lost deep ownership when storing a shared element at line {line}; copy the element there {tail}"
                )),
                None => Some(format!(
                    "Container has shell-only ownership because it holds shared elements; copy elements where they are stored {tail}"
                )),
            }
        }
        "OWN_ARGUMENT" if origin_kind == Some("borrowed") => {
            match diagnostic_origin_location(record, source) {
                Some((line, origin_snippet)) if !origin_snippet.is_empty() => Some(format!(
                    "Value is borrowed at line {line} (`{origin_snippet}`); finish using the borrow first or pass a copy."
                )),
                Some((line, _)) => Some(format!(
                    "Value is borrowed at line {line}; finish using the borrow first or pass a copy."
                )),
                None => Some("Value is currently borrowed; finish using the borrow first or pass a copy.".into()),
            }
        }
        "OWN_ARGUMENT" if origin_kind == Some("aliased") => {
            match diagnostic_origin_location(record, source) {
                Some((line, origin_snippet)) if !origin_snippet.is_empty() => Some(format!(
                    "Value was aliased at line {line} (`{origin_snippet}`); pass a copy at the alias site or here."
                )),
                Some((line, _)) => Some(format!(
                    "Value was aliased at line {line}; pass a copy at the alias site or here."
                )),
                None => Some("Value is aliased; pass a copy at the alias site or here.".into()),
            }
        }
        "OWN_ARGUMENT" if origin_kind == Some("parameter") => {
            match diagnostic_origin_location(record, source) {
                Some((line, origin_snippet)) if !origin_snippet.is_empty() => Some(format!(
                    "Parameter `{origin_snippet}` at line {line} is borrowed; mark it `own` or pass a copy."
                )),
                Some((line, _)) => Some(format!(
                    "Parameter at line {line} is borrowed; mark it `own` or pass a copy."
                )),
                None => Some("Parameter is borrowed; mark it `own` or pass a copy.".into()),
            }
        }
        "ALIASED_UPDATE" if origin_kind == Some("aliased")
            || record.get("message").and_then(JsonValue::as_str).is_some_and(|s| s.contains("handler")) => {
            Some("Avoid sharing or capturing the updated value in a `handler`. Copy it before entering or thread the state explicitly.".into())
        }
        _ => None,
    }
}
