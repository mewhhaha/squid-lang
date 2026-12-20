use super::*;
use crate::wasm_abi::{
    AbiManifest, ArrayType, GuestError, GuestValue, ParamType, TrapMetadataEntry, ValueType,
    WtimeGuest, WtimeInstance, extract_custom_sections,
};
pub use crate::wasm_abi::{HostImportFn, HostImports};
use std::collections::BTreeMap;
use std::sync::Arc;
use wtime_runtime::{Config, Engine, Linker, Module, Store};

#[track_caller]
pub fn compile_and_run<T>(
    source: &str,
    options: &BuildOptions,
    run: impl FnOnce(&mut GuestInstance, &BuildResult) -> T,
) -> T {
    let result = compile_source(source, options).expect("compiler execution failed");
    if result.metrics.memory_coverage.is_some() || result.metrics.memory_live_bytes.is_some() {
        result.assert_no_memory_leak();
    }
    let mut guest = GuestInstance::new(result.wasm()).expect("guest instantiation failed");
    run(&mut guest, &result)
}

/// Public values for ABI tests. String carries UTF-8 bytes over Array U8.
/// Text carries Unicode scalars over Array U32. The compiler supports String
/// results and takes UTF-8 bytes as input through an Array U8 export.
/// Records, general tuples and variants require an application packet codec.
/// Handles are application-defined U32 values.
#[derive(Clone, Debug, PartialEq)]
pub enum AbiValue {
    Unit,
    Bool(bool),
    I8(i8),
    U8(u8),
    I16(i16),
    U16(u16),
    I32(i32),
    U32(u32),
    I64(i64),
    U64(u64),
    F32(f32),
    F64(f64),
    String(String),
    Text(String),
    Bytes(Vec<u8>),
    Array(Vec<AbiValue>),
    View(Vec<AbiValue>),
    Record(BTreeMap<String, AbiValue>),
    Tuple(Vec<AbiValue>),
    Variant {
        tag: String,
        payload: Option<Box<AbiValue>>,
    },
    Handle(u32),
}

macro_rules! convert_values {
    ($(($scalar:ident, $array:ident)),+ $(,)?) => {
        impl AbiValue {
            fn to_guest(&self, ty: ValueType) -> Result<GuestValue, GuestError> {
                let array = match (ty, self) {
                    $( (ValueType::Scalar(crate::wasm_abi::ScalarType::$scalar), Self::$scalar(value)) =>
                        return Ok(GuestValue::$scalar(*value)), )+
                    (ValueType::Scalar(crate::wasm_abi::ScalarType::Unit), Self::Unit) =>
                        return Ok(GuestValue::Unit),
                    (ValueType::Scalar(crate::wasm_abi::ScalarType::Bool), Self::Bool(value)) =>
                        return Ok(GuestValue::Bool(*value)),
                    (ValueType::Scalar(crate::wasm_abi::ScalarType::U32), Self::Handle(value)) =>
                        return Ok(GuestValue::U32(*value)),
                    (ValueType::Array(ArrayType::U8) | ValueType::View(ArrayType::U8), Self::Bytes(bytes)) =>
                        return Ok(GuestValue::ArrayU8(bytes.clone())),
                    (ValueType::Array(ArrayType::U8) | ValueType::View(ArrayType::U8), Self::String(text)) =>
                        return Ok(GuestValue::ArrayU8(text.as_bytes().into())),
                    (ValueType::Array(ArrayType::U32) | ValueType::View(ArrayType::U32), Self::Text(text)) =>
                        return Ok(GuestValue::ArrayU32(text.chars().map(u32::from).collect())),
                    _ => match self {
                        Self::Array(array) | Self::View(array) => array,
                        _ => return Err(GuestError::Runtime(format!("expected {ty}, got {self:?}"))),
                    },
                };
                match ty {
                    $(ValueType::Array(ArrayType::$scalar) | ValueType::View(ArrayType::$scalar) => {
                        let values = array.iter().enumerate().map(|(index, item)| match item {
                            Self::$scalar(value) => Ok(*value),
                            _ => Err(GuestError::Runtime(format!("expected {} at element {index}, got {item:?}",
                                stringify!($scalar)))),
                        }).collect::<Result<_, _>>()?;
                        Ok(GuestValue::$array(values))
                    },)+
                    _ => Err(GuestError::Runtime(format!("expected {ty}, got an array"))),
                }
            }
        }

        impl From<GuestValue> for AbiValue {
            fn from(value: GuestValue) -> Self {
                match value {
                    GuestValue::Unit => Self::Unit,
                    GuestValue::Bool(value) => Self::Bool(value),
                    GuestValue::HostPair(pair) => Self::Tuple(vec![pair.0.into(), pair.1.into()]),
                    $(GuestValue::$scalar(value) => Self::$scalar(value),
                    GuestValue::$array(items) => Self::Array(items.into_iter().map(Self::$scalar).collect()),)+
                }
            }
        }
    };
}

