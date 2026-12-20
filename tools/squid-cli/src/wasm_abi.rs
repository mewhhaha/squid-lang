#![forbid(unsafe_code)]

pub mod execution;
#[cfg(feature = "rust-reference")]
mod reference;
#[cfg(feature = "rust-reference")]
pub use reference::*;

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;
pub const TEST_REPORT_MAGIC: u32 = 0x4254_5354;
pub const TEST_REPORT_VERSION: u32 = 1;
pub const ARENA_OOM_OFFSET: u64 = 640;
pub const TRAP_SITE_OFFSET: u64 = 772;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ScalarType {
    Unit,
    U8,
    I8,
    U16,
    I16,
    U32,
    I32,
    U64,
    I64,
    Bool,
    F32,
    F64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ArrayType {
    U8,
    I8,
    U16,
    I16,
    U32,
    I32,
    U64,
    I64,
    F32,
    F64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ValueType {
    Scalar(ScalarType),
    Array(ArrayType),
    View(ArrayType),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ParamType {
    Value(ValueType),
    HostPair {
        meta: ValueType,
        view: ArrayType,
    },
    Callback {
        parameter: ValueType,
        result: ValueType,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ResultType {
    Value(ValueType),
}

impl ArrayType {
    pub fn element(self) -> ScalarType {
        match self {
            Self::U8 => ScalarType::U8,
            Self::I8 => ScalarType::I8,
            Self::U16 => ScalarType::U16,
            Self::I16 => ScalarType::I16,
            Self::U32 => ScalarType::U32,
            Self::I32 => ScalarType::I32,
            Self::U64 => ScalarType::U64,
            Self::I64 => ScalarType::I64,
            Self::F32 => ScalarType::F32,
            Self::F64 => ScalarType::F64,
        }
    }

    fn element_bytes(self) -> usize {
        match self {
            Self::U8 | Self::I8 => 1,
            Self::U16 | Self::I16 => 2,
            Self::U32 | Self::I32 | Self::F32 => 4,
            Self::U64 | Self::I64 | Self::F64 => 8,
        }
    }
}

impl fmt::Display for ScalarType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            ScalarType::Unit => "Unit",
            ScalarType::U8 => "U8",
            ScalarType::I8 => "I8",
            ScalarType::U16 => "U16",
            ScalarType::I16 => "I16",
            ScalarType::U32 => "U32",
            ScalarType::I32 => "I32",
            ScalarType::U64 => "U64",
            ScalarType::I64 => "I64",
            ScalarType::Bool => "Bool",
            ScalarType::F32 => "F32",
            ScalarType::F64 => "F64",
        })
    }
}

impl fmt::Display for ArrayType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            ArrayType::U8 => "#[U8]",
            ArrayType::I8 => "#[I8]",
            ArrayType::U16 => "#[U16]",
            ArrayType::I16 => "#[I16]",
            ArrayType::U32 => "#[U32]",
            ArrayType::I32 => "#[I32]",
            ArrayType::U64 => "#[U64]",
            ArrayType::I64 => "#[I64]",
            ArrayType::F32 => "#[F32]",
            ArrayType::F64 => "#[F64]",
        })
    }
}

impl fmt::Display for ValueType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ValueType::Scalar(s) => write!(f, "{s}"),
            ValueType::Array(a) => write!(f, "{a}"),
            ValueType::View(a) => match a {
                ArrayType::U8 => f.write_str("&[U8]"),
                ArrayType::I8 => f.write_str("&[I8]"),
                ArrayType::U16 => f.write_str("&[U16]"),
                ArrayType::I16 => f.write_str("&[I16]"),
                ArrayType::U32 => f.write_str("&[U32]"),
                ArrayType::I32 => f.write_str("&[I32]"),
                ArrayType::U64 => f.write_str("&[U64]"),
                ArrayType::I64 => f.write_str("&[I64]"),
                ArrayType::F32 => f.write_str("&[F32]"),
                ArrayType::F64 => f.write_str("&[F64]"),
            },
        }
    }
}

impl fmt::Display for ParamType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ParamType::Value(v) => write!(f, "{v}"),
            ParamType::HostPair { meta, view } => {
                write!(f, "({meta}, {})", ValueType::View(*view))
            }
            ParamType::Callback { .. } => f.write_str("Callback"),
        }
    }
}

impl fmt::Display for ResultType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ResultType::Value(v) => write!(f, "{v}"),
        }
    }
}

#[derive(Clone, Debug)]
pub struct AbiFunction {
    pub name: String,
    pub parameter: ParamType,
    pub result: ResultType,
}

#[derive(Clone, Debug)]
pub struct AbiConstant {
    pub name: String,
    pub ty: ScalarType,
}

