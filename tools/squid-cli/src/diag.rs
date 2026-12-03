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
                                    char::from_u32(combined).unwrap_or(char::REPLACEMENT_CHARACTER),
                                );
                                continue;
                            }
                        }
                        out.push(char::from_u32(code).unwrap_or(char::REPLACEMENT_CHARACTER));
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
        while let Some(b) = self.peek() {
            if matches!(b, b'0'..=b'9' | b'.' | b'e' | b'E' | b'+' | b'-') {
                self.pos += 1;
            } else {
                break;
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

pub fn canonical_code(raw: &str) -> String {
    match raw {
        "spent_value" | "used_after_move" => "SPENT_VALUE".to_string(),
        "aliased_update" | "borrowed_mutation" => "ALIASED_UPDATE".to_string(),
        "own_argument" => "OWN_ARGUMENT".to_string(),
        "result_not_owned" => "RESULT_NOT_OWNED".to_string(),
        "parallel_mutable_capture" => "PARALLEL_MUTABLE_CAPTURE".to_string(),
        "type_mismatch" => "TYPE_MISMATCH".to_string(),
        "unknown_value" | "unbound_identifier" => "UNKNOWN_VALUE".to_string(),
        "missing_member" | "unknown_member" => "MISSING_MEMBER".to_string(),
        "unknown_record_field" | "missing_record_field" => "UNKNOWN_RECORD_FIELD".to_string(),
        "syntax_error" | "unexpected_token" => "SYNTAX_ERROR".to_string(),
        "unmatched_delimiter" => "UNMATCHED_DELIMITER".to_string(),
        "lexical_error" => "LEXICAL_ERROR".to_string(),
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
        if let Ok(source) = fs::read_to_string(Path::new(&d.filename)) {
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
        lines.push(format!("doc: squid explain {code}"));
        blocks.push(lines.join("\n"));
    }
    blocks.join("\n\n")
}