convert_values!(
    (I8, ArrayI8),
    (U8, ArrayU8),
    (I16, ArrayI16),
    (U16, ArrayU16),
    (I32, ArrayI32),
    (U32, ArrayU32),
    (I64, ArrayI64),
    (U64, ArrayU64),
    (F32, ArrayF32),
    (F64, ArrayF64),
);

impl AbiValue {
    pub fn into_bytes(self) -> Result<Vec<u8>, GuestError> {
        match self {
            Self::Bytes(bytes) => Ok(bytes),
            Self::String(text) => Ok(text.into_bytes()),
            Self::Array(items) | Self::View(items) => items
                .into_iter()
                .map(|item| match item {
                    Self::U8(byte) => Ok(byte),
                    _ => Err(GuestError::Runtime(format!("expected U8, got {item:?}"))),
                })
                .collect(),
            _ => Err(GuestError::Runtime(format!("expected bytes, got {self:?}"))),
        }
    }
}

#[derive(Debug)]
pub struct TrapReport {
    pub message: String,
    pub site: Option<TrapMetadataEntry>,
}

pub struct GuestInstance {
    pub guest: WtimeGuest,
    pub runtime: WtimeInstance,
    wasm: Vec<u8>,
}

impl GuestInstance {
    pub fn new(wasm: &[u8]) -> Result<Self, GuestError> {
        Self::with_imports(wasm, Config::default(), &HostImports::default())
    }

    pub fn with_imports(
        wasm: &[u8],
        config: Config,
        imports: &HostImports,
    ) -> Result<Self, GuestError> {
        Self::with_linker(wasm, config, imports, |_, _| Ok(()))
    }

    pub fn with_linker(
        wasm: &[u8],
        config: Config,
        imports: &HostImports,
        configure: impl FnOnce(&mut Store, &mut Linker) -> wtime_runtime::Result<()>,
    ) -> Result<Self, GuestError> {
        let guest = WtimeGuest::compile(wasm, config).map_err(GuestError::Runtime)?;
        let runtime = guest.instantiate_with(imports, configure)?;
        Ok(Self {
            guest,
            runtime,
            wasm: wasm.to_vec(),
        })
    }

    pub fn abi(&self) -> Option<&AbiManifest> {
        self.guest.abi.as_ref()
    }
    pub fn has_host_ro(&self) -> bool {
        matches!(
            self.runtime
                .instance
                .export(&self.runtime.store, "squid:host_ro"),
            Ok(wtime_runtime::External::Memory(_))
        )
    }

    pub fn custom_sections(&self, name: &str) -> Result<Vec<&[u8]>, String> {
        extract_custom_sections(&self.wasm, name)
    }

    pub fn exported_functions(&self) -> impl Iterator<Item = &str> {
        self.guest.exported_functions()
    }