#[derive(Clone, Debug)]
pub struct AbiManifest {
    pub version: u32,
    pub functions: Vec<AbiFunction>,
    pub constants: Vec<AbiConstant>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TestKind {
    Check,
    Trap,
}

#[derive(Clone, Debug)]
pub struct TestMetadata {
    pub kind: TestKind,
    pub export_name: String,
    pub display_name: String,
    #[allow(dead_code)]
    pub filename: String,
    pub line: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TrapKind {
    Panic,
    Bounds,
    Unreachable,
}

#[derive(Clone, Debug)]
pub struct TrapMetadataEntry {
    pub kind: TrapKind,
    #[allow(dead_code)]
    pub unit: u32,
    pub start: u32,
    pub end: u32,
    pub message: String,
}

impl TrapMetadataEntry {
    pub fn formatted(&self) -> String {
        match self.kind {
            TrapKind::Panic => {
                if self.message.is_empty() {
                    "panic".to_string()
                } else {
                    format!("panic: {}", self.message)
                }
            }
            TrapKind::Bounds => {
                if self.message.is_empty() {
                    "index out of bounds".to_string()
                } else {
                    format!("bounds error: {}", self.message)
                }
            }
            TrapKind::Unreachable => {
                if self.message.is_empty() {
                    "unreachable".to_string()
                } else {
                    format!("unreachable: {}", self.message)
                }
            }
        }
    }
}

#[derive(Clone, Debug)]
pub struct TestFailure {
    pub group: String,
    pub label: String,
    pub message: String,
    pub expected: String,
    pub actual: String,
}

#[derive(Clone, Debug)]
pub struct TestReport {
    pub passed: u32,
    pub failed: u32,
    pub failures: Vec<TestFailure>,
}

#[derive(Clone, Debug)]
pub enum GuestValue {
    Unit,
    Bool(bool),
    U8(u8),
    I8(i8),
    U16(u16),
    I16(i16),
    U32(u32),
    I32(i32),
    U64(u64),
    I64(i64),
    F32(f32),
    F64(f64),
    ArrayU8(Vec<u8>),
    ArrayI8(Vec<i8>),
    ArrayU16(Vec<u16>),
    ArrayI16(Vec<i16>),
    ArrayU32(Vec<u32>),
    ArrayI32(Vec<i32>),
    ArrayU64(Vec<u64>),
    ArrayI64(Vec<i64>),
    ArrayF32(Vec<f32>),
    ArrayF64(Vec<f64>),
    HostPair(Box<(GuestValue, GuestValue)>),
}

impl GuestValue {
    pub fn ty(&self) -> Option<ValueType> {
        Some(match self {
            Self::Unit => ValueType::Scalar(ScalarType::Unit),
            Self::U8(_) => ValueType::Scalar(ScalarType::U8),
            Self::I8(_) => ValueType::Scalar(ScalarType::I8),
            Self::U16(_) => ValueType::Scalar(ScalarType::U16),
            Self::I16(_) => ValueType::Scalar(ScalarType::I16),
            Self::U32(_) => ValueType::Scalar(ScalarType::U32),
            Self::I32(_) => ValueType::Scalar(ScalarType::I32),
            Self::U64(_) => ValueType::Scalar(ScalarType::U64),
            Self::I64(_) => ValueType::Scalar(ScalarType::I64),
            Self::Bool(_) => ValueType::Scalar(ScalarType::Bool),
            Self::F32(_) => ValueType::Scalar(ScalarType::F32),
            Self::F64(_) => ValueType::Scalar(ScalarType::F64),
            Self::ArrayU8(_) => ValueType::Array(ArrayType::U8),
            Self::ArrayI8(_) => ValueType::Array(ArrayType::I8),
            Self::ArrayU16(_) => ValueType::Array(ArrayType::U16),
            Self::ArrayI16(_) => ValueType::Array(ArrayType::I16),
            Self::ArrayU32(_) => ValueType::Array(ArrayType::U32),
            Self::ArrayI32(_) => ValueType::Array(ArrayType::I32),
            Self::ArrayU64(_) => ValueType::Array(ArrayType::U64),
            Self::ArrayI64(_) => ValueType::Array(ArrayType::I64),
            Self::ArrayF32(_) => ValueType::Array(ArrayType::F32),
            Self::ArrayF64(_) => ValueType::Array(ArrayType::F64),
            Self::HostPair(_) => return None,
        })
    }
}

impl fmt::Display for GuestValue {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            GuestValue::Unit => f.write_str("()"),
            GuestValue::Bool(v) => write!(f, "{v}"),
            GuestValue::U8(v) => write!(f, "{v}"),
            GuestValue::I8(v) => write!(f, "{v}"),
            GuestValue::U16(v) => write!(f, "{v}"),
            GuestValue::I16(v) => write!(f, "{v}"),
            GuestValue::U32(v) => write!(f, "{v}"),
            GuestValue::I32(v) => write!(f, "{v}"),
            GuestValue::U64(v) => write!(f, "{v}"),
            GuestValue::I64(v) => write!(f, "{v}"),
            GuestValue::F32(v) => write!(f, "{v}"),
            GuestValue::F64(v) => write!(f, "{v}"),
            GuestValue::ArrayU8(xs) => format_slice(f, xs),
            GuestValue::ArrayI8(xs) => format_slice(f, xs),
            GuestValue::ArrayU16(xs) => format_slice(f, xs),
            GuestValue::ArrayI16(xs) => format_slice(f, xs),
            GuestValue::ArrayU32(xs) => format_slice(f, xs),
            GuestValue::ArrayI32(xs) => format_slice(f, xs),
            GuestValue::ArrayU64(xs) => format_slice(f, xs),
            GuestValue::ArrayI64(xs) => format_slice(f, xs),
            GuestValue::ArrayF32(xs) => format_slice(f, xs),
            GuestValue::ArrayF64(xs) => format_slice(f, xs),
            GuestValue::HostPair(pair) => write!(f, "({}, {})", pair.0, pair.1),
        }
    }
}

