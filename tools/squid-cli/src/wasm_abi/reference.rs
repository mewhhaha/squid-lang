//! Rust reference engine used by the integration tests.
use super::*;
use std::sync::{Arc, Mutex, OnceLock};
use wtime_runtime::{
    Caller, Config, Engine, Error, ErrorKind, External, ExternalKind, ExternalType, Func, Instance,
    Linker, Memory, Module, RunOutcome, Store, ValType, Value,
};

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
        };
        let ResultType::Value(ty) = function.result;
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
        let ResultType::Value(result_type) = function.result;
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
    if let Some(value) = encode_scalar(arg) {
        return Ok(value);
    }
    let (len, bytes) = encode_guest_array_bytes(arg)?;
    write_packet(store, memory, allocate, len, &bytes)
}

fn encode_scalar(arg: &GuestValue) -> Option<Value> {
    Some(match arg {
        GuestValue::Unit => Value::I32(0),
        GuestValue::Bool(b) => Value::I32(if *b { 1 } else { 0 }),
        GuestValue::U8(v) => Value::I32(i32::from(*v)),
        GuestValue::I8(v) => Value::I32(i32::from(*v)),
        GuestValue::U16(v) => Value::I32(i32::from(*v)),
        GuestValue::I16(v) => Value::I32(i32::from(*v)),
        GuestValue::U32(v) => Value::I32(*v as i32),
        GuestValue::I32(v) => Value::I32(*v),
        GuestValue::U64(v) => Value::I64(*v as i64),
        GuestValue::I64(v) => Value::I64(*v),
        GuestValue::F32(v) => Value::F32(v.to_bits()),
        GuestValue::F64(v) => Value::F64(v.to_bits()),
        _ => return None,
    })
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
    decode_array(arr, payload)
}