    pub fn call(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> Result<AbiValue, GuestError> {
        let arg = arg.borrow();
        let value = match self.guest.function(name)?.parameter {
            ParamType::Value(ty) => arg.to_guest(ty)?,
            ParamType::HostPair { meta, view } => {
                if let AbiValue::Tuple(values) = arg
                    && let [first, second] = values.as_slice()
                {
                    let first = first.to_guest(meta)?;
                    let second = second.to_guest(ValueType::View(view))?;
                    GuestValue::HostPair(Box::new((first, second)))
                } else {
                    return Err(GuestError::Runtime("expected a (meta, view) tuple".into()));
                }
            }
            ref ty => {
                return Err(GuestError::Runtime(format!(
                    "use call_with_callback for Foreign exports, got {ty}"
                )));
            }
        };
        self.runtime
            .invoke_abi(&self.guest, name, &value)
            .map(Into::into)
    }

    pub fn call_bytes(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> Result<Vec<u8>, GuestError> {
        self.call(name, arg)?.into_bytes()
    }

    pub fn call_string(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> Result<String, GuestError> {
        String::from_utf8(self.call_bytes(name, arg)?)
            .map_err(|e| GuestError::Runtime(e.to_string()))
    }

    pub fn call_text(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> Result<String, GuestError> {
        let AbiValue::Array(values) = self.call(name, arg)? else {
            return Err(GuestError::Runtime("expected Text as Array U32".into()));
        };
        values
            .into_iter()
            .map(|value| match value {
                AbiValue::U32(cp) => char::from_u32(cp)
                    .ok_or_else(|| GuestError::Runtime(format!("invalid Unicode scalar {cp}"))),
                _ => Err(GuestError::Runtime(format!(
                    "expected U32 code point, got {value:?}"
                ))),
            })
            .collect()
    }

    /// Encode and decode an application-specific ABI packet for structured data.
    pub fn call_with_codec(
        &mut self,
        name: &str,
        value: &AbiValue,
        encode: impl FnOnce(&AbiValue) -> Result<AbiValue, GuestError>,
        decode: impl FnOnce(AbiValue) -> Result<AbiValue, GuestError>,
    ) -> Result<AbiValue, GuestError> {
        decode(self.call(name, encode(value)?)?)
    }

    pub fn call_with_callback(
        &mut self,
        name: &str,
        callback: impl Fn(AbiValue) -> Result<AbiValue, GuestError> + Send + Sync + 'static,
    ) -> Result<AbiValue, GuestError> {
        let ParamType::Callback { parameter, result } = self.guest.function(name)?.parameter else {
            return Err(GuestError::Runtime(format!(
                "{name} does not accept a Foreign callback"
            )));
        };
        self.runtime
            .call_with_callback(
                &self.guest,
                name,
                Arc::new(move |value| {
                    let value = if matches!(parameter, ValueType::View(_)) {
                        let AbiValue::Array(values) = value.into() else {
                            unreachable!("decoded callback view is an array")
                        };
                        AbiValue::View(values)
                    } else {
                        value.into()
                    };
                    callback(value)?.to_guest(result)
                }),
            )
            .map(Into::into)
    }

    pub fn read_constant(&self, name: &str) -> Result<AbiValue, GuestError> {
        let constant = self
            .abi()
            .and_then(|abi| abi.constants.iter().find(|c| c.name == name))
            .ok_or_else(|| {
                GuestError::Runtime(format!("constant `{name}` not found in squid:abi"))
            })?;
        self.runtime
            .read_constant(name, constant.ty)
            .map(Into::into)
    }

    #[track_caller]
    pub fn call_expect_trap(
        &mut self,
        name: &str,
        arg: impl std::borrow::Borrow<AbiValue>,
    ) -> TrapReport {
        match self.call(name, arg) {
            Err(GuestError::Trap { message, trap }) => TrapReport {
                message,
                site: trap,
            },
            other => panic!("expected {name} to trap, got {other:?}"),
        }
    }

    pub fn trap_sites(&self) -> &[TrapMetadataEntry] {
        &self.guest.traps
    }
}

pub fn validate_wasm(wasm: &[u8]) -> wtime_runtime::Result<Module> {
    Engine::new(Config::default())?.compile(wasm)
}