fn format_slice<T: fmt::Display>(f: &mut fmt::Formatter<'_>, xs: &[T]) -> fmt::Result {
    f.write_str("#[")?;
    for (i, item) in xs.iter().enumerate() {
        if i > 0 {
            f.write_str(", ")?;
        }
        write!(f, "{item}")?;
    }
    f.write_str("]")
}

#[derive(Debug)]
pub enum GuestError {
    Trap {
        message: String,
        trap: Option<TrapMetadataEntry>,
    },
    Runtime(String),
}

impl fmt::Display for GuestError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            GuestError::Trap { message, .. } => f.write_str(message),
            GuestError::Runtime(msg) => f.write_str(msg),
        }
    }
}

struct Reader<'a> {
    bytes: &'a [u8],
    offset: usize,
}

impl<'a> Reader<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, offset: 0 }
    }

    fn remaining(&self) -> usize {
        self.bytes.len().saturating_sub(self.offset)
    }

    fn byte(&mut self) -> Result<u8, String> {
        if self.offset >= self.bytes.len() {
            return Err("unexpected end of section".to_string());
        }
        let b = self.bytes[self.offset];
        self.offset += 1;
        Ok(b)
    }

    fn take(&mut self, len: usize) -> Result<&'a [u8], String> {
        if len > self.remaining() {
            return Err("truncated section data".to_string());
        }
        let start = self.offset;
        self.offset += len;
        Ok(&self.bytes[start..self.offset])
    }

    fn u32_leb(&mut self) -> Result<u32, String> {
        let start = self.offset;
        let value = self.wasm_u32()?;
        if self.offset - start > 1 && self.bytes[self.offset - 1] == 0 {
            return Err("overlong u32 LEB128".into());
        }
        Ok(value)
    }

    // Wasm permits padded encodings in its framing. Squid metadata uses minimal LEBs.
    fn wasm_u32(&mut self) -> Result<u32, String> {
        let mut value: u32 = 0;
        let mut shift = 0u32;
        for _ in 0..5 {
            let b = self.byte()?;
            if shift == 28 && b > 0x0f {
                return Err("invalid u32 LEB128".to_string());
            }
            value |= u32::from(b & 0x7f) << shift;
            if b < 0x80 {
                return Ok(value);
            }
            shift += 7;
        }
        Err("overlong u32 LEB128".to_string())
    }

    fn u32_le(&mut self) -> Result<u32, String> {
        let slice = self.take(4)?;
        Ok(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
    }

    fn string(&mut self) -> Result<String, String> {
        let len = self.u32_leb()? as usize;
        let slice = self.take(len)?;
        std::str::from_utf8(slice)
            .map(|s| s.to_string())
            .map_err(|_| "invalid UTF-8 string".to_string())
    }
}

fn wasm_sections(wasm: &[u8]) -> Result<Reader<'_>, String> {
    wasm.strip_prefix(b"\0asm\x01\0\0\0")
        .map(Reader::new)
        .ok_or_else(|| "invalid WebAssembly binary header".into())
}

pub fn extract_custom_sections<'a>(wasm: &'a [u8], target: &str) -> Result<Vec<&'a [u8]>, String> {
    let mut reader = wasm_sections(wasm)?;
    let mut found = Vec::new();
    while reader.remaining() > 0 {
        let section_id = reader.byte()?;
        let section_size = reader.wasm_u32()? as usize;
        let payload = reader.take(section_size)?;
        if section_id == 0 {
            let mut sub = Reader::new(payload);
            let name_len = sub.wasm_u32()? as usize;
            let name = std::str::from_utf8(sub.take(name_len)?)
                .map_err(|_| "invalid UTF-8 custom section name")?;
            if name == target {
                found.push(&payload[sub.offset..]);
            }
        }
    }
    Ok(found)
}

