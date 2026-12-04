#![forbid(unsafe_code)]

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;
use std::sync::{Arc, Mutex, OnceLock};
use wtime_runtime::{
    Caller, Config, Engine, Error, ErrorKind, External, ExternalKind, ExternalType, Func, Instance,
    Linker, Memory, Module, RunOutcome, Store, ValType, Value,
};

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
    LegacyCallback,
    Owner,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ResultType {
    Value(ValueType),
    Owner,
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
            ParamType::Callback { .. } | ParamType::LegacyCallback => f.write_str("Callback"),
            ParamType::Owner => f.write_str("Owner"),
        }
    }
}

impl fmt::Display for ResultType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ResultType::Value(v) => write!(f, "{v}"),
            ResultType::Owner => f.write_str("Owner"),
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
    if !(2..=8).contains(&version) {
        return Err(format!("unsupported squid:abi version {version}"));
    }
    let has_owners = version == 6 || version == 7;
    let has_structured = version >= 5 && version <= 7;
    let has_tasks = version == 7;

    if version == 8 {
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
        let parameter = if param_tag == 31 && version == 8 {
            let meta = value_from_tag(reader.byte()?)?;
            let view_val = value_from_tag(reader.byte()?)?;
            let ValueType::View(view) = view_val else {
                return Err(format!("host_pair view must be &[T], got {view_val}"));
            };
            ParamType::HostPair { meta, view }
        } else if (param_tag == 11 || (param_tag == 12 && has_owners)) && has_structured {
            let _schema = reader.u32_leb()?;
            ParamType::LegacyCallback
        } else if param_tag == 4
            || param_tag == 7
            || (param_tag == 10 && has_owners)
            || (param_tag == 13 && has_tasks)
        {
            let parameter = value_from_tag(reader.byte()?)?;
            let result = value_from_tag(reader.byte()?)?;
            if version == 8 {
                if param_tag != 4 {
                    return Err("ABI 8 only supports Foreign callbacks".into());
                }
                ParamType::Callback { parameter, result }
            } else {
                ParamType::LegacyCallback
            }
        } else if (param_tag == 8 || param_tag == 9) && has_owners {
            let _schema = reader.u32_leb()?;
            let fresh = reader.byte()?;
            if fresh != 255 {
                let _ = value_from_tag(fresh)?;
            }
            ParamType::Owner
        } else {
            ParamType::Value(value_from_tag(param_tag)?)
        };

        let res_tag = reader.byte()?;
        let result = if (res_tag == 8 || res_tag == 9) && has_owners {
            let _schema = reader.u32_leb()?;
            let fresh = reader.byte()?;
            if fresh != 255 {
                let _ = value_from_tag(fresh)?;
            }
            ResultType::Owner
        } else {
            ResultType::Value(value_from_tag(res_tag)?)
        };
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
    if version == 8 {
        validate_abi_exports(wasm, &abi)?;
    }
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
            _ => unreachable!("legacy parameter in ABI 8"),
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

fn machine_type(ty: ValueType) -> ValType {
    match ty {
        ValueType::Scalar(ScalarType::U64 | ScalarType::I64) => ValType::I64,
        ValueType::Scalar(ScalarType::F32) => ValType::F32,
        ValueType::Scalar(ScalarType::F64) => ValType::F64,
        _ => ValType::I32,
    }
}

fn validate_abi_signatures(
    instance: Instance,
    store: &Store,
    abi: &AbiManifest,
    single_shot: bool,
) -> Result<(), GuestError> {
    let check_function = |name, params: &[ValType], results: &[ValType]| {
        let item = instance.export(store, name).map_err(runtime)?;
        match store.external_type(item).map_err(runtime)? {
            ExternalType::Func(ty) if ty.params == params && ty.results == results => Ok(()),
            _ => Err(runtime(format!("mismatched Wasm signature for {name}"))),
        }
    };
    for function in &abi.functions {
        let params = match function.parameter {
            ParamType::Value(ValueType::View(_)) if single_shot => {
                &[ValType::I32, ValType::I32][..]
            }
            ParamType::Value(ty) => &[machine_type(ty)],
            ParamType::Callback { .. } => &[ValType::EXTERNREF],
            ParamType::HostPair { .. } => &[ValType::I64],
            _ => unreachable!("legacy parameter in ABI 8"),
        };
        let ResultType::Value(ty) = function.result else {
            unreachable!("legacy result in ABI 8")
        };
        check_function(&function.name, params, &[machine_type(ty)])?;
    }
    for constant in &abi.constants {
        let item = instance.export(store, &constant.name).map_err(runtime)?;
        if !matches!(store.external_type(item).map_err(runtime)?,
            ExternalType::Global(ty) if ty.value == machine_type(ValueType::Scalar(constant.ty)))
        {
            return Err(runtime(format!(
                "mismatched Wasm global type for {}",
                constant.name
            )));
        }
    }
    for name in [
        "squid:allocate",
        "squid:reset",
        "squid:alloc_raw",
        "squid:par_run",
    ] {
        if instance.export(store, name).is_ok() {
            check_function(name, &[ValType::I32], &[ValType::I32])?;
        }
    }
    if instance.export(store, "squid:finish_invocation").is_ok() {
        check_function("squid:finish_invocation", &[], &[ValType::I32])?;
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

pub type HostImportFn =
    Arc<dyn Fn(&mut Caller<'_>, &[Value]) -> wtime_runtime::Result<Vec<Value>> + Send + Sync>;
pub type GuestCallback = Arc<dyn Fn(GuestValue) -> Result<GuestValue, GuestError> + Send + Sync>;

#[derive(Default)]
pub struct HostImports(BTreeMap<(String, String), HostImportFn>);

impl HostImports {
    pub fn define(
        &mut self,
        module: impl Into<String>,
        name: impl Into<String>,
        callback: impl Fn(&mut Caller<'_>, &[Value]) -> wtime_runtime::Result<Vec<Value>>
        + Send
        + Sync
        + 'static,
    ) {
        self.0
            .insert((module.into(), name.into()), Arc::new(callback));
    }
}

pub struct WtimeGuest {
    engine: Engine,
    module: Module,
    pub abi: Option<AbiManifest>,
    pub traps: Vec<TrapMetadataEntry>,
    pub invocation_finish: bool,
    single_shot: bool,
}

#[derive(Clone, Copy)]
struct InvocationExports {
    memory: Option<Memory>,
    host_ro: Option<Memory>,
    allocate: Option<Func>,
    reset: Option<Func>,
    finish: Option<Func>,
}

struct ActiveCallback {
    reference: Value,
    parameter: ValueType,
    result: ValueType,
    callback: GuestCallback,
}

pub struct WtimeInstance {
    pub store: Store,
    pub instance: Instance,
    engine: Engine,
    exports: InvocationExports,
    callback: Arc<Mutex<Option<ActiveCallback>>>,
    next_reference: u32,
}

fn runtime(error: impl fmt::Display) -> GuestError {
    GuestError::Runtime(error.to_string())
}

impl std::error::Error for GuestError {}

impl WtimeGuest {
    pub fn compile(wasm: &[u8], config: Config) -> Result<Self, String> {
        let abi = parse_abi_manifest(wasm)?;
        let traps = parse_trap_metadata(wasm)?;
        let invocation_finish = has_invocation_finish(wasm)?;
        let single_shot = !extract_custom_sections(wasm, "squid:single_shot")?.is_empty();
        let engine = Engine::new(config).map_err(|e| format!("wtime engine error: {e}"))?;
        let module = engine
            .compile(wasm)
            .map_err(|e| format!("wtime validation/compile error: {e}"))?;
        if abi.as_ref().is_some_and(|abi| abi.version == 8)
            && module
                .exports()
                .iter()
                .any(|(name, _, _)| *name == "squid:par_run")
            && !module
                .function_imports()
                .iter()
                .any(|(module, name, _, _)| *module == "squid:par" && *name == "dispatch")
        {
            return Err(
                "undeclared Wasm export squid:par_run without a parallel dispatch import".into(),
            );
        }
        Ok(Self {
            engine,
            module,
            abi,
            traps,
            invocation_finish,
            single_shot,
        })
    }

    pub fn module(&self) -> &Module {
        &self.module
    }

    pub fn function(&self, name: &str) -> Result<&AbiFunction, GuestError> {
        self.abi
            .as_ref()
            .ok_or_else(|| runtime("module has no squid:abi custom section"))?
            .functions
            .iter()
            .find(|f| f.name == name)
            .ok_or_else(|| runtime(format!("export `{name}` not found in squid:abi")))
    }

    /// Install standard ABI imports, custom functions, and optional additional
    /// linker definitions for tests that need memories, tables or globals.
    pub fn instantiate_with(
        &self,
        imports: &HostImports,
        configure: impl FnOnce(&mut Store, &mut Linker) -> wtime_runtime::Result<()>,
    ) -> Result<WtimeInstance, GuestError> {
        let mut store = Store::new(&self.engine);
        let mut linker = Linker::new(&self.engine);
        let exports = Arc::new(OnceLock::new());
        let par_run = Arc::new(OnceLock::new());
        let callback = Arc::new(Mutex::new(None));
        let mut linked = std::collections::BTreeSet::new();
        for (module, name, _, ty) in self.module.function_imports() {
            if !linked.insert((module, name)) {
                continue;
            }
            let key = (module.to_owned(), name.to_owned());
            let host: HostImportFn = if let Some(function) = imports.0.get(&key) {
                Arc::clone(function)
            } else if key.0 == "squid:par" && key.1 == "dispatch" {
                let par_run = Arc::clone(&par_run);
                Arc::new(move |caller, args| {
                    let Some(run) = par_run.get() else {
                        return Ok(vec![Value::I32(1)]);
                    };
                    match caller.invoke(*run, args)? {
                        RunOutcome::Returned(values) => Ok(values),
                        _ => Ok(vec![Value::I32(1)]),
                    }
                })
            } else if module == "squid:debug" && name == "trace" {
                let exports = Arc::clone(&exports);
                Arc::new(move |caller, args| {
                    write_trace(caller, args, &exports)
                        .map_err(|error| Error::new(ErrorKind::Host, error.to_string()))
                })
            } else if module == "squid:host/1" {
                let name = name.to_owned();
                let callback = Arc::clone(&callback);
                let exports = Arc::clone(&exports);
                let engine = self.engine.clone();
                Arc::new(move |caller, args| {
                    invoke_callback(caller, args, &name, &callback, &exports, &engine)
                        .map_err(|error| Error::new(ErrorKind::Host, error.to_string()))
                })
            } else {
                continue;
            };
            let func = store
                .create_host_func_with_caller(ty.clone(), move |caller, args| host(caller, args))
                .map_err(runtime)?;
            linker
                .define(module, name, External::Func(func))
                .map_err(runtime)?;
        }
        configure(&mut store, &mut linker).map_err(runtime)?;
        let instance = linker
            .instantiate(&mut store, &self.module)
            .map_err(|e| runtime(format!("instantiation failed: {e}")))?;
        if let Some(abi) = self.abi.as_ref().filter(|abi| abi.version == 8) {
            validate_abi_signatures(instance, &store, abi, self.single_shot)?;
        }
        let func = |name| match instance.export(&store, name) {
            Ok(External::Func(func)) => Some(func),
            _ => None,
        };
        let memory = |name| match instance.export(&store, name) {
            Ok(External::Memory(memory)) => Some(memory),
            _ => None,
        };
        let guest_exports = InvocationExports {
            memory: memory("squid:memory"),
            host_ro: memory("squid:host_ro"),
            allocate: func("squid:allocate"),
            reset: func("squid:reset"),
            finish: if self.invocation_finish {
                func("squid:finish_invocation")
            } else {
                None
            },
        };
        let _ = exports.set(guest_exports);
        if let Some(func) = func("squid:par_run") {
            let _ = par_run.set(func);
        }
        Ok(WtimeInstance {
            store,
            instance,
            engine: self.engine.clone(),
            exports: guest_exports,
            callback,
            next_reference: 1,
        })
    }

    pub fn instantiate(&self, imports: &HostImports) -> Result<WtimeInstance, GuestError> {
        self.instantiate_with(imports, |_, _| Ok(()))
    }

    pub fn invoke_abi(&self, name: &str, arg: &GuestValue) -> Result<GuestValue, GuestError> {
        self.instantiate(&HostImports::default())?
            .invoke_abi(self, name, arg)
    }

    pub fn read_constant(&self, name: &str, ty: ScalarType) -> Result<GuestValue, GuestError> {
        self.instantiate(&HostImports::default())?
            .read_constant(name, ty)
    }

    pub fn exported_functions(&self) -> impl Iterator<Item = &str> {
        self.module
            .exports()
            .into_iter()
            .filter_map(|(name, kind, _)| (kind == ExternalKind::Func).then_some(name))
    }
}

impl WtimeInstance {
    fn function(&self, name: &str) -> Result<Func, GuestError> {
        match self.instance.export(&self.store, name).map_err(runtime)? {
            External::Func(func) => Ok(func),
            _ => Err(runtime(format!("`{name}` is not a Wasm function"))),
        }
    }

    pub fn invoke_abi(
        &mut self,
        guest: &WtimeGuest,
        name: &str,
        arg: &GuestValue,
    ) -> Result<GuestValue, GuestError> {
        self.invoke(guest, name, arg, None)
    }

    pub fn call_with_callback(
        &mut self,
        guest: &WtimeGuest,
        name: &str,
        callback: GuestCallback,
    ) -> Result<GuestValue, GuestError> {
        self.invoke(guest, name, &GuestValue::Unit, Some(callback))
    }

    fn invoke(
        &mut self,
        guest: &WtimeGuest,
        name: &str,
        arg: &GuestValue,
        callback: Option<GuestCallback>,
    ) -> Result<GuestValue, GuestError> {
        let function = guest.function(name)?;
        let ResultType::Value(result_type) = function.result else {
            return Err(runtime(format!(
                "export `{name}` returns an opaque owner handle"
            )));
        };
        let scalar = |ty| matches!(ty, ValueType::Scalar(_));
        let scalar_boundary = match function.parameter {
            ParamType::Value(ty) => scalar(ty),
            ParamType::Callback { parameter, result } => scalar(parameter) && scalar(result),
            _ => false,
        } && scalar(result_type);
        if guest.single_shot && !scalar_boundary {
            return Err(runtime(
                "single-shot exports keep packet and view memory private; use a WASI wrapper for supported I/O types",
            ));
        }
        let target = self.function(name)?;
        let memory = self.exports.memory;
        if let Some(mem) = memory {
            let _ = self.store.write_memory(mem, TRAP_SITE_OFFSET, &[0; 4]);
        }

        let result = (|| {
            let wasm_arg = match (&function.parameter, callback) {
                (ParamType::Value(ty), None) => {
                    self.exports
                        .marshal(&self.engine, &mut self.store, *ty, arg)?
                }
                (ParamType::HostPair { meta, view }, None) => {
                    let GuestValue::HostPair(pair) = arg else {
                        return Err(runtime("host pair requires a (meta, view) tuple"));
                    };
                    let meta =
                        self.exports
                            .marshal(&self.engine, &mut self.store, *meta, &pair.0)?;
                    let Value::I32(len) = self.exports.marshal(
                        &self.engine,
                        &mut self.store,
                        ValueType::View(*view),
                        &pair.1,
                    )?
                    else {
                        return Err(runtime("invalid host view length"));
                    };
                    let meta = match meta {
                        Value::I32(n) => n as u32,
                        Value::F32(bits) => bits,
                        _ => return Err(runtime("host pair metadata must occupy 32 bits")),
                    };
                    Value::I64((u64::from(meta) | (u64::from(len as u32) << 32)) as i64)
                }
                (ParamType::Callback { parameter, result }, Some(callback)) => {
                    let identity = self.next_reference;
                    self.next_reference = identity
                        .checked_add(1)
                        .ok_or_else(|| runtime("callback identities exhausted"))?;
                    let reference = self.store.create_extern_ref(identity).map_err(runtime)?;
                    *self.callback.lock().unwrap() = Some(ActiveCallback {
                        reference,
                        parameter: *parameter,
                        result: *result,
                        callback,
                    });
                    reference
                }
                _ => {
                    return Err(runtime(format!(
                        "export `{name}` expects {}",
                        function.parameter
                    )));
                }
            };
            match self.store.invoke(target, &[wasm_arg]) {
                Ok(RunOutcome::Returned(values)) => match values.as_slice() {
                    [raw] => unmarshal_result(&self.store, memory, result_type, *raw),
                    _ => Err(runtime(format!(
                        "export `{name}` returned {} Wasm values, expected one",
                        values.len()
                    ))),
                },
                Ok(RunOutcome::Exception(ex)) => Err(GuestError::Trap {
                    message: format!("uncaught guest exception: {ex:?}"),
                    trap: None,
                }),
                Ok(RunOutcome::Suspended { tag, .. }) => Err(runtime(format!(
                    "guest suspended at {tag:?}; use the raw runtime API to resume"
                ))),
                Err(err) if err.kind == ErrorKind::Trap => {
                    let (message, trap) =
                        enrich_trap(&self.store, memory, &guest.traps, &err.to_string());
                    Err(GuestError::Trap { message, trap })
                }
                Err(err) => Err(runtime(err)),
            }
        })();

        if let Some(active) = self.callback.lock().unwrap().take() {
            self.store.release_published(&[active.reference]);
        }
        let cleanup = self.cleanup();
        result.and_then(|value| cleanup.map(|()| value))
    }

    fn cleanup(&mut self) -> Result<(), GuestError> {
        if let Some(finish) = self.exports.finish {
            self.store.invoke(finish, &[]).map_err(runtime)?;
        }
        if let Some(reset) = self.exports.reset {
            self.store
                .invoke(reset, &[Value::I32(0)])
                .map_err(runtime)?;
        }
        Ok(())
    }

    pub fn read_constant(&self, name: &str, ty: ScalarType) -> Result<GuestValue, GuestError> {
        let External::Global(global) = self.instance.export(&self.store, name).map_err(runtime)?
        else {
            return Err(runtime(format!("`{name}` is not a Wasm global")));
        };
        unmarshal_scalar(ty, self.store.get_global(global).map_err(runtime)?)
    }

    pub fn invoke_raw(&mut self, name: &str, args: &[Value]) -> Result<RunOutcome, GuestError> {
        let func = self.function(name)?;
        self.store.invoke(func, args).map_err(runtime)
    }
}

fn callback_type_name(ty: ValueType) -> String {
    match ty {
        ValueType::Scalar(scalar) => scalar.to_string().to_ascii_lowercase(),
        ValueType::Array(array) => {
            format!("array_{}", array.element().to_string().to_ascii_lowercase())
        }
        ValueType::View(array) => {
            format!("view_{}", array.element().to_string().to_ascii_lowercase())
        }
    }
}

fn write_trace(
    caller: &mut Caller<'_>,
    args: &[Value],
    exports: &OnceLock<InvocationExports>,
) -> Result<Vec<Value>, GuestError> {
    use std::io::Write;

    let [Value::I32(base), Value::I32(length)] = *args else {
        return Err(runtime("invalid trace arguments"));
    };
    let memory = exports.get().and_then(|exports| exports.memory);
    let value = read_array(
        caller.store(),
        memory,
        ArrayType::U32,
        base as u32,
        length as u32 as usize,
    )?;
    let GuestValue::ArrayU32(scalars) = value else {
        unreachable!("read_array with U32 always returns ArrayU32");
    };
    let message: String = scalars
        .into_iter()
        .map(|scalar| char::from_u32(scalar).unwrap_or(char::REPLACEMENT_CHARACTER))
        .collect();
    let _ = writeln!(std::io::stderr().lock(), "{message}");
    Ok(Vec::new())
}

fn invoke_callback(
    caller: &mut Caller<'_>,
    args: &[Value],
    name: &str,
    active: &Mutex<Option<ActiveCallback>>,
    exports: &OnceLock<InvocationExports>,
    engine: &Engine,
) -> Result<Vec<Value>, GuestError> {
    let [reference, value] = args else {
        return Err(runtime("invalid Foreign invocation argument count"));
    };
    let (param, result, callback) = {
        let locked = active.lock().unwrap();
        let state = locked
            .as_ref()
            .ok_or_else(|| runtime("Foreign invocation has no active callback"))?;
        if *reference != state.reference {
            return Err(runtime("stale Foreign invocation reference"));
        }
        (state.parameter, state.result, Arc::clone(&state.callback))
    };
    if name
        != format!(
            "call_{}_{}",
            callback_type_name(param),
            callback_type_name(result)
        )
    {
        return Err(runtime(
            "Foreign callback signature does not match the import",
        ));
    }
    let exports = exports
        .get()
        .ok_or_else(|| runtime("Foreign invocation during instantiation"))?;
    let store = caller.store();
    let argument = match param {
        ValueType::View(arr) => {
            let Value::I64(packed) = *value else {
                return Err(runtime("invalid Foreign view descriptor"));
            };
            read_array(
                store,
                exports.memory,
                arr,
                packed as u32,
                ((packed as u64) >> 32) as usize,
            )?
        }
        _ => unmarshal_result(store, exports.memory, param, *value)?,
    };
    let value = callback(argument)?;
    Ok(vec![exports.marshal(engine, store, result, &value)?])
}

impl InvocationExports {
    fn marshal(
        &self,
        engine: &Engine,
        store: &mut Store,
        ty: ValueType,
        value: &GuestValue,
    ) -> Result<Value, GuestError> {
        if value.ty()
            != Some(match ty {
                ValueType::View(array) => ValueType::Array(array),
                other => other,
            })
        {
            return Err(runtime(format!("expected {ty}, got {value}")));
        }
        if matches!(ty, ValueType::View(_)) {
            marshal_host_ro_view(engine, store, self.host_ro, value)
        } else {
            marshal_arg(store, self.memory, self.allocate, value)
        }
    }
}

fn enrich_trap(
    store: &Store,
    memory: Option<Memory>,
    traps: &[TrapMetadataEntry],
    raw_msg: &str,
) -> (String, Option<TrapMetadataEntry>) {
    if let Some(mem) = memory {
        if let Ok(bytes) = store.read_memory(mem, TRAP_SITE_OFFSET, 4) {
            let id = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
            if id >= 1 && (id as usize) <= traps.len() {
                let entry = traps[(id - 1) as usize].clone();
                let msg = format!("{} ({raw_msg})", entry.formatted());
                return (msg, Some(entry));
            }
        }
        if let Ok(oom) = store.read_memory(mem, ARENA_OOM_OFFSET, 4) {
            let flag = u32::from_le_bytes([oom[0], oom[1], oom[2], oom[3]]);
            if flag != 0 {
                return (format!("arena out of memory ({raw_msg})"), None);
            }
        }
    }
    (raw_msg.to_string(), None)
}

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

fn marshal_host_ro_view(
    engine: &Engine,
    store: &mut Store,
    host_ro: Option<Memory>,
    arg: &GuestValue,
) -> Result<Value, GuestError> {
    let mem = host_ro
        .ok_or_else(|| GuestError::Runtime("module missing squid:host_ro memory".to_string()))?;
    let (elem_count, bytes) = encode_guest_array_bytes(arg)?;
    let elem_count =
        i32::try_from(elem_count).map_err(|_| runtime("host view element count exceeds i32"))?;
    if bytes.len() > 0xffff_0000 {
        return Err(runtime("host view exceeds the Wasm32 address range"));
    }
    if !bytes.is_empty() && store.write_memory(mem, 0, &bytes).is_err() {
        let pages_needed = bytes.len().div_ceil(65536) as i32;
        // Grow the imported memory to the requested page count.
        const GROW_HELPER: &[u8] = &[
            0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x06, 0x01, 0x60, 0x01, 0x7f,
            0x01, 0x7f, 0x02, 0x0b, 0x01, 0x01, b'm', 0x01, b'm', 0x02, 0x01, 0x00, 0xff, 0xff,
            0x03, 0x03, 0x02, 0x01, 0x00, 0x07, 0x05, 0x01, 0x01, b'g', 0x00, 0x00, 0x0a, 0x0b,
            0x01, 0x09, 0x00, 0x20, 0x00, 0x3f, 0x00, 0x6b, 0x40, 0x00, 0x0b,
        ];
        let helper_mod = engine
            .compile(GROW_HELPER)
            .map_err(|e| GuestError::Runtime(format!("host_ro grow helper compile failed: {e}")))?;
        let mut linker = Linker::new(engine);
        linker
            .define("m", "m", External::Memory(mem))
            .map_err(|e| GuestError::Runtime(format!("host_ro link failed: {e}")))?;
        let helper_inst = linker.instantiate(store, &helper_mod).map_err(|e| {
            GuestError::Runtime(format!("host_ro grow helper instantiate failed: {e}"))
        })?;
        let External::Func(grow_fn) = helper_inst
            .export(store, "g")
            .map_err(|e| GuestError::Runtime(format!("host_ro grow export missing: {e}")))?
        else {
            return Err(GuestError::Runtime(
                "host_ro grow export not a function".to_string(),
            ));
        };
        let _ = store
            .invoke(grow_fn, &[Value::I32(pages_needed)])
            .map_err(|e| GuestError::Runtime(format!("host_ro grow failed: {e}")))?;
        store
            .write_memory(mem, 0, &bytes)
            .map_err(|e| GuestError::Runtime(format!("failed to write squid:host_ro: {e}")))?;
    }
    Ok(Value::I32(elem_count))
}

fn marshal_arg(
    store: &mut Store,
    memory: Option<Memory>,
    allocate: Option<wtime_runtime::Func>,
    arg: &GuestValue,
) -> Result<Value, GuestError> {
    match arg {
        GuestValue::Unit => Ok(Value::I32(0)),
        GuestValue::Bool(b) => Ok(Value::I32(if *b { 1 } else { 0 })),
        GuestValue::U8(v) => Ok(Value::I32(i32::from(*v))),
        GuestValue::I8(v) => Ok(Value::I32(i32::from(*v))),
        GuestValue::U16(v) => Ok(Value::I32(i32::from(*v))),
        GuestValue::I16(v) => Ok(Value::I32(i32::from(*v))),
        GuestValue::U32(v) => Ok(Value::I32(*v as i32)),
        GuestValue::I32(v) => Ok(Value::I32(*v)),
        GuestValue::U64(v) => Ok(Value::I64(*v as i64)),
        GuestValue::I64(v) => Ok(Value::I64(*v)),
        GuestValue::F32(v) => Ok(Value::F32(v.to_bits())),
        GuestValue::F64(v) => Ok(Value::F64(v.to_bits())),
        GuestValue::HostPair(_) => Err(runtime("expected a scalar or array argument")),
        array => {
            let (len, bytes) = encode_guest_array_bytes(array)?;
            write_packet(store, memory, allocate, len, &bytes)
        }
    }
}

fn write_packet(
    store: &mut Store,
    memory: Option<Memory>,
    allocate: Option<wtime_runtime::Func>,
    elem_count: usize,
    elem_bytes: &[u8],
) -> Result<Value, GuestError> {
    let mem =
        memory.ok_or_else(|| GuestError::Runtime("module missing squid:memory".to_string()))?;
    let alloc =
        allocate.ok_or_else(|| GuestError::Runtime("module missing squid:allocate".to_string()))?;
    let raw_bytes = 4usize
        .checked_add(elem_bytes.len())
        .ok_or_else(|| GuestError::Runtime("array packet size overflow".to_string()))?;
    let padded = (raw_bytes + 3) & !3;
    let padded_i32 = i32::try_from(padded)
        .map_err(|_| GuestError::Runtime("array packet exceeds 32-bit range".to_string()))?;
    let outcome = store
        .invoke(alloc, &[Value::I32(padded_i32)])
        .map_err(|e| GuestError::Runtime(format!("squid:allocate failed: {e}")))?;
    let ptr = match outcome {
        RunOutcome::Returned(vals) => match vals.first() {
            Some(Value::I32(p)) => *p as u32,
            _ => {
                return Err(GuestError::Runtime(
                    "squid:allocate did not return i32".to_string(),
                ));
            }
        },
        _ => {
            return Err(GuestError::Runtime(
                "squid:allocate did not return normally".to_string(),
            ));
        }
    };
    if ptr == 0 {
        return Err(runtime("squid:allocate exhausted the transport arena"));
    }
    if !ptr.is_multiple_of(4) {
        return Err(runtime(format!(
            "misaligned transport allocation pointer {ptr}"
        )));
    }
    let mut packet = Vec::with_capacity(padded);
    packet.extend_from_slice(&(elem_count as u32).to_le_bytes());
    packet.extend_from_slice(elem_bytes);
    packet.resize(padded, 0);
    store
        .write_memory(mem, u64::from(ptr), &packet)
        .map_err(|e| GuestError::Runtime(format!("failed to write array packet: {e}")))?;
    Ok(Value::I32(ptr as i32))
}

fn unmarshal_scalar(ty: ScalarType, raw: Value) -> Result<GuestValue, GuestError> {
    match (ty, raw) {
        (ScalarType::Unit, Value::I32(_)) => Ok(GuestValue::Unit),
        (ScalarType::Bool, Value::I32(v)) => Ok(GuestValue::Bool(v != 0)),
        (ScalarType::U8, Value::I32(v)) => Ok(GuestValue::U8((v as u32 & 0xff) as u8)),
        (ScalarType::I8, Value::I32(v)) => Ok(GuestValue::I8((v as u32 & 0xff) as i8)),
        (ScalarType::U16, Value::I32(v)) => Ok(GuestValue::U16((v as u32 & 0xffff) as u16)),
        (ScalarType::I16, Value::I32(v)) => Ok(GuestValue::I16((v as u32 & 0xffff) as i16)),
        (ScalarType::U32, Value::I32(v)) => Ok(GuestValue::U32(v as u32)),
        (ScalarType::I32, Value::I32(v)) => Ok(GuestValue::I32(v)),
        (ScalarType::U64, Value::I64(v)) => Ok(GuestValue::U64(v as u64)),
        (ScalarType::I64, Value::I64(v)) => Ok(GuestValue::I64(v)),
        (ScalarType::F32, Value::F32(bits)) => Ok(GuestValue::F32(f32::from_bits(bits))),
        (ScalarType::F64, Value::F64(bits)) => Ok(GuestValue::F64(f64::from_bits(bits))),
        _ => Err(GuestError::Runtime(format!(
            "unexpected Wasm return value {raw:?} for Squid type {ty}"
        ))),
    }
}

fn unmarshal_result(
    store: &Store,
    memory: Option<Memory>,
    ty: ValueType,
    raw: Value,
) -> Result<GuestValue, GuestError> {
    match ty {
        ValueType::Scalar(s) => unmarshal_scalar(s, raw),
        ValueType::Array(arr) | ValueType::View(arr) => {
            let Value::I32(ptr_i32) = raw else {
                return Err(GuestError::Runtime(format!(
                    "expected i32 pointer for {arr}, got {raw:?}"
                )));
            };
            let ptr = ptr_i32 as u32;
            if ptr == 0 || !ptr.is_multiple_of(4) {
                return Err(runtime(format!("invalid array result pointer {ptr}")));
            }
            let mem = memory
                .ok_or_else(|| GuestError::Runtime("module missing squid:memory".to_string()))?;
            let header = store
                .read_memory(mem, u64::from(ptr), 4)
                .map_err(|e| GuestError::Runtime(format!("failed to read array header: {e}")))?;
            let len = u32::from_le_bytes(header.try_into().unwrap()) as usize;
            read_array(
                store,
                memory,
                arr,
                ptr.checked_add(4)
                    .ok_or_else(|| runtime("array pointer overflow"))?,
                len,
            )
        }
    }
}

fn read_array(
    store: &Store,
    memory: Option<Memory>,
    arr: ArrayType,
    ptr: u32,
    len: usize,
) -> Result<GuestValue, GuestError> {
    let mem = memory.ok_or_else(|| runtime("module missing squid:memory"))?;
    let byte_len = len
        .checked_mul(arr.element_bytes())
        .ok_or_else(|| runtime("array length overflow"))?;
    let payload = store
        .read_memory(mem, u64::from(ptr), byte_len)
        .map_err(runtime)?;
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