fn scalar_from_tag(tag: u8) -> Option<ScalarType> {
    match tag {
        0 => Some(ScalarType::Unit),
        1 => Some(ScalarType::U32),
        2 => Some(ScalarType::Bool),
        3 => Some(ScalarType::F32),
        14 => Some(ScalarType::U8),
        15 => Some(ScalarType::I32),
        16 => Some(ScalarType::U64),
        17 => Some(ScalarType::I64),
        18 => Some(ScalarType::F64),
        32 => Some(ScalarType::I8),
        33 => Some(ScalarType::U16),
        34 => Some(ScalarType::I16),
        _ => None,
    }
}

fn array_from_tag(tag: u8) -> Option<ArrayType> {
    match tag {
        5 => Some(ArrayType::U32),
        6 => Some(ArrayType::F32),
        19 => Some(ArrayType::U8),
        20 => Some(ArrayType::I32),
        21 => Some(ArrayType::U64),
        22 => Some(ArrayType::I64),
        23 => Some(ArrayType::F64),
        35 => Some(ArrayType::I8),
        36 => Some(ArrayType::U16),
        37 => Some(ArrayType::I16),
        _ => None,
    }
}

fn view_from_tag(tag: u8) -> Option<ArrayType> {
    match tag {
        24 => Some(ArrayType::U32),
        25 => Some(ArrayType::F32),
        26 => Some(ArrayType::U8),
        27 => Some(ArrayType::I32),
        28 => Some(ArrayType::U64),
        29 => Some(ArrayType::I64),
        30 => Some(ArrayType::F64),
        38 => Some(ArrayType::I8),
        39 => Some(ArrayType::U16),
        40 => Some(ArrayType::I16),
        _ => None,
    }
}

fn value_from_tag(tag: u8) -> Result<ValueType, String> {
    if let Some(v) = view_from_tag(tag) {
        return Ok(ValueType::View(v));
    }
    if let Some(a) = array_from_tag(tag) {
        return Ok(ValueType::Array(a));
    }
    if let Some(s) = scalar_from_tag(tag) {
        return Ok(ValueType::Scalar(s));
    }
    Err(format!("unknown squid:abi value tag {tag}"))
}

pub fn parse_abi_manifest(wasm: &[u8]) -> Result<Option<AbiManifest>, String> {
    let sections = extract_custom_sections(wasm, "squid:abi")?;
    if sections.is_empty() {
        return Ok(None);
    }
    if sections.len() > 1 {
        return Err("duplicate squid:abi section".to_string());
    }
    let mut reader = Reader::new(sections[0]);
    let version = reader.u32_leb()?;
    if version != 8 {
        return Err(format!("unsupported squid:abi version {version}"));
    }

    for legacy in [
        "squid:ownership",
        "squid:tasks",
        "squid:cycles",
        "squid:memory-profile",
    ] {
        if !extract_custom_sections(wasm, legacy)?.is_empty() {
            return Err(format!("ABI 8 cannot declare legacy {legacy} metadata"));
        }
    }
    let mut names = BTreeSet::new();
    let mut export_name = |reader: &mut Reader<'_>| -> Result<String, String> {
        let name = reader.string()?;
        if !names.insert(name.clone()) {
            return Err(format!("duplicate squid:abi export {name}"));
        }
        Ok(name)
    };
    let fn_count = reader.u32_leb()?;
    let mut functions = Vec::with_capacity((fn_count as usize).min(reader.remaining()));
    for _ in 0..fn_count {
        let name = export_name(&mut reader)?;
        let param_tag = reader.byte()?;
        let parameter = if param_tag == 31 {
            let meta = value_from_tag(reader.byte()?)?;
            let view_val = value_from_tag(reader.byte()?)?;
            let ValueType::View(view) = view_val else {
                return Err(format!("host_pair view must be &[T], got {view_val}"));
            };
            ParamType::HostPair { meta, view }
        } else if param_tag == 4 || param_tag == 7 {
            let parameter = value_from_tag(reader.byte()?)?;
            let result = value_from_tag(reader.byte()?)?;
            if param_tag != 4 {
                return Err("ABI 8 only supports Foreign callbacks".into());
            }
            ParamType::Callback { parameter, result }
        } else {
            ParamType::Value(value_from_tag(param_tag)?)
        };

        let res_tag = reader.byte()?;
        let result = ResultType::Value(value_from_tag(res_tag)?);
        functions.push(AbiFunction {
            name,
            parameter,
            result,
        });
    }

    let const_count = reader.u32_leb()?;
    let mut constants = Vec::with_capacity((const_count as usize).min(reader.remaining()));
    for _ in 0..const_count {
        let name = export_name(&mut reader)?;
        let tag = reader.byte()?;
        let ty =
            scalar_from_tag(tag).ok_or_else(|| format!("unknown squid:abi scalar tag {tag}"))?;
        constants.push(AbiConstant { name, ty });
    }
    if reader.remaining() != 0 {
        return Err("trailing bytes in squid:abi section".to_string());
    }
    let abi = AbiManifest {
        version,
        functions,
        constants,
    };
    validate_abi_exports(wasm, &abi)?;
    Ok(Some(abi))
}

fn validate_abi_exports(wasm: &[u8], abi: &AbiManifest) -> Result<(), String> {
    let invocation = has_invocation_finish(wasm)?;
    let single_shot = !extract_custom_sections(wasm, "squid:single_shot")?.is_empty();
    let traps = !extract_custom_sections(wasm, "squid:traps")?.is_empty();
    let mut required = BTreeMap::new();
    let mut declare = |name, kind| {
        if required.insert(name, kind).is_some() {
            Err(format!("duplicate squid:abi export {name}"))
        } else {
            Ok(())
        }
    };
    let mut packets = false;
    let mut host_ro = false;
    for function in &abi.functions {
        declare(function.name.as_str(), 0)?;
        let array = |ty| matches!(ty, ValueType::Array(_));
        let view = |ty| matches!(ty, ValueType::View(_));
        match function.parameter {
            ParamType::Value(ty) => {
                packets |= array(ty);
                host_ro |= view(ty);
            }
            ParamType::Callback { parameter, result } => {
                packets |= array(parameter) || view(parameter) || array(result);
                host_ro |= view(result);
            }
            ParamType::HostPair { meta, .. } => {
                packets |= array(meta);
                host_ro = true;
            }
        }
        packets |= matches!(function.result, ResultType::Value(ValueType::Array(_)));
    }
    for constant in &abi.constants {
        declare(constant.name.as_str(), 3)?;
    }
    if invocation {
        declare("squid:finish_invocation", 0)?;
    }
    // Kernel wrappers use the packet arena even for scalar wire schemas.
    let kernels = !extract_custom_sections(wasm, "squid:kernels")?.is_empty();
    if kernels || packets && !single_shot {
        declare("squid:memory", 2)?;
        declare("squid:allocate", 0)?;
        declare("squid:reset", 0)?;
    }
    let debug = extract_custom_sections(wasm, "squid:debug")?;
    if !debug.is_empty() {
        if debug.as_slice() != [&[1][..]] {
            return Err("invalid squid:debug metadata".into());
        }
        if !(kernels || packets && !single_shot) {
            declare("squid:memory", 2)?;
        }
    }
    if host_ro && !single_shot {
        declare("squid:host_ro", 2)?;
    }
    let mut sections = wasm_sections(wasm)?;
    let mut actual = BTreeSet::new();
    while sections.remaining() > 0 {
        let id = sections.byte()?;
        let size = sections.wasm_u32()? as usize;
        let payload = sections.take(size)?;
        if id != 7 {
            continue;
        }
        let mut reader = Reader::new(payload);
        for _ in 0..reader.wasm_u32()? {
            let len = reader.wasm_u32()? as usize;
            let name =
                std::str::from_utf8(reader.take(len)?).map_err(|_| "invalid Wasm export name")?;
            let kind = reader.byte()?;
            reader.wasm_u32()?;
            if !actual.insert(name) {
                return Err(format!("duplicate Wasm export {name}"));
            }
            let expected = required.remove(name).or(match name {
                "squid:memory" if traps => Some(2),
                "squid:par_run" => Some(0), // The compiled module checks for its paired import.
                "squid:alloc_raw" if single_shot => Some(0),
                _ => None,
            });
            if expected != Some(kind) {
                return Err(format!("undeclared or mismatched Wasm export {name}"));
            }
        }
        if reader.remaining() != 0 {
            return Err("trailing bytes in Wasm exports".into());
        }
    }
    if let Some((name, _)) = required.first_key_value() {
        return Err(format!("missing Wasm export {name} declared by squid:abi"));
    }
    Ok(())
}

pub fn parse_test_metadata(wasm: &[u8]) -> Result<Option<Vec<TestMetadata>>, String> {
    let sections = extract_custom_sections(wasm, "squid:tests")?;
    if sections.is_empty() {
        return Ok(None);
    }
    if sections.len() > 1 {
        return Err("duplicate squid:tests section".to_string());
    }
    let mut reader = Reader::new(sections[0]);
    let version = reader.byte()?;
    if version != 1 {
        return Err(format!("unsupported squid:tests version {version}"));
    }
    let count = reader.u32_leb()? as usize;
    let mut tests = Vec::with_capacity(count.min(reader.remaining() / 5));
    for _ in 0..count {
        let kind = match reader.byte()? {
            0 => TestKind::Check,
            1 => TestKind::Trap,
            other => return Err(format!("invalid squid:tests kind {other}")),
        };
        let export_name = reader.string()?;
        let display_name = reader.string()?;
        let filename = reader.string()?;
        let line = reader.u32_leb()?;
        tests.push(TestMetadata {
            kind,
            export_name,
            display_name,
            filename,
            line,
        });
    }
    if reader.remaining() != 0 {
        return Err("trailing bytes in squid:tests section".to_string());
    }
    Ok(Some(tests))
}

pub fn parse_trap_metadata(wasm: &[u8]) -> Result<Vec<TrapMetadataEntry>, String> {
    let sections = extract_custom_sections(wasm, "squid:traps")?;
    if sections.is_empty() {
        return Ok(Vec::new());
    }
    if sections.len() > 1 {
        return Err("duplicate squid:traps section".to_string());
    }
    let mut reader = Reader::new(sections[0]);
    let version = reader.byte()?;
    if version != 1 {
        return Err(format!("unsupported squid:traps version {version}"));
    }
    let count = reader.u32_le()? as usize;
    let mut entries = Vec::with_capacity(count.min(reader.remaining() / 17));
    for _ in 0..count {
        let kind = match reader.byte()? {
            1 => TrapKind::Panic,
            2 => TrapKind::Bounds,
            3 => TrapKind::Unreachable,
            other => return Err(format!("invalid squid:traps kind {other}")),
        };
        let unit = reader.u32_le()?;
        let start = reader.u32_le()?;
        let end = reader.u32_le()?;
        let msg_len = reader.u32_le()? as usize;
        let msg_bytes = reader.take(msg_len)?;
        let message = std::str::from_utf8(msg_bytes)
            .map(|s| s.to_string())
            .map_err(|_| "invalid UTF-8 in squid:traps".to_string())?;
        entries.push(TrapMetadataEntry {
            kind,
            unit,
            start,
            end,
            message,
        });
    }
    if reader.remaining() != 0 {
        return Err("trailing bytes in squid:traps section".to_string());
    }
    Ok(entries)
}

pub fn has_invocation_finish(wasm: &[u8]) -> Result<bool, String> {
    let sections = extract_custom_sections(wasm, "squid:invocation")?;
    if sections.is_empty() {
        return Ok(false);
    }
    if sections.len() > 1 {
        return Err("duplicate squid:invocation section".to_string());
    }
    Ok(sections[0] == [1])
}

pub fn decode_test_report(words: &[u32]) -> Result<TestReport, String> {
    let mut offset = 0usize;
    let mut next_word = || -> Result<u32, String> {
        if offset >= words.len() {
            return Err("truncated BTST report".to_string());
        }
        let w = words[offset];
        offset += 1;
        Ok(w)
    };
    let magic = next_word()?;
    if magic != TEST_REPORT_MAGIC {
        return Err(format!("invalid BTST report magic 0x{magic:08x}"));
    }
    let version = next_word()?;
    if version != TEST_REPORT_VERSION {
        return Err(format!("unsupported BTST report version {version}"));
    }
    let passed = next_word()?;
    let failed = next_word()?;
    if failed as usize > (words.len() - offset) / 5 {
        return Err("truncated BTST failure records".into());
    }
    let mut failures = Vec::with_capacity(failed as usize);
    let read_text = |offset: &mut usize| -> Result<String, String> {
        if *offset >= words.len() {
            return Err("truncated BTST text length".to_string());
        }
        let len = words[*offset] as usize;
        *offset += 1;
        if len > words.len().saturating_sub(*offset) {
            return Err("truncated BTST text payload".to_string());
        }
        let mut s = String::with_capacity(len);
        for &cp in &words[*offset..*offset + len] {
            s.push(
                char::from_u32(cp)
                    .ok_or_else(|| format!("invalid BTST Unicode scalar U+{cp:04X}"))?,
            );
        }
        *offset += len;
        Ok(s)
    };
    for _ in 0..failed {
        let group = read_text(&mut offset)?;
        let label = read_text(&mut offset)?;
        let message = read_text(&mut offset)?;
        let expected = read_text(&mut offset)?;
        let actual = read_text(&mut offset)?;
        failures.push(TestFailure {
            group,
            label,
            message,
            expected,
            actual,
        });
    }
    if offset != words.len() {
        return Err("trailing words in BTST report".to_string());
    }
    Ok(TestReport {
        passed,
        failed,
        failures,
    })
}

pub fn parse_cli_value(ty: ValueType, raw: Option<&str>) -> Result<GuestValue, String> {
    match ty {
        ValueType::Scalar(ScalarType::Unit) => match raw {
            None | Some("()") | Some("unit") | Some("0") => Ok(GuestValue::Unit),
            Some(other) => Err(format!("expected Unit argument (`()`), got `{other}`")),
        },
        ValueType::Scalar(scalar) => {
            let s = raw.ok_or_else(|| format!("missing argument of type {scalar}"))?;
            let stripped = s.split_once(':').map(|(_, v)| v).unwrap_or(s);
            let clean = stripped.replace('_', "");
            match scalar {
                ScalarType::Unit => unreachable!(),
                ScalarType::Bool => match clean.as_str() {
                    "true" | "1" => Ok(GuestValue::Bool(true)),
                    "false" | "0" => Ok(GuestValue::Bool(false)),
                    _ => Err(format!("invalid Bool argument `{s}`")),
                },
                ScalarType::U8 => clean
                    .parse::<u8>()
                    .map(GuestValue::U8)
                    .map_err(|_| format!("invalid U8 argument `{s}`")),
                ScalarType::I8 => clean
                    .parse::<i8>()
                    .map(GuestValue::I8)
                    .map_err(|_| format!("invalid I8 argument `{s}`")),
                ScalarType::U16 => clean
                    .parse::<u16>()
                    .map(GuestValue::U16)
                    .map_err(|_| format!("invalid U16 argument `{s}`")),
                ScalarType::I16 => clean
                    .parse::<i16>()
                    .map(GuestValue::I16)
                    .map_err(|_| format!("invalid I16 argument `{s}`")),
                ScalarType::U32 => parse_u32(&clean)
                    .map(GuestValue::U32)
                    .map_err(|_| format!("invalid U32 argument `{s}`")),
                ScalarType::I32 => clean
                    .parse::<i32>()
                    .map(GuestValue::I32)
                    .map_err(|_| format!("invalid I32 argument `{s}`")),
                ScalarType::U64 => parse_u64(&clean)
                    .map(GuestValue::U64)
                    .map_err(|_| format!("invalid U64 argument `{s}`")),
                ScalarType::I64 => clean
                    .parse::<i64>()
                    .map(GuestValue::I64)
                    .map_err(|_| format!("invalid I64 argument `{s}`")),
                ScalarType::F32 => clean
                    .parse::<f32>()
                    .map(GuestValue::F32)
                    .map_err(|_| format!("invalid F32 argument `{s}`")),
                ScalarType::F64 => clean
                    .parse::<f64>()
                    .map(GuestValue::F64)
                    .map_err(|_| format!("invalid F64 argument `{s}`")),
            }
        }
        ValueType::Array(arr) | ValueType::View(arr) => {
            let s = raw.ok_or_else(|| format!("missing argument of type {arr}"))?;
            // Support string convenience for Text (#[U32]) and byte strings (#[U8]).
            if matches!(arr, ArrayType::U32)
                && s.starts_with('"')
                && s.ends_with('"')
                && s.len() >= 2
            {
                let inner = &s[1..s.len() - 1];
                return Ok(GuestValue::ArrayU32(
                    inner.chars().map(|c| c as u32).collect(),
                ));
            }
            if matches!(arr, ArrayType::U8)
                && s.starts_with("b\"")
                && s.ends_with('"')
                && s.len() >= 3
            {
                let inner = &s[2..s.len() - 1];
                return Ok(GuestValue::ArrayU8(inner.as_bytes().to_vec()));
            }
            let inner = s
                .trim()
                .strip_prefix("#[")
                .and_then(|x| x.strip_suffix(']'))
                .or_else(|| s.trim().strip_prefix('[').and_then(|x| x.strip_suffix(']')))
                .unwrap_or(s.trim());
            let items: Vec<&str> = if inner.trim().is_empty() {
                Vec::new()
            } else {
                inner.split(',').map(|x| x.trim()).collect()
            };
            match arr {
                ArrayType::U8 => items
                    .into_iter()
                    .map(|x| {
                        x.replace('_', "")
                            .parse::<u8>()
                            .map_err(|_| format!("invalid U8 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayU8),
                ArrayType::I8 => items
                    .into_iter()
                    .map(|x| {
                        x.replace('_', "")
                            .parse::<i8>()
                            .map_err(|_| format!("invalid I8 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayI8),
                ArrayType::U16 => items
                    .into_iter()
                    .map(|x| {
                        x.replace('_', "")
                            .parse::<u16>()
                            .map_err(|_| format!("invalid U16 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayU16),
                ArrayType::I16 => items
                    .into_iter()
                    .map(|x| {
                        x.replace('_', "")
                            .parse::<i16>()
                            .map_err(|_| format!("invalid I16 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayI16),
                ArrayType::U32 => items
                    .into_iter()
                    .map(|x| {
                        parse_u32(&x.replace('_', ""))
                            .map_err(|_| format!("invalid U32 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayU32),
                ArrayType::I32 => items
                    .into_iter()
                    .map(|x| {
                        x.replace('_', "")
                            .parse::<i32>()
                            .map_err(|_| format!("invalid I32 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayI32),
                ArrayType::U64 => items
                    .into_iter()
                    .map(|x| {
                        parse_u64(&x.replace('_', ""))
                            .map_err(|_| format!("invalid U64 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayU64),
                ArrayType::I64 => items
                    .into_iter()
                    .map(|x| {
                        x.replace('_', "")
                            .parse::<i64>()
                            .map_err(|_| format!("invalid I64 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayI64),
                ArrayType::F32 => items
                    .into_iter()
                    .map(|x| {
                        x.replace('_', "")
                            .parse::<f32>()
                            .map_err(|_| format!("invalid F32 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayF32),
                ArrayType::F64 => items
                    .into_iter()
                    .map(|x| {
                        x.replace('_', "")
                            .parse::<f64>()
                            .map_err(|_| format!("invalid F64 element `{x}`"))
                    })
                    .collect::<Result<Vec<_>, _>>()
                    .map(GuestValue::ArrayF64),
            }
        }
    }
}

fn parse_u32(s: &str) -> Result<u32, std::num::ParseIntError> {
    if let Some(hex) = s.strip_prefix("0x").or_else(|| s.strip_prefix("0X")) {
        u32::from_str_radix(hex, 16)
    } else {
        s.parse::<u32>()
    }
}

fn parse_u64(s: &str) -> Result<u64, std::num::ParseIntError> {
    if let Some(hex) = s.strip_prefix("0x").or_else(|| s.strip_prefix("0X")) {
        u64::from_str_radix(hex, 16)
    } else {
        s.parse::<u64>()
    }
}

fn runtime(error: impl fmt::Display) -> GuestError {
    GuestError::Runtime(error.to_string())
}

impl std::error::Error for GuestError {}

fn encode_guest_array_bytes(arg: &GuestValue) -> Result<(usize, Vec<u8>), GuestError> {
    match arg {
        GuestValue::ArrayU8(xs) => Ok((xs.len(), xs.clone())),
        GuestValue::ArrayI8(xs) => Ok((xs.len(), xs.iter().map(|&x| x as u8).collect())),
        GuestValue::ArrayU16(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 2);
            for &x in xs {
                buf.extend_from_slice(&x.to_le_bytes());
            }
            Ok((xs.len(), buf))
        }
        GuestValue::ArrayI16(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 2);
            for &x in xs {
                buf.extend_from_slice(&x.to_le_bytes());
            }
            Ok((xs.len(), buf))
        }
        GuestValue::ArrayU32(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 4);
            for &x in xs {
                buf.extend_from_slice(&x.to_le_bytes());
            }
            Ok((xs.len(), buf))
        }
        GuestValue::ArrayI32(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 4);
            for &x in xs {
                buf.extend_from_slice(&x.to_le_bytes());
            }
            Ok((xs.len(), buf))
        }
        GuestValue::ArrayU64(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 8);
            for &x in xs {
                buf.extend_from_slice(&x.to_le_bytes());
            }
            Ok((xs.len(), buf))
        }
        GuestValue::ArrayI64(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 8);
            for &x in xs {
                buf.extend_from_slice(&x.to_le_bytes());
            }
            Ok((xs.len(), buf))
        }
        GuestValue::ArrayF32(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 4);
            for &x in xs {
                buf.extend_from_slice(&x.to_bits().to_le_bytes());
            }
            Ok((xs.len(), buf))
        }
        GuestValue::ArrayF64(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 8);
            for &x in xs {
                buf.extend_from_slice(&x.to_bits().to_le_bytes());
            }
            Ok((xs.len(), buf))
        }
        _ => Err(GuestError::Runtime(
            "expected array/view value for host_ro view".to_string(),
        )),
    }
}

fn decode_array(arr: ArrayType, payload: Vec<u8>) -> Result<GuestValue, GuestError> {
    if !payload.len().is_multiple_of(arr.element_bytes()) {
        return Err(runtime("partial array element"));
    }
    Ok(match arr {
        ArrayType::U8 => GuestValue::ArrayU8(payload),
        ArrayType::I8 => GuestValue::ArrayI8(payload.into_iter().map(|b| b as i8).collect()),
        ArrayType::U16 => GuestValue::ArrayU16(
            payload
                .chunks_exact(2)
                .map(|c| u16::from_le_bytes([c[0], c[1]]))
                .collect(),
        ),
        ArrayType::I16 => GuestValue::ArrayI16(
            payload
                .chunks_exact(2)
                .map(|c| i16::from_le_bytes([c[0], c[1]]))
                .collect(),
        ),
        ArrayType::U32 => GuestValue::ArrayU32(
            payload
                .chunks_exact(4)
                .map(|c| u32::from_le_bytes([c[0], c[1], c[2], c[3]]))
                .collect(),
        ),
        ArrayType::I32 => GuestValue::ArrayI32(
            payload
                .chunks_exact(4)
                .map(|c| i32::from_le_bytes([c[0], c[1], c[2], c[3]]))
                .collect(),
        ),
        ArrayType::U64 => GuestValue::ArrayU64(
            payload
                .chunks_exact(8)
                .map(|c| u64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]))
                .collect(),
        ),
        ArrayType::I64 => GuestValue::ArrayI64(
            payload
                .chunks_exact(8)
                .map(|c| i64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]))
                .collect(),
        ),
        ArrayType::F32 => GuestValue::ArrayF32(
            payload
                .chunks_exact(4)
                .map(|c| f32::from_bits(u32::from_le_bytes([c[0], c[1], c[2], c[3]])))
                .collect(),
        ),
        ArrayType::F64 => GuestValue::ArrayF64(
            payload
                .chunks_exact(8)
                .map(|c| {
                    f64::from_bits(u64::from_le_bytes([
                        c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7],
                    ]))
                })
                .collect(),
        ),
    })
}
