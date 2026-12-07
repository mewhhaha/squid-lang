use crate::wasm_abi::{
    AbiFunction, ArrayType, ParamType, ResultType, ScalarType, ValueType, parse_abi_manifest,
};
use std::collections::{HashMap, VecDeque};
use std::io::Write;
use std::process::{Command, Stdio};
use wtime_runtime::{Config, Engine};

const WASM_MAGIC: [u8; 8] = [0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00];

const SEC_CUSTOM: u8 = 0;
const SEC_TYPE: u8 = 1;
const SEC_IMPORT: u8 = 2;
const SEC_FUNCTION: u8 = 3;
const SEC_TABLE: u8 = 4;
const SEC_MEMORY: u8 = 5;
const SEC_GLOBAL: u8 = 6;
const SEC_EXPORT: u8 = 7;
const SEC_START: u8 = 8;
const SEC_ELEMENT: u8 = 9;
const SEC_CODE: u8 = 10;
const SEC_DATA: u8 = 11;
const SEC_DATACOUNT: u8 = 12;

const VAL_I32: u8 = 0x7F;
const VAL_I64: u8 = 0x7E;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum WasiInputKind {
    Unit,
    ArrayU8,
    ArrayU32,
    ViewU8,
    ViewU32,
    StreamViewU8,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum WasmOptLevel {
    /// Default optimization: `-Os --converge` (keeping only if smaller) for WASI,
    /// `-O2` for guest Wasm when `--wasm-opt` is passed.
    #[default]
    Default,
    /// Size optimization (`-Os --converge`), kept only if smaller for WASI.
    Size,
    /// Aggressive size optimization (`-Oz --converge`), kept only if smaller for WASI.
    Oz,
    /// Speed optimization (`-O2`), always kept even if slightly larger.
    O2,
    /// Speed optimization (`-O3`), always kept even if slightly larger.
    O3,
    /// Aggressive speed optimization (`-O4`), always kept even if slightly larger.
    O4,
    /// Skip `wasm-opt` completely.
    None,
}

impl WasmOptLevel {
    pub fn parse(raw: &str) -> Result<Self, String> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "os" | "s" | "size" => Ok(Self::Size),
            "oz" | "z" => Ok(Self::Oz),
            "o2" | "2" => Ok(Self::O2),
            "o3" | "3" => Ok(Self::O3),
            "o4" | "4" => Ok(Self::O4),
            "none" | "o0" | "0" | "off" => Ok(Self::None),
            other => Err(format!(
                "invalid --wasm-opt level `{other}` (expected O2, O3, O4, Os, Oz, or none)"
            )),
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct WasiOptions {
    /// Treat a short `fd_read` (`nread < requested`) as EOF instead of issuing a
    /// trailing zero-byte EOF read. Ideal for regular files and buffered pipes
    /// (such as Wasmtime's `MemoryInputPipe`), avoiding an extra WASI syscall.
    pub short_read_eof: bool,
    /// Binaryen `wasm-opt` optimization tier (`Default` runs `-Os --converge`).
    pub wasm_opt_level: WasmOptLevel,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum StdinAllocMode {
    None,
    DirectMemory { base: u32 },
    AllocRaw(u32),
    TransportAlloc(u32),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum WasiOutputKind {
    Unit,
    Bool,
    U8,
    U32,
    I32,
    U64,
    I64,
    ArrayU8,
    ArrayU32,
}

#[derive(Debug, PartialEq, Eq)]
pub enum WasmOptStatus {
    Applied { before: usize, after: usize },
    Skipped,
    NotFound,
    NotSmaller,
    Failed(String),
}

#[derive(Debug)]
pub struct WasiWrapResult {
    pub wasm_opt: WasmOptStatus,
    pub bytes: Vec<u8>,
    pub export_name: String,
}

#[derive(Default)]
struct ExprRefs {
    funcs: Vec<u32>,
    globals: Vec<u32>,
    uses_tables: bool,
    uses_tail_calls: bool,
    uses_relaxed_simd: bool,
}

#[derive(Default)]
struct WasmFeaturesUsed {
    tail_calls: bool,
    relaxed_simd: bool,
}

struct OrigImport<'a> {
    raw_prefix: &'a [u8], // module, field, kind
    kind: u8,
    rest: &'a [u8],       // payload after kind (for non-tag); for tag: attr byte + type_idx
    tag_attr: u8,
    tag_type_idx: u32,
}

struct OrigGlobal<'a> {
    valtype: u8,
    mutability: u8,
    init_expr: &'a [u8],
}

struct RemapCtx<'a> {
    func_remap: &'a [Option<u32>],
    global_remap: &'a [Option<u32>],
    orig_types: &'a [&'a [u8]],
    type_remap: Vec<Option<u32>>,
    new_types: Vec<Vec<u8>>,
    type_intern: HashMap<Vec<u8>, u32>,
    devirt_call_indirect: Option<(u32, u32)>,
}

impl<'a> RemapCtx<'a> {
    fn new(
        func_remap: &'a [Option<u32>],
        global_remap: &'a [Option<u32>],
        orig_types: &'a [&'a [u8]],
        devirt_call_indirect: Option<(u32, u32)>,
    ) -> Self {
        Self {
            func_remap,
            global_remap,
            orig_types,
            type_remap: vec![None; orig_types.len()],
            new_types: Vec::new(),
            type_intern: HashMap::new(),
            devirt_call_indirect,
        }
    }

    fn intern_type(&mut self, raw: &[u8]) -> u32 {
        if let Some(&idx) = self.type_intern.get(raw) {
            return idx;
        }
        let idx = self.new_types.len() as u32;
        let owned = raw.to_vec();
        self.new_types.push(owned.clone());
        self.type_intern.insert(owned, idx);
        idx
    }

    fn remap_type(&mut self, orig_idx: u32) -> Result<u32, String> {
        let slot = self
            .type_remap
            .get(orig_idx as usize)
            .ok_or_else(|| format!("out-of-range Wasm type index {orig_idx}"))?;
        if let Some(new_idx) = *slot {
            return Ok(new_idx);
        }
        let raw = self
            .orig_types
            .get(orig_idx as usize)
            .ok_or_else(|| format!("out-of-range Wasm type index {orig_idx}"))?;
        let new_idx = self.intern_type(raw);
        self.type_remap[orig_idx as usize] = Some(new_idx);
        Ok(new_idx)
    }

    fn remap_func(&self, orig_idx: u32) -> Result<u32, String> {
        self.func_remap
            .get(orig_idx as usize)
            .and_then(|&v| v)
            .ok_or_else(|| format!("reference to pruned or invalid function index {orig_idx}"))
    }

    fn remap_global(&self, orig_idx: u32) -> Result<u32, String> {
        self.global_remap
            .get(orig_idx as usize)
            .and_then(|&v| v)
            .ok_or_else(|| format!("reference to pruned or invalid global index {orig_idx}"))
    }
}

pub fn wrap_module_as_wasi(
    wasm: &[u8],
    requested_export: Option<&str>,
) -> Result<WasiWrapResult, String> {
    wrap_module_as_wasi_with_options(wasm, requested_export, WasiOptions::default())
}

pub fn wrap_module_as_wasi_with_options(
    wasm: &[u8],
    requested_export: Option<&str>,
    options: WasiOptions,
) -> Result<WasiWrapResult, String> {
    wrap_module_as_wasi_inner(wasm, requested_export, Command::new("wasm-opt"), options)
}

fn wrap_module_as_wasi_inner(
    wasm: &[u8],
    requested_export: Option<&str>,
    optimizer: Command,
    options: WasiOptions,
) -> Result<WasiWrapResult, String> {
    if wasm.len() < 8 || wasm[..8] != WASM_MAGIC {
        return Err("input is not a valid WebAssembly binary".to_string());
    }
    let abi = parse_abi_manifest(wasm)?
        .ok_or_else(|| "module does not contain a squid:abi section".to_string())?;
    let target = select_export(&abi.functions, requested_export)?;

    let sections = parse_sections(wasm)?;
    let single_shot_rodata_end = find_single_shot_rodata_end(&sections);
    let orig_cold_funcs = parse_squid_cold_functions(&sections);

    let input_kind = match &target.parameter {
        ParamType::Value(ValueType::Scalar(ScalarType::Unit)) => WasiInputKind::Unit,
        ParamType::Value(ValueType::Array(ArrayType::U8)) => WasiInputKind::ArrayU8,
        ParamType::Value(ValueType::Array(ArrayType::U32)) => WasiInputKind::ArrayU32,
        ParamType::Value(ValueType::View(ArrayType::U8)) if single_shot_rodata_end.is_some() => {
            WasiInputKind::ViewU8
        }
        ParamType::Value(ValueType::View(ArrayType::U32)) if single_shot_rodata_end.is_some() => {
            WasiInputKind::ViewU32
        }
        ParamType::Callback {
            parameter: ValueType::Scalar(ScalarType::U32),
            result: ValueType::View(ArrayType::U8),
        } if single_shot_rodata_end.is_some() => WasiInputKind::StreamViewU8,
        other => {
            return Err(format!(
                "WASI export `{}` has unsupported parameter type `{other}` (expected `Unit`, `Text` (`#[U32]`), `#[U8]`, `&[U8]`, `&[U32]`, or `U32 -> &[U8]`)",
                target.name
            ));
        }
    };

    let output_kind = match &target.result {
        ResultType::Value(ValueType::Scalar(ScalarType::Unit)) => WasiOutputKind::Unit,
        ResultType::Value(ValueType::Scalar(ScalarType::Bool)) => WasiOutputKind::Bool,
        ResultType::Value(ValueType::Scalar(ScalarType::U8)) => WasiOutputKind::U8,
        ResultType::Value(ValueType::Scalar(ScalarType::U32)) => WasiOutputKind::U32,
        ResultType::Value(ValueType::Scalar(ScalarType::I32)) => WasiOutputKind::I32,
        ResultType::Value(ValueType::Scalar(ScalarType::U64)) => WasiOutputKind::U64,
        ResultType::Value(ValueType::Scalar(ScalarType::I64)) => WasiOutputKind::I64,
        ResultType::Value(ValueType::Array(ArrayType::U8)) => WasiOutputKind::ArrayU8,
        ResultType::Value(ValueType::Array(ArrayType::U32)) => WasiOutputKind::ArrayU32,
        other => {
            return Err(format!(
                "WASI export `{}` has unsupported return type `{other}` (expected integer, `Bool`, `Unit`, `Text`, or `#[U8]`)",
                target.name
            ));
        }
    };

    let allow_stream_host = input_kind == WasiInputKind::StreamViewU8;
    let (orig_imports, stream_host_import_idx, orig_imported_func_count) =
        match sections.iter().find(|s| s.id == SEC_IMPORT) {
            Some(sec) => parse_imports(sec.payload, allow_stream_host)?,
            None => (Vec::new(), None, 0),
        };
    let memory = sections.iter().find(|s| s.id == SEC_MEMORY);
    let private_memory = memory
        .map(|s| check_defined_wasi_memories(s.payload))
        .transpose()?
        .unwrap_or(false)
        && !orig_imports.iter().any(|i| i.kind == 2);
    let strip_trap_sites = abi.version == 8 && private_memory;
    let imported_table_count = orig_imports.iter().filter(|i| i.kind == 0x01).count();
    let imported_global_count = orig_imports.iter().filter(|i| i.kind == 0x03).count();

    let exports = match sections.iter().find(|s| s.id == SEC_EXPORT) {
        Some(sec) => parse_exports(sec.payload)?,
        None => Vec::new(),
    };
    if exports.iter().any(|e| e.name == "_start") {
        return Err("module already exports `_start`".to_string());
    }

    let target_fn_orig = exports
        .iter()
        .find(|e| e.kind == 0x00 && e.name == target.name)
        .map(|e| e.index)
        .ok_or_else(|| format!("Wasm export `{}` not found", target.name))?;

    let alloc_fn_orig = exports
        .iter()
        .find(|e| e.kind == 0x00 && e.name == "squid:allocate")
        .map(|e| e.index);
    let alloc_raw_fn_orig = exports
        .iter()
        .find(|e| e.kind == 0x00 && e.name == "squid:alloc_raw")
        .map(|e| e.index);

    let need_stdin = !matches!(input_kind, WasiInputKind::Unit | WasiInputKind::StreamViewU8);
    let is_view_input = matches!(input_kind, WasiInputKind::ViewU8 | WasiInputKind::ViewU32);
    if need_stdin && !is_view_input {
        if single_shot_rodata_end.is_some() && alloc_raw_fn_orig.is_none() {
            return Err(
                "single-shot module takes an array/Text input but does not export `squid:alloc_raw`"
                    .to_string(),
            );
        }
        if single_shot_rodata_end.is_none() && alloc_fn_orig.is_none() {
            return Err(
                "module takes an array/Text input but does not export `squid:allocate`".to_string(),
            );
        }
    }

    let orig_types = match sections.iter().find(|s| s.id == SEC_TYPE) {
        Some(sec) => parse_type_entries(sec.payload)?,
        None => Vec::new(),
    };
    let orig_func_types = match sections.iter().find(|s| s.id == SEC_FUNCTION) {
        Some(sec) => parse_u32_vec(sec.payload)?,
        None => Vec::new(),
    };
    let orig_func_bodies = match sections.iter().find(|s| s.id == SEC_CODE) {
        Some(sec) => parse_code_bodies(sec.payload)?,
        None => Vec::new(),
    };
    if orig_func_types.len() != orig_func_bodies.len() {
        return Err(format!(
            "function section count ({}) does not match code section count ({})",
            orig_func_types.len(),
            orig_func_bodies.len()
        ));
    }
    let orig_func_count = orig_func_types.len();
    let total_orig_funcs = orig_imported_func_count as usize + orig_func_count;

    let orig_globals = match sections.iter().find(|s| s.id == SEC_GLOBAL) {
        Some(sec) => parse_globals(sec.payload)?,
        None => Vec::new(),
    };
    let orig_start_fn = match sections.iter().find(|s| s.id == SEC_START) {
        Some(sec) => {
            let mut r = ByteReader::new(sec.payload);
            Some(r.u32_leb()?)
        }
        None => None,
    };
    let orig_elem_payload = sections.iter().find(|s| s.id == SEC_ELEMENT).map(|s| s.payload);
    let orig_data_payload = sections.iter().find(|s| s.id == SEC_DATA).map(|s| s.payload);

    // For single-shot streaming stdin (`U32 -> &[U8]`), unwrap the exported `externref`
    // adapter to call the inner Squid function directly and replace the sole host callback
    // adapter (`squid:host/1.call_u32_view_u8`) with a Page-0 WASI `fd_read` chunk reader.
    let (entry_fn_orig, stream_adapter_orig, devirt_orig) =
        if input_kind == WasiInputKind::StreamViewU8 {
            let host_imp = stream_host_import_idx.ok_or_else(|| {
                "streaming WASI export is missing `squid:host/1.call_u32_view_u8` import".to_string()
            })?;
            let wrapper_def = target_fn_orig
                .checked_sub(orig_imported_func_count)
                .ok_or_else(|| "streaming WASI export cannot be an imported function".to_string())?
                as usize;
            let mut wrap_refs = ExprRefs::default();
            scan_function_body(orig_func_bodies[wrapper_def], &mut wrap_refs, None)?;
            let inner_fn = wrap_refs
                .funcs
                .iter()
                .rev()
                .copied()
                .find(|&f| f >= orig_imported_func_count)
                .ok_or_else(|| {
                    "streaming WASI export wrapper does not call an inner function".to_string()
                })?;
            let inner_sig = orig_types
                .get(orig_func_types[(inner_fn - orig_imported_func_count) as usize] as usize)
                .copied()
                .ok_or_else(|| "invalid inner streaming function type".to_string())?;
            if inner_sig.len() < 4 || inner_sig[0..4] != [0x60, 2, VAL_I32, VAL_I32] {
                return Err(
                    "streaming WASI inner function must accept `(i32, i32)` closure arguments"
                        .to_string(),
                );
            }

            let expected_adapter_sig = [0x60, 2, VAL_I32, VAL_I32, 4, VAL_I32, VAL_I32, VAL_I32, VAL_I32];
            let mut adapter_matches = Vec::new();
            for (def_i, body) in orig_func_bodies.iter().enumerate() {
                let mut refs = ExprRefs::default();
                scan_function_body(body, &mut refs, None)?;
                if refs.funcs.contains(&host_imp) {
                    adapter_matches.push(orig_imported_func_count + def_i as u32);
                }
            }
            if adapter_matches.len() != 1 {
                return Err(format!(
                    "expected 1 streaming host callback adapter, found {}",
                    adapter_matches.len()
                ));
            }
            let adapter_fn = adapter_matches[0];
            let adapter_type_idx = orig_func_types[(adapter_fn - orig_imported_func_count) as usize];
            if orig_types.get(adapter_type_idx as usize).copied() != Some(&expected_adapter_sig) {
                return Err("unexpected streaming host callback adapter signature".to_string());
            }
            let devirt = orig_elem_payload
                .and_then(sole_active_elem_func)
                .filter(|&sole| sole == adapter_fn)
                .map(|_| (adapter_type_idx, adapter_fn));
            (inner_fn, Some(adapter_fn), devirt)
        } else {
            (target_fn_orig, None, None)
        };

    // 1. Reachability analysis from WASI entry roots (prunes unused Squid runtime helpers & globals).
    let mut live_funcs = vec![false; total_orig_funcs];
    let mut live_globals = vec![false; imported_global_count + orig_globals.len()];
    for g in live_globals.iter_mut().take(imported_global_count) {
        *g = true;
    }
    let mut func_queue = VecDeque::new();
    let mut global_queue = VecDeque::new();
    let mut keep_tables = imported_table_count > 0;
    let mut elem_scanned = false;
    let mut features = WasmFeaturesUsed::default();

    let enqueue_func = |idx: u32, live: &mut [bool], q: &mut VecDeque<u32>| -> Result<(), String> {
        if idx < orig_imported_func_count {
            return Err(format!(
                "reachable reference to pruned host import function {idx}"
            ));
        }
        let slot = live
            .get_mut(idx as usize)
            .ok_or_else(|| format!("out-of-range function index {idx}"))?;
        if !*slot {
            *slot = true;
            q.push_back(idx);
        }
        Ok(())
    };
    let enqueue_global = |idx: u32, live: &mut [bool], q: &mut VecDeque<u32>| -> Result<(), String> {
        let slot = live
            .get_mut(idx as usize)
            .ok_or_else(|| format!("out-of-range global index {idx}"))?;
        if !*slot {
            *slot = true;
            q.push_back(idx);
        }
        Ok(())
    };

    enqueue_func(entry_fn_orig, &mut live_funcs, &mut func_queue)?;
    if let Some(start_idx) = orig_start_fn {
        enqueue_func(start_idx, &mut live_funcs, &mut func_queue)?;
    }
    if let Some(data_payload) = orig_data_payload {
        let mut refs = ExprRefs::default();
        scan_data_section(data_payload, &mut refs)?;
        for f in refs.funcs {
            enqueue_func(f, &mut live_funcs, &mut func_queue)?;
        }
        for g in refs.globals {
            enqueue_global(g, &mut live_globals, &mut global_queue)?;
        }
    }
    if keep_tables && let Some(elem_payload) = orig_elem_payload {
        elem_scanned = true;
        let mut refs = ExprRefs::default();
        scan_element_section(elem_payload, &mut refs)?;
        for f in refs.funcs {
            enqueue_func(f, &mut live_funcs, &mut func_queue)?;
        }
        for g in refs.globals {
            enqueue_global(g, &mut live_globals, &mut global_queue)?;
        }
    }

    let drain_reachability = |live_funcs: &mut [bool],
                              live_globals: &mut [bool],
                              func_queue: &mut VecDeque<u32>,
                              global_queue: &mut VecDeque<u32>,
                              keep_tables: &mut bool,
                              elem_scanned: &mut bool,
                              features: &mut WasmFeaturesUsed|
     -> Result<(), String> {
        while !func_queue.is_empty() || !global_queue.is_empty() {
            while let Some(fi) = func_queue.pop_front() {
                if Some(fi) == stream_adapter_orig {
                    continue;
                }
                let def_i = (fi - orig_imported_func_count) as usize;
                let mut refs = ExprRefs::default();
                scan_function_body(orig_func_bodies[def_i], &mut refs, devirt_orig)?;
                features.tail_calls |= refs.uses_tail_calls;
                features.relaxed_simd |= refs.uses_relaxed_simd;
                for f in refs.funcs {
                    enqueue_func(f, live_funcs, func_queue)?;
                }
                for g in refs.globals {
                    enqueue_global(g, live_globals, global_queue)?;
                }
                if refs.uses_tables {
                    *keep_tables = true;
                    if !*elem_scanned && let Some(elem_payload) = orig_elem_payload {
                        *elem_scanned = true;
                        let mut elem_refs = ExprRefs::default();
                        scan_element_section(elem_payload, &mut elem_refs)?;
                        for f in elem_refs.funcs {
                            enqueue_func(f, live_funcs, func_queue)?;
                        }
                        for g in elem_refs.globals {
                            enqueue_global(g, live_globals, global_queue)?;
                        }
                    }
                }
            }
            while let Some(gi) = global_queue.pop_front() {
                if (gi as usize) >= imported_global_count {
                    let mut refs = ExprRefs::default();
                    let mut r =
                        ByteReader::new(orig_globals[gi as usize - imported_global_count].init_expr);
                    scan_expr(&mut r, &mut refs, None)?;
                    for f in refs.funcs {
                        enqueue_func(f, live_funcs, func_queue)?;
                    }
                    for g in refs.globals {
                        enqueue_global(g, live_globals, global_queue)?;
                    }
                }
            }
        }
        Ok(())
    };

    drain_reachability(
        &mut live_funcs,
        &mut live_globals,
        &mut func_queue,
        &mut global_queue,
        &mut keep_tables,
        &mut elem_scanned,
        &mut features,
    )?;

    // Choose the leanest stdin allocation strategy compatible with the target's own arena usage.
    let stdin_alloc_orig = if !need_stdin {
        StdinAllocMode::None
    } else if let Some(rodata_end) = single_shot_rodata_end {
        if is_view_input {
            // If `solve` itself reaches `squid:alloc_raw`, coordinate via `alloc_raw` so
            // allocations never overlap stdin; otherwise read directly into linear memory
            // with zero runtime helpers and zero globals.
            let target_uses_arena = alloc_raw_fn_orig
                .is_some_and(|idx| live_funcs.get(idx as usize).copied().unwrap_or(false));
            if target_uses_arena {
                let raw_idx = alloc_raw_fn_orig.unwrap();
                StdinAllocMode::AllocRaw(raw_idx)
            } else {
                StdinAllocMode::DirectMemory { base: rodata_end }
            }
        } else {
            let raw_idx = alloc_raw_fn_orig.unwrap();
            enqueue_func(raw_idx, &mut live_funcs, &mut func_queue)?;
            drain_reachability(
                &mut live_funcs,
                &mut live_globals,
                &mut func_queue,
                &mut global_queue,
                &mut keep_tables,
                &mut elem_scanned,
                &mut features,
            )?;
            StdinAllocMode::AllocRaw(raw_idx)
        }
    } else {
        let alloc_idx = alloc_fn_orig.unwrap();
        enqueue_func(alloc_idx, &mut live_funcs, &mut func_queue)?;
        drain_reachability(
            &mut live_funcs,
            &mut live_globals,
            &mut func_queue,
            &mut global_queue,
            &mut keep_tables,
            &mut elem_scanned,
            &mut features,
        )?;
        StdinAllocMode::TransportAlloc(alloc_idx)
    };

    // 2. Assign compact indices for WASI imports, surviving functions, and surviving globals.
    let need_fd_read = !matches!(input_kind, WasiInputKind::Unit);
    let need_fd_write = !matches!(output_kind, WasiOutputKind::Unit);
    let mut wasi_import_count = 0u32;
    let fd_read_fn = if need_fd_read {
        let idx = wasi_import_count;
        wasi_import_count += 1;
        Some(idx)
    } else {
        None
    };
    let fd_write_fn = if need_fd_write {
        let idx = wasi_import_count;
        wasi_import_count += 1;
        Some(idx)
    } else {
        None
    };

    let mut func_remap = vec![None; total_orig_funcs];
    let mut next_func_idx = wasi_import_count;
    let mut live_func_list = Vec::new();
    for (orig_i, &is_live) in live_funcs.iter().enumerate() {
        if is_live {
            func_remap[orig_i] = Some(next_func_idx);
            live_func_list.push(orig_i);
            next_func_idx += 1;
        }
    }
    let start_fn_idx = next_func_idx;

    let mut global_remap = vec![None; imported_global_count + orig_globals.len()];
    for (i, slot) in global_remap.iter_mut().take(imported_global_count).enumerate() {
        *slot = Some(i as u32);
    }
    let mut next_global_idx = imported_global_count as u32;
    let mut live_global_list = Vec::new();
    for i in 0..orig_globals.len() {
        if live_globals[imported_global_count + i] {
            global_remap[imported_global_count + i] = Some(next_global_idx);
            live_global_list.push(i);
            next_global_idx += 1;
        }
    }

    let devirt_remapped = match devirt_orig {
        Some((orig_type_idx, orig_adapter_fn)) => {
            func_remap[orig_adapter_fn as usize].map(|new_fn| (orig_type_idx, new_fn))
        }
        None => None,
    };
    let mut ctx = RemapCtx::new(&func_remap, &global_remap, &orig_types, devirt_remapped);

    // 3. Build rewritten sections while interning only referenced types.
    let new_import_sec = if wasi_import_count > 0 || !orig_imports.is_empty() {
        let mut import_body = Vec::new();
        if need_fd_read || need_fd_write {
            let wasi_io_type_idx =
                ctx.intern_type(&[0x60, 4, VAL_I32, VAL_I32, VAL_I32, VAL_I32, 1, VAL_I32]);
            if need_fd_read {
                encode_name(&mut import_body, "wasi_snapshot_preview1");
                encode_name(&mut import_body, "fd_read");
                import_body.push(0x00);
                encode_u32_leb(&mut import_body, wasi_io_type_idx);
            }
            if need_fd_write {
                encode_name(&mut import_body, "wasi_snapshot_preview1");
                encode_name(&mut import_body, "fd_write");
                import_body.push(0x00);
                encode_u32_leb(&mut import_body, wasi_io_type_idx);
            }
        }
        for imp in &orig_imports {
            import_body.extend_from_slice(imp.raw_prefix);
            if imp.kind == 0x04 {
                import_body.push(imp.tag_attr);
                let ti = ctx.remap_type(imp.tag_type_idx)?;
                encode_u32_leb(&mut import_body, ti);
            } else {
                import_body.extend_from_slice(imp.rest);
            }
        }
        Some(encode_vec_section(
            wasi_import_count + orig_imports.len() as u32,
            &import_body,
        ))
    } else {
        None
    };

    let mut func_body = Vec::new();
    for &orig_i in &live_func_list {
        let def_i = orig_i - orig_imported_func_count as usize;
        let ti = ctx.remap_type(orig_func_types[def_i])?;
        encode_u32_leb(&mut func_body, ti);
    }
    let start_type_idx = ctx.intern_type(&[0x60, 0, 0]);
    encode_u32_leb(&mut func_body, start_type_idx);
    let new_func_sec = encode_vec_section((live_func_list.len() + 1) as u32, &func_body);

    // When a single-shot module uses no runtime globals or allocators and keeps
    // static data/.bss/stdin at or above byte 256, page-0 [0..224) is unused;
    // placing scratch at 0 keeps iov/count/decimal addresses in 1-byte SLEB128.
    // Streaming single-shot modules also keep page-0 [0..224) free (arena/rodata start >= 2048).
    let runtime_free_low = single_shot_rodata_end.is_some_and(|b| b >= 256)
        && !matches!(
            stdin_alloc_orig,
            StdinAllocMode::AllocRaw(_) | StdinAllocMode::TransportAlloc(_)
        )
        && live_globals.iter().all(|&g| !g);
    let low_scratch = runtime_free_low
        || (input_kind == WasiInputKind::StreamViewU8
            && single_shot_rodata_end.is_some_and(|b| b >= 256));

    let new_mem_sec = match memory {
        Some(sec) => {
            let mut r = ByteReader::new(sec.payload);
            let stripped = match (r.u32_leb(), r.byte(), r.u32_leb()) {
                (Ok(1), Ok(0x01), Ok(min)) if runtime_free_low => {
                    // Runtime-free single-shot modules do not depend on Squid's ABI-8
                    // page cap; omitting the max limit saves 2 bytes.
                    let mut m = Vec::new();
                    encode_u32_leb(&mut m, 1);
                    m.push(0x00);
                    encode_u32_leb(&mut m, min);
                    Some(m)
                }
                _ => None,
            };
            stripped.unwrap_or_else(|| sec.payload.to_vec())
        }
        None => {
            // Scalar-only Squid module without memory: add 1 scratch page for WASI I/O.
            let mut m = Vec::new();
            encode_u32_leb(&mut m, 1);
            m.push(0x00);
            encode_u32_leb(&mut m, 1);
            m
        }
    };

    let new_global_sec = if !live_global_list.is_empty() {
        let mut out = Vec::new();
        encode_u32_leb(&mut out, live_global_list.len() as u32);
        for &gi in &live_global_list {
            let g = &orig_globals[gi];
            out.push(g.valtype);
            out.push(g.mutability);
            let mut r = ByteReader::new(g.init_expr);
            rewrite_expr(&mut r, &mut out, &mut ctx)?;
        }
        Some(out)
    } else {
        None
    };

    // Standalone WASI module only needs `memory` and `_start`.
    let new_exports = [
        ExportEntry {
            name: "memory".to_string(),
            kind: 0x02,
            index: 0,
        },
        ExportEntry {
            name: "_start".to_string(),
            kind: 0x00,
            index: start_fn_idx,
        },
    ];
    let new_export_sec = encode_exports(&new_exports);

    let new_start_sec = match orig_start_fn {
        Some(idx) => {
            let mut out = Vec::new();
            encode_u32_leb(&mut out, ctx.remap_func(idx)?);
            Some(out)
        }
        None => None,
    };

    let new_elem_sec = if keep_tables {
        match orig_elem_payload {
            Some(payload) => Some(rewrite_element_section(payload, &mut ctx)?),
            None => None,
        }
    } else {
        None
    };

    let new_data_sec = match orig_data_payload {
        Some(payload) => Some(rewrite_data_section(payload, &mut ctx)?),
        None => None,
    };

    let target_fn_new = ctx.remap_func(entry_fn_orig)?;
    // When a runtime-free single-shot module has no static `.bss`/`.rodata`
    // (rodata_end == 2048 and no data section) and returns a scalar (so stdin is
    // dead before output formatting writes `[16..64)`), start DirectMemory stdin
    // right after `[0..12)` iov/count at byte 16 (1-byte SLEB128 `41 10`).
    let low_stdin_base = runtime_free_low
        && single_shot_rodata_end == Some(2048)
        && orig_data_payload.is_none()
        && !matches!(
            output_kind,
            WasiOutputKind::ArrayU8 | WasiOutputKind::ArrayU32
        );
    let stdin_alloc = match stdin_alloc_orig {
        StdinAllocMode::None => StdinAllocMode::None,
        StdinAllocMode::DirectMemory { base } => StdinAllocMode::DirectMemory {
            base: if low_stdin_base { 16 } else { base },
        },
        StdinAllocMode::AllocRaw(idx) => StdinAllocMode::AllocRaw(ctx.remap_func(idx)?),
        StdinAllocMode::TransportAlloc(idx) => StdinAllocMode::TransportAlloc(ctx.remap_func(idx)?),
    };
    let scratch_base = if low_scratch { 0 } else { SCRATCH_BASE };
    let start_body = build_wasi_start_body(StartBuildParams {
        target_fn: target_fn_new,
        stdin_alloc,
        fd_read_fn,
        fd_write_fn,
        input_kind,
        output_kind,
        scratch_base,
        short_read_eof: options.short_read_eof,
    });

    // Choose Page-0 chunk buffer geometry for streaming callbacks:
    // - [0..16): WASI iov, nread, eof_flag
    // - [16..2032) (2016 B = 63*32) when owner_table [1024..2048) and trap sites are unused
    // - [16..1008) (992 B = 31*32) when owner_table is live but trap sites are stripped
    // - [16..624)  (608 B = 19*32) otherwise (stays below ARENA_OOM_OFFSET = 640)
    let stream_chunk_base = scratch_base + 16;
    let stream_chunk_cap = if low_scratch {
        let owner_table_free = strip_trap_sites
            && single_shot_rodata_end.is_some_and(|b| b >= 2048)
            && !live_globals.first().copied().unwrap_or(false);
        if owner_table_free {
            2016
        } else if strip_trap_sites {
            992
        } else {
            608
        }
    } else {
        192
    };

    let mut new_code_sec = Vec::new();
    encode_u32_leb(&mut new_code_sec, (live_func_list.len() + 1) as u32);
    for &orig_i in &live_func_list {
        let rewritten = if Some(orig_i as u32) == stream_adapter_orig {
            let fd_read = fd_read_fn.expect("StreamViewU8 requires fd_read");
            build_stream_adapter_body(
                fd_read,
                stream_chunk_base,
                stream_chunk_cap,
                scratch_base,
                options.short_read_eof,
            )
        } else {
            let def_i = orig_i - orig_imported_func_count as usize;
            let signature = orig_types[orig_func_types[def_i] as usize]; // checked by remap_type above
            let params = ByteReader::new(&signature[1..]).u32_leb()?;
            rewrite_function_body(orig_func_bodies[def_i], params, strip_trap_sites, &mut ctx)?
        };
        encode_u32_leb(&mut new_code_sec, rewritten.len() as u32);
        new_code_sec.extend_from_slice(&rewritten);
    }
    encode_u32_leb(&mut new_code_sec, start_body.len() as u32);
    new_code_sec.extend_from_slice(&start_body);

    let mut type_body = Vec::new();
    for ty in &ctx.new_types {
        type_body.extend_from_slice(ty);
    }
    let new_type_sec = encode_vec_section(ctx.new_types.len() as u32, &type_body);

    // 4. Assemble final stripped module in canonical Wasm section order (no custom sections).
    let mut out = Vec::with_capacity(new_code_sec.len() + 256);
    out.extend_from_slice(&WASM_MAGIC);
    write_section(&mut out, SEC_TYPE, &new_type_sec);
    if let Some(sec) = &new_import_sec {
        write_section(&mut out, SEC_IMPORT, sec);
    }
    write_section(&mut out, SEC_FUNCTION, &new_func_sec);
    if keep_tables && let Some(sec) = sections.iter().find(|s| s.id == SEC_TABLE) {
        write_section(&mut out, SEC_TABLE, sec.payload);
    }
    write_section(&mut out, SEC_MEMORY, &new_mem_sec);
    if let Some(sec) = &new_global_sec {
        write_section(&mut out, SEC_GLOBAL, sec);
    }
    write_section(&mut out, SEC_EXPORT, &new_export_sec);
    if let Some(sec) = &new_start_sec {
        write_section(&mut out, SEC_START, sec);
    }
    if let Some(sec) = &new_elem_sec {
        write_section(&mut out, SEC_ELEMENT, sec);
    }
    if let Some(sec) = sections.iter().find(|s| s.id == SEC_DATACOUNT) {
        write_section(&mut out, SEC_DATACOUNT, sec.payload);
    }
    write_section(&mut out, SEC_CODE, &new_code_sec);
    if let Some(sec) = &new_data_sec {
        write_section(&mut out, SEC_DATA, sec);
    }

    // Validate the emitted WASI module immediately with wtime's Wasm validator.
    let engine = Engine::new(Config::default())
        .map_err(|e| format!("wtime engine error while validating WASI output: {e}"))?;
    engine
        .compile(&out)
        .map_err(|e| format!("generated WASI module failed Wasm validation: {e}"))?;

    let mut cold_funcs: Vec<u32> = orig_cold_funcs
        .into_iter()
        .filter_map(|orig_idx| func_remap.get(orig_idx as usize).and_then(|&v| v))
        .collect();
    cold_funcs.sort_unstable();
    cold_funcs.dedup();

    // Optional optimization via `wasm-opt` when installed on PATH; preserve `@[cold]`/`@[noinline]`
    // functions from single-caller inlining via temporary Wasm name-section annotations.
    let wasm_opt = try_optimize_with_wasm_opt(
        optimizer,
        &mut out,
        &features,
        &engine,
        options.wasm_opt_level,
        &cold_funcs,
    );
    Ok(WasiWrapResult {
        wasm_opt,
        bytes: out,
        export_name: target.name.clone(),
    })
}

fn try_optimize_with_wasm_opt(
    mut cmd: Command,
    wasm: &mut Vec<u8>,
    features: &WasmFeaturesUsed,
    engine: &Engine,
    level: WasmOptLevel,
    cold_funcs: &[u32],
) -> WasmOptStatus {
    if level == WasmOptLevel::None {
        return WasmOptStatus::Skipped;
    }
    cmd.args(WASM_OPT_BASE_FEATURES);
    if features.tail_calls {
        cmd.arg("--enable-tail-call");
    }
    if features.relaxed_simd {
        cmd.arg("--enable-relaxed-simd");
    }
    // Binaryen applies `--no-inline` relative to pass order, so it MUST precede `-O*`.
    let named_input = if !cold_funcs.is_empty() {
        cmd.arg("--no-inline=__squid_cold_*");
        Some(append_cold_name_section(wasm, cold_funcs))
    } else {
        None
    };
    let require_smaller = match level {
        WasmOptLevel::Default | WasmOptLevel::Size => {
            cmd.args(["-Os", "--converge"]);
            true
        }
        WasmOptLevel::Oz => {
            cmd.args(["-Oz", "--converge"]);
            true
        }
        WasmOptLevel::O2 => {
            cmd.arg("-O2");
            false
        }
        WasmOptLevel::O3 => {
            cmd.arg("-O3");
            false
        }
        WasmOptLevel::O4 => {
            cmd.arg("-O4");
            false
        }
        WasmOptLevel::None => unreachable!(),
    };
    cmd.args([
        "--strip-debug",
        "--strip-producers",
        "--strip-target-features",
    ]);

    let input_slice = named_input.as_deref().unwrap_or(wasm.as_slice());
    let optimized = match run_wasm_opt(cmd, input_slice, engine) {
        Ok(bytes) => bytes,
        Err(WasmOptError::NotFound) => return WasmOptStatus::NotFound,
        Err(WasmOptError::Failed(reason)) => return WasmOptStatus::Failed(reason),
    };
    let before = wasm.len();
    let after = optimized.len();
    if require_smaller && after >= before {
        return WasmOptStatus::NotSmaller;
    }
    *wasm = optimized;
    WasmOptStatus::Applied { before, after }
}

const WASM_OPT_BASE_FEATURES: &[&str] = &[
    "--enable-bulk-memory",
    "--enable-reference-types",
    "--enable-simd",
    "--enable-multivalue",
    "--enable-sign-ext",
    "--enable-nontrapping-float-to-int",
    "--enable-mutable-globals",
];

pub fn optimize_guest_wasm(wasm: &[u8], compiler_options: &[String]) -> Result<Vec<u8>, String> {
    optimize_guest_wasm_with_level(wasm, compiler_options, WasmOptLevel::Default)
}

pub fn optimize_guest_wasm_with_level(
    wasm: &[u8],
    compiler_options: &[String],
    level: WasmOptLevel,
) -> Result<Vec<u8>, String> {
    if level == WasmOptLevel::None {
        return Ok(wasm.to_vec());
    }
    let sections = parse_sections(wasm)?;
    let cold_funcs = parse_squid_cold_functions(&sections);
    let had_name_section = sections.iter().any(|sec| {
        sec.id == SEC_CUSTOM && ByteReader::new(sec.payload).name().ok().as_deref() == Some("name")
    });
    let mut cmd = Command::new("wasm-opt");
    cmd.args(WASM_OPT_BASE_FEATURES);
    for option in compiler_options {
        match option.as_str() {
            "--tail-calls" => {
                cmd.arg("--enable-tail-call");
            }
            "--relaxed-simd" => {
                cmd.arg("--enable-relaxed-simd");
            }
            "--wasm3" => {
                cmd.args(["--enable-tail-call", "--enable-relaxed-simd"]);
            }
            "--memory64" => {
                cmd.arg("--enable-memory64");
            }
            _ => {}
        }
    }
    let named_input = if !cold_funcs.is_empty() && !had_name_section {
        cmd.arg("--no-inline=__squid_cold_*");
        Some(append_cold_name_section(wasm, &cold_funcs))
    } else {
        None
    };
    match level {
        WasmOptLevel::Default | WasmOptLevel::O2 => {
            cmd.arg("-O2");
        }
        WasmOptLevel::O3 => {
            cmd.arg("-O3");
        }
        WasmOptLevel::O4 => {
            cmd.arg("-O4");
        }
        WasmOptLevel::Size => {
            cmd.args(["-Os", "--converge"]);
        }
        WasmOptLevel::Oz => {
            cmd.args(["-Oz", "--converge"]);
        }
        WasmOptLevel::None => unreachable!(),
    }
    let engine = Engine::new(Config::default()).map_err(|e| e.to_string())?;
    let input_slice = named_input.as_deref().unwrap_or(wasm);
    let mut optimized = run_wasm_opt(cmd, input_slice, &engine).map_err(|error| match error {
        WasmOptError::NotFound => "wasm-opt not found on PATH".into(),
        WasmOptError::Failed(reason) => reason,
    })?;
    if named_input.is_some() {
        optimized = strip_name_sections(&optimized)?;
    }
    validate_guest_optimization(wasm, &optimized)?;
    Ok(optimized)
}

fn parse_squid_cold_functions(sections: &[Section<'_>]) -> Vec<u32> {
    let mut out = Vec::new();
    for sec in sections {
        if sec.id != SEC_CUSTOM {
            continue;
        }
        let mut r = ByteReader::new(sec.payload);
        if r.name().ok().as_deref() != Some("squid:cold") {
            continue;
        }
        if r.byte().ok() != Some(1) {
            continue;
        }
        let Ok(count) = r.u32_leb() else { continue };
        for _ in 0..count {
            let Ok(idx) = r.u32_leb() else { break };
            out.push(idx);
        }
    }
    out.sort_unstable();
    out.dedup();
    out
}

fn append_cold_name_section(wasm: &[u8], cold_funcs: &[u32]) -> Vec<u8> {
    let mut out = Vec::with_capacity(wasm.len() + cold_funcs.len() * 24 + 32);
    out.extend_from_slice(wasm);
    let mut sub_body = Vec::new();
    encode_u32_leb(&mut sub_body, cold_funcs.len() as u32);
    for &idx in cold_funcs {
        encode_u32_leb(&mut sub_body, idx);
        encode_name(&mut sub_body, &format!("__squid_cold_{idx}"));
    }
    let mut payload = Vec::new();
    encode_name(&mut payload, "name");
    payload.push(1); // subsection 1: function names
    encode_u32_leb(&mut payload, sub_body.len() as u32);
    payload.extend_from_slice(&sub_body);
    write_section(&mut out, SEC_CUSTOM, &payload);
    out
}

fn strip_name_sections(wasm: &[u8]) -> Result<Vec<u8>, String> {
    let mut out = Vec::with_capacity(wasm.len());
    out.extend_from_slice(&WASM_MAGIC);
    for sec in parse_sections(wasm)? {
        if sec.id == SEC_CUSTOM
            && ByteReader::new(sec.payload).name().ok().as_deref() == Some("name")
        {
            continue;
        }
        write_section(&mut out, sec.id, sec.payload);
    }
    Ok(out)
}

fn validate_guest_optimization(original: &[u8], optimized: &[u8]) -> Result<(), String> {
    fn squid_metadata(wasm: &[u8]) -> Result<Vec<&[u8]>, String> {
        let mut metadata = Vec::new();
        for section in parse_sections(wasm)? {
            if section.id == SEC_CUSTOM
                && ByteReader::new(section.payload).name()?.starts_with("squid:")
            {
                metadata.push(section.payload);
            }
        }
        metadata.sort_unstable();
        Ok(metadata)
    }

    if squid_metadata(original)? != squid_metadata(optimized)? {
        return Err("wasm-opt changed Squid guest metadata".into());
    }
    parse_abi_manifest(optimized)?.ok_or("optimized module is missing the Squid guest ABI")?;
    Ok(())
}

enum WasmOptError {
    NotFound,
    Failed(String),
}

fn run_wasm_opt(mut cmd: Command, wasm: &[u8], engine: &Engine) -> Result<Vec<u8>, WasmOptError> {
    cmd.args(["-", "-o", "-"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    let mut child = match cmd.spawn() {
        Ok(child) => child,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Err(WasmOptError::NotFound),
        Err(e) => return Err(WasmOptError::Failed(e.to_string())),
    };
    let mut stdin = child.stdin.take().expect("piped wasm-opt stdin");
    // Feed the input concurrently while draining both output pipes.
    let (written, output) = std::thread::scope(|scope| {
        let writer = scope.spawn(move || stdin.write_all(wasm));
        let output = child.wait_with_output();
        (writer.join().expect("wasm-opt stdin writer"), output)
    });
    let output = match output {
        Ok(output) => output,
        Err(e) => return Err(WasmOptError::Failed(e.to_string())),
    };
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        return Err(WasmOptError::Failed(
            format!("{} {}", output.status, stderr.trim())
                .trim_end()
                .into(),
        ));
    }
    if let Err(e) = written {
        return Err(WasmOptError::Failed(format!(
            "writing optimizer input: {e}"
        )));
    }
    if let Err(e) = engine.compile(&output.stdout) {
        return Err(WasmOptError::Failed(format!("invalid optimizer output: {e}")));
    }
    Ok(output.stdout)
}

fn select_export<'a>(
    functions: &'a [AbiFunction],
    requested: Option<&str>,
) -> Result<&'a AbiFunction, String> {
    if let Some(name) = requested {
        return functions.iter().find(|f| f.name == name).ok_or_else(|| {
            let names: Vec<&str> = functions.iter().map(|f| f.name.as_str()).collect();
            format!(
                "export `{name}` not found in module (available: {})",
                if names.is_empty() {
                    "none".to_string()
                } else {
                    names.join(", ")
                }
            )
        });
    }
    if functions.len() == 1 {
        return Ok(&functions[0]);
    }
    if let Some(f) = functions.iter().find(|f| f.name == "main") {
        return Ok(f);
    }
    if let Some(f) = functions.iter().find(|f| f.name == "solve") {
        return Ok(f);
    }
    if functions.is_empty() {
        return Err("module has no exported functions to wrap for WASI".to_string());
    }
    let names: Vec<&str> = functions.iter().map(|f| f.name.as_str()).collect();
    Err(format!(
        "multiple exports found ({}); specify one with `--export <NAME>`",
        names.join(", ")
    ))
}

struct Section<'a> {
    id: u8,
    payload: &'a [u8],
}

fn parse_sections(wasm: &[u8]) -> Result<Vec<Section<'_>>, String> {
    let mut r = ByteReader::new(&wasm[8..]);
    let mut sections = Vec::new();
    while r.remaining() > 0 {
        let id = r.byte()?;
        let len = r.u32_leb()? as usize;
        let payload = r.take(len)?;
        sections.push(Section { id, payload });
    }
    Ok(sections)
}

fn parse_imports<'a>(
    payload: &'a [u8],
    allow_stream_host: bool,
) -> Result<(Vec<OrigImport<'a>>, Option<u32>, u32), String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()? as usize;
    let mut out = Vec::with_capacity(count);
    let mut stream_host_import_idx = None;
    let mut imported_func_count = 0u32;
    for _ in 0..count {
        let entry_start = r.offset;
        let module = r.name()?;
        let field = r.name()?;
        let kind = r.byte()?;
        let prefix_end = r.offset;
        match kind {
            0x00 => {
                let _ = r.u32_leb()?;
                if allow_stream_host
                    && module == "squid:host/1"
                    && field == "call_u32_view_u8"
                    && stream_host_import_idx.is_none()
                {
                    stream_host_import_idx = Some(imported_func_count);
                    imported_func_count += 1;
                } else {
                    return Err(format!(
                        "cannot build standalone WASI module: module imports host function `{module}.{field}`"
                    ));
                }
            }
            0x01 => {
                let _ = r.byte()?;
                skip_limits(&mut r)?;
                out.push(OrigImport {
                    raw_prefix: &payload[entry_start..prefix_end],
                    kind,
                    rest: &payload[prefix_end..r.offset],
                    tag_attr: 0,
                    tag_type_idx: 0,
                });
            }
            0x02 => {
                check_wasi_memory_limits(&mut r)?;
                out.push(OrigImport {
                    raw_prefix: &payload[entry_start..prefix_end],
                    kind,
                    rest: &payload[prefix_end..r.offset],
                    tag_attr: 0,
                    tag_type_idx: 0,
                });
            }
            0x03 => {
                let _ = r.byte()?;
                let _ = r.byte()?;
                out.push(OrigImport {
                    raw_prefix: &payload[entry_start..prefix_end],
                    kind,
                    rest: &payload[prefix_end..r.offset],
                    tag_attr: 0,
                    tag_type_idx: 0,
                });
            }
            0x04 => {
                let attr = r.byte()?;
                let type_idx = r.u32_leb()?;
                out.push(OrigImport {
                    raw_prefix: &payload[entry_start..prefix_end],
                    kind,
                    rest: &[],
                    tag_attr: attr,
                    tag_type_idx: type_idx,
                });
            }
            _ => return Err(format!("unknown import kind 0x{kind:02x}")),
        }
    }
    Ok((out, stream_host_import_idx, imported_func_count))
}

#[derive(Clone, Debug)]
struct ExportEntry {
    name: String,
    kind: u8,
    index: u32,
}

fn parse_exports(payload: &[u8]) -> Result<Vec<ExportEntry>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()? as usize;
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        let name = r.name()?;
        let kind = r.byte()?;
        let index = r.u32_leb()?;
        out.push(ExportEntry { name, kind, index });
    }
    Ok(out)
}

fn encode_exports(exports: &[ExportEntry]) -> Vec<u8> {
    let mut out = Vec::new();
    encode_u32_leb(&mut out, exports.len() as u32);
    for exp in exports {
        encode_name(&mut out, &exp.name);
        out.push(exp.kind);
        encode_u32_leb(&mut out, exp.index);
    }
    out
}

fn encode_vec_section(count: u32, body: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(body.len() + 5);
    encode_u32_leb(&mut out, count);
    out.extend_from_slice(body);
    out
}

fn parse_type_entries(payload: &[u8]) -> Result<Vec<&[u8]>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()? as usize;
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        let start = r.offset;
        let form = r.byte()?;
        if form != 0x60 {
            return Err(format!("unsupported Wasm type form 0x{form:02x}"));
        }
        let params = r.u32_leb()? as usize;
        let _ = r.take(params)?;
        let results = r.u32_leb()? as usize;
        let _ = r.take(results)?;
        out.push(&payload[start..r.offset]);
    }
    Ok(out)
}

fn parse_code_bodies(payload: &[u8]) -> Result<Vec<&[u8]>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()? as usize;
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        let len = r.u32_leb()? as usize;
        out.push(r.take(len)?);
    }
    Ok(out)
}

fn parse_globals(payload: &[u8]) -> Result<Vec<OrigGlobal<'_>>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()? as usize;
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        let valtype = r.byte()?;
        let mutability = r.byte()?;
        let expr_start = r.offset;
        let mut scratch = ExprRefs::default();
        scan_expr(&mut r, &mut scratch, None)?;
        out.push(OrigGlobal {
            valtype,
            mutability,
            init_expr: &payload[expr_start..r.offset],
        });
    }
    Ok(out)
}

fn check_wasi_memory_limits(r: &mut ByteReader<'_>) -> Result<(), String> {
    if r.peek()? & 4 != 0 {
        return Err("WASI Preview 1 requires 32-bit linear memory. Build without --memory64 when using --wasi.".into());
    }
    skip_limits(r)
}

// Imported or shared memory may expose diagnostic writes even after the guest traps.
fn check_defined_wasi_memories(payload: &[u8]) -> Result<bool, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    let first_is_private = count > 0 && r.peek()? & 2 == 0;
    for _ in 0..count {
        check_wasi_memory_limits(&mut r)?;
    }
    Ok(first_is_private)
}

fn sole_active_elem_func(payload: &[u8]) -> Option<u32> {
    let mut r = ByteReader::new(payload);
    if r.u32_leb().ok()? != 1 {
        return None;
    }
    if r.u32_leb().ok()? != 0 {
        return None;
    }
    // Expect constant offset `i32.const 0; end` (`0x41 0x00 0x0B`).
    if r.take(3).ok()? != [0x41, 0x00, 0x0B] {
        return None;
    }
    if r.u32_leb().ok()? != 1 {
        return None;
    }
    let idx = r.u32_leb().ok()?;
    (r.remaining() == 0).then_some(idx)
}

fn scan_element_section(payload: &[u8], refs: &mut ExprRefs) -> Result<(), String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    for _ in 0..count {
        let flags = r.u32_leb()?;
        match flags {
            0 => {
                scan_expr(&mut r, refs, None)?;
                scan_func_index_vec(&mut r, refs)?;
            }
            1 | 3 => {
                let _ = r.byte()?;
                scan_func_index_vec(&mut r, refs)?;
            }
            2 => {
                let _ = r.u32_leb()?;
                scan_expr(&mut r, refs, None)?;
                let _ = r.byte()?;
                scan_func_index_vec(&mut r, refs)?;
            }
            4 => {
                scan_expr(&mut r, refs, None)?;
                let expr_count = r.u32_leb()?;
                for _ in 0..expr_count {
                    scan_expr(&mut r, refs, None)?;
                }
            }
            5 | 7 => {
                let _ = r.byte()?;
                let expr_count = r.u32_leb()?;
                for _ in 0..expr_count {
                    scan_expr(&mut r, refs, None)?;
                }
            }
            6 => {
                let _ = r.u32_leb()?;
                scan_expr(&mut r, refs, None)?;
                let _ = r.byte()?;
                let expr_count = r.u32_leb()?;
                for _ in 0..expr_count {
                    scan_expr(&mut r, refs, None)?;
                }
            }
            other => return Err(format!("unsupported element segment flags {other}")),
        }
    }
    Ok(())
}

fn scan_func_index_vec(r: &mut ByteReader<'_>, refs: &mut ExprRefs) -> Result<(), String> {
    let count = r.u32_leb()?;
    for _ in 0..count {
        refs.funcs.push(r.u32_leb()?);
    }
    Ok(())
}

fn scan_data_section(payload: &[u8], refs: &mut ExprRefs) -> Result<(), String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    for _ in 0..count {
        let flags = r.u32_leb()?;
        match flags {
            0 => {
                scan_expr(&mut r, refs, None)?;
                let len = r.u32_leb()? as usize;
                let _ = r.take(len)?;
            }
            1 => {
                let len = r.u32_leb()? as usize;
                let _ = r.take(len)?;
            }
            2 => {
                let _ = r.u32_leb()?;
                scan_expr(&mut r, refs, None)?;
                let len = r.u32_leb()? as usize;
                let _ = r.take(len)?;
            }
            other => return Err(format!("unsupported data segment flags {other}")),
        }
    }
    Ok(())
}

fn scan_function_body(
    body: &[u8],
    refs: &mut ExprRefs,
    devirt: Option<(u32, u32)>,
) -> Result<(), String> {
    let mut r = ByteReader::new(body);
    let local_groups = r.u32_leb()?;
    for _ in 0..local_groups {
        let _ = r.u32_leb()?;
        let _ = r.byte()?;
    }
    scan_expr(&mut r, refs, devirt)?;
    if r.remaining() != 0 {
        return Err(format!(
            "unexpected {} trailing bytes in Wasm function body",
            r.remaining()
        ));
    }
    Ok(())
}

fn scan_expr(
    r: &mut ByteReader<'_>,
    refs: &mut ExprRefs,
    devirt: Option<(u32, u32)>,
) -> Result<(), String> {
    let mut depth: u32 = 1;
    while depth > 0 {
        let op = r.byte()?;
        match op {
            0x00 | 0x01 | 0x05 | 0x0A | 0x0F | 0x19 | 0x1A | 0x1B | 0xD1 | 0xD3 | 0xD4 => {}
            0x0B => {
                depth -= 1;
            }
            0x02 | 0x03 | 0x04 | 0x06 => {
                depth += 1;
                skip_blocktype(r)?;
            }
            0x1F => {
                depth += 1;
                skip_blocktype(r)?;
                let n = r.u32_leb()?;
                for _ in 0..n {
                    let kind = r.byte()?;
                    match kind {
                        0x00 | 0x01 => {
                            let _ = r.u32_leb()?;
                            let _ = r.u32_leb()?;
                        }
                        0x02 | 0x03 => {
                            let _ = r.u32_leb()?;
                        }
                        _ => return Err(format!("invalid try_table catch kind 0x{kind:02x}")),
                    }
                }
            }
            0x07 | 0x08 | 0x09 | 0x0C | 0x0D | 0x14 | 0x15 | 0x18 | 0x20 | 0x21 | 0x22 | 0x3F
            | 0x40 | 0xD5 | 0xD6 => {
                let _ = r.u32_leb()?;
            }
            0x23 | 0x24 => {
                refs.globals.push(r.u32_leb()?);
            }
            0x25 | 0x26 => {
                refs.uses_tables = true;
                let _ = r.u32_leb()?;
            }
            0x0E => {
                let n = r.u32_leb()?;
                for _ in 0..=n {
                    let _ = r.u32_leb()?;
                }
            }
            0x10 | 0x12 | 0xD2 => {
                if op == 0x12 {
                    refs.uses_tail_calls = true;
                }
                refs.funcs.push(r.u32_leb()?);
            }
            0x11 | 0x13 => {
                if op == 0x13 {
                    refs.uses_tail_calls = true;
                }
                let type_idx = r.u32_leb()?;
                let table_idx = r.u32_leb()?;
                if let Some((devirt_type, devirt_fn)) = devirt
                    && type_idx == devirt_type
                    && table_idx == 0
                {
                    refs.funcs.push(devirt_fn);
                } else {
                    refs.uses_tables = true;
                }
            }
            0x1C => {
                let n = r.u32_leb()? as usize;
                let _ = r.take(n)?;
            }
            0x28..=0x3E => {
                skip_memarg(r)?;
            }
            0x41 => skip_sleb(r, 32)?,
            0x42 => skip_sleb(r, 64)?,
            0x43 => {
                let _ = r.take(4)?;
            }
            0x44 => {
                let _ = r.take(8)?;
            }
            0x45..=0xC4 => {}
            0xD0 => skip_sleb(r, 33)?,
            0xFC => {
                let sub = r.u32_leb()?;
                match sub {
                    0..=7 => {}
                    8 | 10 => {
                        let _ = r.u32_leb()?;
                        let _ = r.u32_leb()?;
                    }
                    12 | 14 => {
                        refs.uses_tables = true;
                        let _ = r.u32_leb()?;
                        let _ = r.u32_leb()?;
                    }
                    9 | 11 => {
                        let _ = r.u32_leb()?;
                    }
                    13 | 15..=17 => {
                        refs.uses_tables = true;
                        let _ = r.u32_leb()?;
                    }
                    _ => return Err(format!("unsupported 0xFC sub-opcode {sub}")),
                }
            }
            0xFD => {
                let sub = r.u32_leb()?;
                if sub >= 256 {
                    refs.uses_relaxed_simd = true;
                }
                match sub {
                    0..=11 | 92 | 93 => skip_memarg(r)?,
                    12 | 13 => {
                        let _ = r.take(16)?;
                    }
                    21..=34 => {
                        let _ = r.byte()?;
                    }
                    84..=91 => {
                        skip_memarg(r)?;
                        let _ = r.byte()?;
                    }
                    _ => {}
                }
            }
            other => return Err(format!("unsupported Wasm opcode 0x{other:02x}")),
        }
    }
    Ok(())
}

fn rewrite_element_section(payload: &[u8], ctx: &mut RemapCtx<'_>) -> Result<Vec<u8>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    let mut out = Vec::with_capacity(payload.len() + 16);
    encode_u32_leb(&mut out, count);
    for _ in 0..count {
        let flags = r.u32_leb()?;
        encode_u32_leb(&mut out, flags);
        match flags {
            0 => {
                rewrite_expr(&mut r, &mut out, ctx)?;
                rewrite_func_index_vec(&mut r, &mut out, ctx)?;
            }
            1 => {
                let elemkind = r.byte()?;
                out.push(elemkind);
                rewrite_func_index_vec(&mut r, &mut out, ctx)?;
            }
            2 => {
                let table_idx = r.u32_leb()?;
                encode_u32_leb(&mut out, table_idx);
                rewrite_expr(&mut r, &mut out, ctx)?;
                let elemkind = r.byte()?;
                out.push(elemkind);
                rewrite_func_index_vec(&mut r, &mut out, ctx)?;
            }
            3 => {
                let elemkind = r.byte()?;
                out.push(elemkind);
                rewrite_func_index_vec(&mut r, &mut out, ctx)?;
            }
            4 => {
                rewrite_expr(&mut r, &mut out, ctx)?;
                let expr_count = r.u32_leb()?;
                encode_u32_leb(&mut out, expr_count);
                for _ in 0..expr_count {
                    rewrite_expr(&mut r, &mut out, ctx)?;
                }
            }
            5 => {
                let reftype = r.byte()?;
                out.push(reftype);
                let expr_count = r.u32_leb()?;
                encode_u32_leb(&mut out, expr_count);
                for _ in 0..expr_count {
                    rewrite_expr(&mut r, &mut out, ctx)?;
                }
            }
            6 => {
                let table_idx = r.u32_leb()?;
                encode_u32_leb(&mut out, table_idx);
                rewrite_expr(&mut r, &mut out, ctx)?;
                let reftype = r.byte()?;
                out.push(reftype);
                let expr_count = r.u32_leb()?;
                encode_u32_leb(&mut out, expr_count);
                for _ in 0..expr_count {
                    rewrite_expr(&mut r, &mut out, ctx)?;
                }
            }
            7 => {
                let reftype = r.byte()?;
                out.push(reftype);
                let expr_count = r.u32_leb()?;
                encode_u32_leb(&mut out, expr_count);
                for _ in 0..expr_count {
                    rewrite_expr(&mut r, &mut out, ctx)?;
                }
            }
            other => return Err(format!("unsupported element segment flags {other}")),
        }
    }
    Ok(out)
}

fn rewrite_func_index_vec(
    r: &mut ByteReader<'_>,
    out: &mut Vec<u8>,
    ctx: &RemapCtx<'_>,
) -> Result<(), String> {
    let count = r.u32_leb()?;
    encode_u32_leb(out, count);
    for _ in 0..count {
        let idx = r.u32_leb()?;
        encode_u32_leb(out, ctx.remap_func(idx)?);
    }
    Ok(())
}

fn rewrite_data_section(payload: &[u8], ctx: &mut RemapCtx<'_>) -> Result<Vec<u8>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    let mut out = Vec::with_capacity(payload.len());
    encode_u32_leb(&mut out, count);
    for _ in 0..count {
        let flags = r.u32_leb()?;
        encode_u32_leb(&mut out, flags);
        match flags {
            0 => {
                rewrite_expr(&mut r, &mut out, ctx)?;
                let len = r.u32_leb()?;
                encode_u32_leb(&mut out, len);
                out.extend_from_slice(r.take(len as usize)?);
            }
            1 => {
                let len = r.u32_leb()?;
                encode_u32_leb(&mut out, len);
                out.extend_from_slice(r.take(len as usize)?);
            }
            2 => {
                let mem_idx = r.u32_leb()?;
                encode_u32_leb(&mut out, mem_idx);
                rewrite_expr(&mut r, &mut out, ctx)?;
                let len = r.u32_leb()?;
                encode_u32_leb(&mut out, len);
                out.extend_from_slice(r.take(len as usize)?);
            }
            other => return Err(format!("unsupported data segment flags {other}")),
        }
    }
    Ok(out)
}

fn rewrite_function_body(
    body: &[u8],
    params: u32,
    strip_trap_sites: bool,
    ctx: &mut RemapCtx<'_>,
) -> Result<Vec<u8>, String> {
    let mut r = ByteReader::new(body);
    let mut out = Vec::with_capacity(body.len() + 16);

    // Copy locals declaration verbatim.
    let local_groups = r.u32_leb()?;
    encode_u32_leb(&mut out, local_groups);
    let mut local_count = params;
    for _ in 0..local_groups {
        let n = r.u32_leb()?;
        local_count = local_count.checked_add(n).ok_or("too many Wasm locals")?;
        let valtype = r.byte()?;
        encode_u32_leb(&mut out, n);
        out.push(valtype);
    }

    let mut offsets = Vec::new();
    let mut uses = HashMap::<u32, usize>::new();
    rewrite_instructions(&mut r, &mut out, ctx, |offset, local| {
        offsets.push(offset);
        if let Some(index) = local {
            if index >= local_count {
                return Err(format!("out-of-range Wasm local index {index}"));
            }
            *uses.entry(index).or_default() += 1;
        }
        Ok(())
    })?;
    offsets.push(out.len());
    compact_body(&mut out, &offsets, params, &uses, strip_trap_sites);
    if r.remaining() != 0 {
        return Err(format!(
            "unexpected {} trailing bytes in Wasm function body",
            r.remaining()
        ));
    }
    Ok(out)
}

// Offsets are recorded by the instruction decoder, so immediates (including SIMD
// constants) and structured control boundaries can never masquerade as instructions.
fn compact_body(
    body: &mut Vec<u8>,
    offsets: &[usize],
    params: u32,
    uses: &HashMap<u32, usize>,
    strip_trap_sites: bool,
) {
    let mut write = offsets[0];
    let mut i = 0;
    while i + 1 < offsets.len() {
        let start = offsets[i];
        let end = offsets[i + 1];
        if body[start] == 0x21 && i + 2 < offsets.len() && body[end] == 0x20 {
            // Local indices were re-encoded canonically while remapping the body.
            let after_get = offsets[i + 2];
            if body[start + 1..end] == body[end + 1..after_get] {
                let local = ByteReader::new(&body[start + 1..end])
                    .u32_leb()
                    .expect("decoded local");
                if local < params || uses[&local] != 2 {
                    body.copy_within(start..end, write);
                    body[write] = 0x22; // local.tee
                    write += end - start;
                }
                i += 2;
                continue;
            }
        }
        // Squid ABI 8's trap-site word is private diagnostic scratch. The
        // standalone command discards its trap manifest and terminates on trap.
        if strip_trap_sites && i + 4 < offsets.len() && body[start..end] == [0x41, 0x84, 0x06] // i32.const 772
            && body[end] == 0x41
            && body[offsets[i + 2]..offsets[i + 3]] == [0x36, 2, 0]
            && body[offsets[i + 3]] == 0x00
        {
            i += 3; // retain the unreachable
            continue;
        }
        if write != start {
            body.copy_within(start..end, write);
        }
        write += end - start;
        i += 1;
    }
    body.truncate(write);
}

fn rewrite_expr(
    r: &mut ByteReader<'_>,
    out: &mut Vec<u8>,
    ctx: &mut RemapCtx<'_>,
) -> Result<(), String> {
    rewrite_instructions(r, out, ctx, |_, _| Ok(()))
}

fn rewrite_instructions(
    r: &mut ByteReader<'_>,
    out: &mut Vec<u8>,
    ctx: &mut RemapCtx<'_>,
    mut visit: impl FnMut(usize, Option<u32>) -> Result<(), String>,
) -> Result<(), String> {
    let mut depth: u32 = 1;
    while depth > 0 {
        let op = r.byte()?;
        let start = out.len();
        let mut local = None;
        out.push(op);
        match op {
            0x00 | 0x01 | 0x05 | 0x0A | 0x0F | 0x19 | 0x1A | 0x1B | 0xD1 | 0xD3 | 0xD4 => {}
            0x0B => {
                depth -= 1;
            }
            0x02 | 0x03 | 0x04 | 0x06 => {
                depth += 1;
                rewrite_blocktype(r, out, ctx)?;
            }
            0x1F => {
                // try_table
                depth += 1;
                rewrite_blocktype(r, out, ctx)?;
                let n = copy_u32_leb(r, out)?;
                for _ in 0..n {
                    let kind = r.byte()?;
                    out.push(kind);
                    match kind {
                        0x00 | 0x01 => {
                            copy_u32_leb(r, out)?;
                            copy_u32_leb(r, out)?;
                        }
                        0x02 | 0x03 => {
                            copy_u32_leb(r, out)?;
                        }
                        _ => return Err(format!("invalid try_table catch kind 0x{kind:02x}")),
                    }
                }
            }
            0x07 | 0x08 | 0x09 | 0x0C | 0x0D | 0x14 | 0x15 | 0x18 | 0x25
            | 0x26 | 0x3F | 0x40 | 0xD5 | 0xD6 => {
                copy_u32_leb(r, out)?;
            }
            0x20..=0x22 => {
                let index = r.u32_leb()?;
                encode_u32_leb(out, index);
                local = Some(index);
            }
            0x23 | 0x24 => {
                // global.get, global.set -> remap pruned global index
                let idx = r.u32_leb()?;
                encode_u32_leb(out, ctx.remap_global(idx)?);
            }
            0x0E => {
                // br_table
                let n = copy_u32_leb(r, out)?;
                for _ in 0..=n {
                    copy_u32_leb(r, out)?;
                }
            }
            0x10 | 0x12 | 0xD2 => {
                // call, return_call, ref.func -> remap pruned function index
                let idx = r.u32_leb()?;
                encode_u32_leb(out, ctx.remap_func(idx)?);
            }
            0x11 | 0x13 => {
                // call_indirect, return_call_indirect -> devirtualize sole streaming callback,
                // or remap type index and keep table index.
                let type_idx = r.u32_leb()?;
                let table_idx = r.u32_leb()?;
                if let Some((devirt_type, target_fn)) = ctx.devirt_call_indirect
                    && type_idx == devirt_type
                    && table_idx == 0
                {
                    out[start] = 0x1A; // drop table index
                    visit(start, None)?;
                    let call_start = out.len();
                    out.push(if op == 0x11 { 0x10 } else { 0x12 }); // call / return_call
                    encode_u32_leb(out, target_fn);
                    visit(call_start, None)?;
                    continue;
                }
                encode_u32_leb(out, ctx.remap_type(type_idx)?);
                encode_u32_leb(out, table_idx);
            }
            0x1C => {
                // typed select
                let n = copy_u32_leb(r, out)?;
                out.extend_from_slice(r.take(n as usize)?);
            }
            0x28..=0x3E => {
                copy_memarg(r, out)?;
            }
            0x41 => copy_sleb(r, out, 32)?,
            0x42 => copy_sleb(r, out, 64)?,
            0x43 => out.extend_from_slice(r.take(4)?),
            0x44 => out.extend_from_slice(r.take(8)?),
            0x45..=0xC4 => {}
            0xD0 => copy_sleb(r, out, 33)?, // ref.null heaptype
            0xFC => {
                let sub = copy_u32_leb(r, out)?;
                match sub {
                    0..=7 => {}
                    8 | 10 | 12 | 14 => {
                        copy_u32_leb(r, out)?;
                        copy_u32_leb(r, out)?;
                    }
                    9 | 11 | 13 | 15..=17 => {
                        copy_u32_leb(r, out)?;
                    }
                    _ => return Err(format!("unsupported 0xFC sub-opcode {sub}")),
                }
            }
            0xFD => {
                let sub = copy_u32_leb(r, out)?;
                match sub {
                    0..=11 | 92 | 93 => copy_memarg(r, out)?,
                    12 | 13 => out.extend_from_slice(r.take(16)?),
                    21..=34 => out.push(r.byte()?),
                    84..=91 => {
                        copy_memarg(r, out)?;
                        out.push(r.byte()?);
                    }
                    _ => {}
                }
            }
            other => return Err(format!("unsupported Wasm opcode 0x{other:02x}")),
        }
        visit(start, local)?;
    }
    Ok(())
}

fn skip_blocktype(r: &mut ByteReader<'_>) -> Result<(), String> {
    let first = r.peek()?;
    if first == 0x40 || matches!(first, 0x7F | 0x7E | 0x7D | 0x7C | 0x7B | 0x70 | 0x6F) {
        let _ = r.byte()?;
        Ok(())
    } else {
        let _ = r.sleb33()?;
        Ok(())
    }
}

fn rewrite_blocktype(
    r: &mut ByteReader<'_>,
    out: &mut Vec<u8>,
    ctx: &mut RemapCtx<'_>,
) -> Result<(), String> {
    let first = r.peek()?;
    if first == 0x40 || matches!(first, 0x7F | 0x7E | 0x7D | 0x7C | 0x7B | 0x70 | 0x6F) {
        out.push(r.byte()?);
        Ok(())
    } else {
        let val = r.sleb33()?;
        if val >= 0 {
            let remapped = ctx.remap_type(val as u32)?;
            encode_s64_leb(out, i64::from(remapped));
        } else {
            encode_s64_leb(out, val);
        }
        Ok(())
    }
}

fn skip_memarg(r: &mut ByteReader<'_>) -> Result<(), String> {
    let align = r.u32_leb()?;
    if (align & 0x40) != 0 {
        let _ = r.u32_leb()?;
    }
    let _ = r.u64_leb()?;
    Ok(())
}

fn copy_memarg(r: &mut ByteReader<'_>, out: &mut Vec<u8>) -> Result<(), String> {
    let align = copy_u32_leb(r, out)?;
    if (align & 0x40) != 0 {
        // Multi-memory memidx
        copy_u32_leb(r, out)?;
    }
    copy_u64_leb(r, out)?;
    Ok(())
}

fn copy_u32_leb(r: &mut ByteReader<'_>, out: &mut Vec<u8>) -> Result<u32, String> {
    let start = r.offset;
    let val = r.u32_leb()?;
    out.extend_from_slice(&r.bytes[start..r.offset]);
    Ok(val)
}

fn copy_u64_leb(r: &mut ByteReader<'_>, out: &mut Vec<u8>) -> Result<u64, String> {
    let start = r.offset;
    let val = r.u64_leb()?;
    out.extend_from_slice(&r.bytes[start..r.offset]);
    Ok(val)
}

fn skip_sleb(r: &mut ByteReader<'_>, bits: u32) -> Result<(), String> {
    let max_bytes = bits.div_ceil(7);
    for _ in 0..max_bytes {
        let b = r.byte()?;
        if (b & 0x80) == 0 {
            return Ok(());
        }
    }
    Err(format!("invalid s{bits} LEB128"))
}

fn copy_sleb(r: &mut ByteReader<'_>, out: &mut Vec<u8>, bits: u32) -> Result<(), String> {
    let start = r.offset;
    skip_sleb(r, bits)?;
    out.extend_from_slice(&r.bytes[start..r.offset]);
    Ok(())
}

fn skip_limits(r: &mut ByteReader<'_>) -> Result<(), String> {
    let flags = r.byte()?;
    if (flags & 0x04) != 0 {
        let _ = r.u64_leb()?;
        if (flags & 0x01) != 0 {
            let _ = r.u64_leb()?;
        }
    } else {
        let _ = r.u32_leb()?;
        if (flags & 0x01) != 0 {
            let _ = r.u32_leb()?;
        }
    }
    Ok(())
}

fn parse_u32_vec(payload: &[u8]) -> Result<Vec<u32>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()? as usize;
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        out.push(r.u32_leb()?);
    }
    Ok(out)
}

fn find_single_shot_rodata_end(sections: &[Section<'_>]) -> Option<u32> {
    for sec in sections {
        if sec.id != SEC_CUSTOM {
            continue;
        }
        let mut r = ByteReader::new(sec.payload);
        if r.name().ok().as_deref() != Some("squid:single_shot") {
            continue;
        }
        let rest = r.take(r.remaining()).ok()?;
        if rest.len() >= 5 && rest[0] == 1 {
            return Some(u32::from_le_bytes([rest[1], rest[2], rest[3], rest[4]]));
        }
    }
    None
}

struct StartBuildParams {
    target_fn: u32,
    stdin_alloc: StdinAllocMode,
    fd_read_fn: Option<u32>,
    fd_write_fn: Option<u32>,
    input_kind: WasiInputKind,
    output_kind: WasiOutputKind,
    scratch_base: i32,
    short_read_eof: bool,
}

// Local indices in generated `_start()`:
// Default scratch lives at page-0 [800..1024) (224 bytes, unused gap between trap_site_offset 772..776
// and owner_table 1024..2048), so it never relocates when squid:allocate grows the transport bank.
// Runtime-free single-shot modules place scratch at page-0 [0..224) for 1-byte SLEB128 addresses.
const SCRATCH_BASE: i32 = 800;
const DECIMAL_OFFSET: i32 = 63;
const L_RAW: u32 = 0; // i32: raw input buffer / packet ptr
const L_CAP: u32 = 1; // i32: capacity in bytes
const L_LEN: u32 = 2; // i32: length in bytes
const L_NEW: u32 = 3; // i32: new buffer on grow / temp ptr
const L_PKT: u32 = 4; // i32: output packet ptr / arg ptr
const L_IDX: u32 = 5; // i32: loop index
const L_OUT: u32 = 6; // i32: output counter / pos / write cursor
const L_TMP: u32 = 7; // i32: byte / codepoint / rem len
const L_TMP2: u32 = 8; // i32: secondary temp / is_neg
const L_RES32: u32 = 9; // i32: 32-bit call result
const L_USED: u32 = 10; // i32: total bytes allocated in transport bank (for relocation tracking)
const L_RAW_OFF: u32 = 11; // i32: byte offset of L_RAW within transport bank
const L_RES64: u32 = 12; // i64: 64-bit call result / u64 formatting value

fn build_wasi_start_body(p: StartBuildParams) -> Vec<u8> {
    let mut code = Vec::new();
    if p.input_kind == WasiInputKind::Unit && p.output_kind == WasiOutputKind::Unit {
        code.push(0); // 0 local groups
        emit_i32_const(&mut code, 0);
        emit_call(&mut code, p.target_fn);
        code.push(0x1A); // drop
        code.push(0x0B);
        return code;
    }

    let wide = matches!(p.output_kind, WasiOutputKind::U64 | WasiOutputKind::I64);
    code.extend_from_slice(&[if wide { 2 } else { 1 }, L_RES64 as u8, VAL_I32]);
    if wide {
        code.extend_from_slice(&[1, VAL_I64]);
    }

    // 2. Read stdin and prepare the target function's argument(s).
    match p.input_kind {
        WasiInputKind::Unit | WasiInputKind::StreamViewU8 => {}
        WasiInputKind::ArrayU8 => {
            let fd_read_fn = p.fd_read_fn.expect("ArrayU8 requires fd_read");
            emit_read_stdin(
                &mut code,
                p.stdin_alloc,
                fd_read_fn,
                true,
                p.scratch_base,
                p.short_read_eof,
            );
            // Store length header at L_RAW + 0; L_RAW is already the packet!
            emit_local_get(&mut code, L_RAW);
            emit_local_get(&mut code, L_LEN);
            emit_i32_store(&mut code, 0);
            emit_local_get(&mut code, L_RAW);
            emit_local_set(&mut code, L_PKT);
        }
        WasiInputKind::ArrayU32 => {
            let fd_read_fn = p.fd_read_fn.expect("ArrayU32 requires fd_read");
            emit_read_stdin(
                &mut code,
                p.stdin_alloc,
                fd_read_fn,
                false,
                p.scratch_base,
                p.short_read_eof,
            );
            emit_utf8_to_u32_buf(&mut code, p.stdin_alloc, true);
        }
        WasiInputKind::ViewU8 => {
            let fd_read_fn = p.fd_read_fn.expect("ViewU8 requires fd_read");
            emit_read_stdin(
                &mut code,
                p.stdin_alloc,
                fd_read_fn,
                false,
                p.scratch_base,
                p.short_read_eof,
            );
        }
        WasiInputKind::ViewU32 => {
            let fd_read_fn = p.fd_read_fn.expect("ViewU32 requires fd_read");
            emit_read_stdin(
                &mut code,
                p.stdin_alloc,
                fd_read_fn,
                false,
                p.scratch_base,
                p.short_read_eof,
            );
            emit_utf8_to_u32_buf(&mut code, p.stdin_alloc, false);
        }
    }

    // 3. Call the target Squid export.
    match p.input_kind {
        WasiInputKind::Unit => emit_i32_const(&mut code, 0),
        WasiInputKind::StreamViewU8 => {
            // Inner closure-taking entry expects `(table_idx = 0, env_ptr = 0)`.
            emit_i32_const(&mut code, 0);
            emit_i32_const(&mut code, 0);
        }
        WasiInputKind::ArrayU8 | WasiInputKind::ArrayU32 => emit_local_get(&mut code, L_PKT),
        WasiInputKind::ViewU8 => {
            emit_local_get(&mut code, L_RAW);
            emit_local_get(&mut code, L_LEN);
        }
        WasiInputKind::ViewU32 => {
            // Single-shot view entry expects `(start_elem, len)` in memory 0.
            emit_local_get(&mut code, L_PKT);
            emit_i32_const(&mut code, 2);
            code.push(0x76); // i32.shr_u
            emit_local_get(&mut code, L_OUT);
        }
    }
    emit_call(&mut code, p.target_fn);
    match p.output_kind {
        WasiOutputKind::Unit => code.push(0x1A), // drop
        WasiOutputKind::U64 | WasiOutputKind::I64 => emit_local_set(&mut code, L_RES64),
        WasiOutputKind::U8 => {
            emit_i32_const(&mut code, 255);
            code.push(0x71); // i32.and
            emit_local_set(&mut code, L_RES32);
        }
        _ => emit_local_set(&mut code, L_RES32),
    }

    // 4. Write the result to stdout (fd 1).
    if let Some(fd_write_fn) = p.fd_write_fn {
        match p.output_kind {
            WasiOutputKind::Unit => {}
            WasiOutputKind::Bool => emit_write_bool(&mut code, fd_write_fn, p.scratch_base),
            WasiOutputKind::U8 | WasiOutputKind::U32 | WasiOutputKind::I32
            | WasiOutputKind::U64 | WasiOutputKind::I64 => {
                let signed = matches!(p.output_kind, WasiOutputKind::I32 | WasiOutputKind::I64);
                emit_write_decimal(&mut code, fd_write_fn, wide, signed, p.scratch_base);
            }
            WasiOutputKind::ArrayU8 => {
                // L_RES32 = ptr; len = i32.load(L_RES32); data at L_RES32 + 4
                emit_local_get(&mut code, L_RES32);
                emit_i32_const(&mut code, 4);
                code.push(0x6A); // i32.add
                emit_local_set(&mut code, L_OUT);
                emit_local_get(&mut code, L_RES32);
                emit_i32_load(&mut code, 0);
                emit_local_set(&mut code, L_TMP);
                emit_write_slice(&mut code, L_OUT, L_TMP, fd_write_fn, p.scratch_base);
            }
            WasiOutputKind::ArrayU32 => emit_write_u32_text(&mut code, fd_write_fn, p.scratch_base),
        }
    }

    code.push(0x0B); // end function
    code
}

/// Synthesizes the WASI `fd_read` chunk reader body replacing `squid:host/1.call_u32_view_u8`
/// for single-shot streaming exports (`io solve (read: U32 -> &[U8]): ...`).
/// Signature: `(param $env i32) (param $arg i32) (result i32 i32 i32 i32)` returning
/// `(slot = -255, gen = 1, start = chunk_base, len = nread)` in linear memory 0.
fn build_stream_adapter_body(
    fd_read_fn: u32,
    chunk_base: i32,
    chunk_cap: i32,
    scratch_base: i32,
    short_read_eof: bool,
) -> Vec<u8> {
    let io_count = scratch_base + 8;
    let eof_flag = scratch_base + 12;
    let l_nread = 2u32;
    let mut code = Vec::new();
    code.extend_from_slice(&[1, 1, VAL_I32]); // 1 local ($nread = 0)

    if short_read_eof {
        // If a previous short read already signaled EOF, return empty slice without another syscall.
        emit_i32_const(&mut code, eof_flag);
        emit_i32_load8_u(&mut code, 0);
        code.push(0x45); // i32.eqz
        code.extend_from_slice(&[0x04, 0x40]); // if !eof
    }

    // iov.buf = chunk_base, iov.len = chunk_cap
    emit_i32_const(&mut code, scratch_base);
    emit_i32_const(&mut code, chunk_base);
    emit_i32_store(&mut code, 0);
    emit_i32_const(&mut code, scratch_base + 4);
    emit_i32_const(&mut code, chunk_cap);
    emit_i32_store(&mut code, 0);

    // fd_read(0, scratch_base, 1, io_count)
    emit_i32_const(&mut code, 0);
    emit_i32_const(&mut code, scratch_base);
    emit_i32_const(&mut code, 1);
    emit_i32_const(&mut code, io_count);
    emit_call(&mut code, fd_read_fn);
    code.push(0x45); // i32.eqz (errno == 0)
    code.extend_from_slice(&[0x04, 0x40]); // if ok
    emit_i32_const(&mut code, io_count);
    emit_i32_load(&mut code, 0);
    if short_read_eof {
        emit_local_tee(&mut code, l_nread);
        emit_i32_const(&mut code, chunk_cap);
        code.push(0x49); // i32.lt_u
        code.extend_from_slice(&[0x04, 0x40]); // if nread < chunk_cap
        emit_i32_const(&mut code, eof_flag);
        emit_i32_const(&mut code, 1);
        emit_i32_store8(&mut code, 0);
        code.push(0x0B); // end if short read
        code.push(0x05); // else (fd_read error)
        emit_i32_const(&mut code, eof_flag);
        emit_i32_const(&mut code, 1);
        emit_i32_store8(&mut code, 0);
    } else {
        emit_local_set(&mut code, l_nread);
    }
    code.push(0x0B); // end if ok

    if short_read_eof {
        code.push(0x0B); // end if !eof
    }

    // Return single-shot byte view tuple: (-255, 1, chunk_base, nread).
    emit_i32_const(&mut code, -255);
    emit_i32_const(&mut code, 1);
    emit_i32_const(&mut code, chunk_base);
    emit_local_get(&mut code, l_nread);
    code.push(0x0B); // end function
    code
}

/// Dispatches stdin reading according to the chosen allocation mode.
fn emit_read_stdin(
    code: &mut Vec<u8>,
    mode: StdinAllocMode,
    fd_read_fn: u32,
    with_header: bool,
    scratch_base: i32,
    short_read_eof: bool,
) {
    match mode {
        StdinAllocMode::None => {}
        StdinAllocMode::DirectMemory { base } => {
            debug_assert!(!with_header);
            emit_read_stdin_direct(code, base, fd_read_fn, scratch_base, short_read_eof);
        }
        StdinAllocMode::AllocRaw(alloc_raw_fn) => {
            emit_read_stdin_alloc_raw(
                code,
                alloc_raw_fn,
                fd_read_fn,
                with_header,
                scratch_base,
                short_read_eof,
            );
        }
        StdinAllocMode::TransportAlloc(alloc_fn) => {
            emit_read_stdin_bytes(
                code,
                alloc_fn,
                fd_read_fn,
                with_header,
                scratch_base,
                short_read_eof,
            );
        }
    }
}

/// Zero-runtime stdin reader: writes contiguously into memory 0 starting at `base`
/// (past page-0 metadata, static `.bss`, and `.rodata`), tracking the write cursor
/// directly and growing with `memory.grow(memory.size)`.
fn emit_read_stdin_direct(
    code: &mut Vec<u8>,
    base: u32,
    fd_read_fn: u32,
    scratch_base: i32,
    short_read_eof: bool,
) {
    let io_count = scratch_base + 8;
    emit_i32_const(code, base as i32);
    emit_local_set(code, L_LEN); // write cursor `ptr`, starting at `base`

    code.extend_from_slice(&[0x02, 0x40]); // block $done
    code.extend_from_slice(&[0x03, 0x40]); // loop $read

    // Grow memory in-place if ptr == (memory.size << 16).
    emit_local_get(code, L_LEN);
    code.extend_from_slice(&[0x3F, 0x00]); // memory.size 0
    emit_i32_const(code, 16);
    code.push(0x74); // i32.shl
    emit_local_tee(code, L_CAP);
    code.push(0x46); // i32.eq
    code.extend_from_slice(&[0x04, 0x40]); // if
    code.extend_from_slice(&[0x3F, 0x00]); // memory.size 0 (doubles pages: 1, 2, 4, ...)
    code.extend_from_slice(&[0x40, 0x00]); // memory.grow 0
    emit_i32_const(code, 0);
    code.push(0x48); // i32.lt_s
    code.extend_from_slice(&[0x04, 0x40, 0x00, 0x0B]); // if grow failed -> unreachable
    code.extend_from_slice(&[0x0C, 1]); // br $read (recompute L_CAP = memory.size << 16)
    code.push(0x0B); // end if

    // iov.buf = ptr (L_LEN)
    emit_i32_const(code, scratch_base);
    emit_local_get(code, L_LEN);
    emit_i32_store(code, 0);

    // iov.len = end - ptr (L_CAP - L_LEN)
    emit_i32_const(code, scratch_base + 4);
    emit_local_get(code, L_CAP);
    emit_local_get(code, L_LEN);
    code.push(0x6B); // i32.sub
    emit_i32_store(code, 0);

    // fd_read(0, scratch_base, 1, io_count)
    emit_i32_const(code, 0);
    emit_i32_const(code, scratch_base);
    emit_i32_const(code, 1);
    emit_i32_const(code, io_count);
    emit_call(code, fd_read_fn);
    code.extend_from_slice(&[0x0D, 1]); // br_if $done (if errno != 0)

    if short_read_eof {
        // Advance cursor and loop only if the buffer completely filled (ptr == L_CAP).
        emit_local_get(code, L_LEN);
        emit_i32_const(code, io_count);
        emit_i32_load(code, 0);
        code.push(0x6A);
        emit_local_tee(code, L_LEN);
        emit_local_get(code, L_CAP);
        code.push(0x46); // i32.eq
        code.extend_from_slice(&[0x0D, 0]); // br_if $read
    } else {
        // nread = i32.load(io_count)
        emit_i32_const(code, io_count);
        emit_i32_load(code, 0);
        emit_local_tee(code, L_TMP);
        code.push(0x45); // i32.eqz
        code.extend_from_slice(&[0x0D, 1]); // br_if $done (EOF)

        emit_local_get(code, L_LEN);
        emit_local_get(code, L_TMP);
        code.push(0x6A);
        emit_local_set(code, L_LEN);

        code.extend_from_slice(&[0x0C, 0]); // br $read
    }
    code.push(0x0B); // end loop
    code.push(0x0B); // end block

    // Convert cursor back to (L_RAW = base, L_LEN = ptr - base).
    emit_local_get(code, L_LEN);
    emit_i32_const(code, base as i32);
    emit_local_tee(code, L_RAW);
    code.push(0x6B);
    emit_local_set(code, L_LEN);
}

/// Single-shot stdin reader using `squid:alloc_raw`: streams contiguously in-place from
/// `L_RAW = alloc_raw(0)` up to `(memory.size << 16)` with zero `memory.copy` and zero
/// upfront `memory.grow`, growing via `alloc_raw` only when stdin fills linear memory,
/// and committing the exact `hdr + L_LEN` bytes to `arena_top` at EOF.
fn emit_read_stdin_alloc_raw(
    code: &mut Vec<u8>,
    alloc_raw_fn: u32,
    fd_read_fn: u32,
    with_header: bool,
    scratch_base: i32,
    short_read_eof: bool,
) {
    let hdr = if with_header { 4 } else { 0 };
    // L_RAW = alloc_raw(0) (16-byte aligned start of free arena; no page growth).
    emit_i32_const(code, 0);
    emit_call(code, alloc_raw_fn);
    emit_local_set(code, L_RAW);
    emit_i32_const(code, 0);
    emit_local_set(code, L_USED);
    // L_NEW = L_RAW + hdr (constant payload start address).
    emit_local_get(code, L_RAW);
    if hdr != 0 {
        emit_i32_const(code, hdr);
        code.push(0x6A); // i32.add
    }
    emit_local_set(code, L_NEW);

    code.extend_from_slice(&[0x02, 0x40]); // block $done
    code.extend_from_slice(&[0x03, 0x40]); // loop $read

    // cur_end = memory.size << 16 (stored in L_TMP).
    code.extend_from_slice(&[0x3F, 0x00]); // memory.size 0
    emit_i32_const(code, 16);
    code.push(0x74); // i32.shl
    emit_local_set(code, L_TMP);

    // Grow 1 page via alloc_raw if (L_NEW + L_LEN) >= cur_end so r.page_top stays synced.
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_LEN);
    code.push(0x6A); // i32.add
    emit_local_get(code, L_TMP);
    code.push(0x4F); // i32.ge_u
    code.extend_from_slice(&[0x04, 0x40]); // if
    // target_used = (cur_end - L_RAW) + 16 (always a multiple of 16, strictly > L_USED).
    emit_local_get(code, L_TMP);
    emit_local_get(code, L_RAW);
    code.push(0x6B); // i32.sub
    emit_i32_const(code, 16);
    code.push(0x6A); // i32.add
    emit_local_tee(code, L_TMP);
    emit_local_get(code, L_USED);
    code.push(0x6B); // i32.sub -> delta
    emit_call(code, alloc_raw_fn);
    code.push(0x1A); // drop
    emit_local_get(code, L_TMP);
    emit_local_set(code, L_USED);
    code.extend_from_slice(&[0x0C, 1]); // br $read (recompute cur_end = memory.size << 16)
    code.push(0x0B); // end if

    // L_CAP = cur_end - L_NEW (available payload capacity from L_NEW up to cur_end).
    emit_local_get(code, L_TMP);
    emit_local_get(code, L_NEW);
    code.push(0x6B); // i32.sub
    emit_local_set(code, L_CAP);

    emit_read_iteration(code, fd_read_fn, hdr, scratch_base, short_read_eof);

    // Commit exact stdin bytes to arena_top: if (L_LEN + hdr) > L_USED, reserve the remainder.
    emit_local_get(code, L_LEN);
    if hdr != 0 {
        emit_i32_const(code, hdr);
        code.push(0x6A); // i32.add
    }
    emit_local_tee(code, L_TMP);
    emit_local_get(code, L_USED);
    code.push(0x4B); // i32.gt_u
    code.extend_from_slice(&[0x04, 0x40]); // if
    emit_local_get(code, L_TMP);
    emit_local_get(code, L_USED);
    code.push(0x6B); // i32.sub
    emit_call(code, alloc_raw_fn);
    code.push(0x1A); // drop
    code.push(0x0B); // end if
}

/// Legacy transport-bank stdin reader (when wrapping a non-single-shot ABI 8 module).
/// Reads all bytes from fd 0 into `L_RAW` (length stored in `L_LEN`).
/// If `with_header` is true, reserves 4 bytes at `L_RAW + 0` and writes payload starting at `L_RAW + 4`.
fn emit_read_stdin_bytes(
    code: &mut Vec<u8>,
    alloc_fn: u32,
    fd_read_fn: u32,
    with_header: bool,
    scratch_base: i32,
    short_read_eof: bool,
) {
    let hdr = if with_header { 4 } else { 0 };
    emit_i32_const(code, 65536);
    emit_local_set(code, L_CAP);
    emit_i32_const(code, 65536 + hdr);
    emit_call(code, alloc_fn);
    emit_local_set(code, L_RAW);
    emit_i32_const(code, 65536 + hdr);
    emit_local_set(code, L_USED);

    code.extend_from_slice(&[0x02, 0x40]); // block $done
    code.extend_from_slice(&[0x03, 0x40]); // loop $read

    // Grow buffer if L_LEN == L_CAP
    emit_local_get(code, L_LEN);
    emit_local_get(code, L_CAP);
    code.push(0x46); // i32.eq
    code.extend_from_slice(&[0x04, 0x40]); // if
    emit_local_get(code, L_CAP);
    emit_i32_const(code, 2);
    code.push(0x6C); // i32.mul
    emit_local_tee(code, L_CAP);
    if hdr != 0 {
        emit_i32_const(code, hdr);
        code.push(0x6A); // i32.add
    }
    emit_local_tee(code, L_TMP); // allocation size (always 4-byte aligned)
    emit_call(code, alloc_fn);
    emit_local_set(code, L_NEW);
    // Recompute relocated L_RAW = (L_NEW - L_USED) + L_RAW_OFF
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_USED);
    code.push(0x6B); // i32.sub
    emit_local_get(code, L_RAW_OFF);
    code.push(0x6A); // i32.add
    emit_local_set(code, L_RAW);
    // memory.copy(L_NEW + hdr, L_RAW + hdr, L_LEN)
    emit_local_get(code, L_NEW);
    if hdr != 0 {
        emit_i32_const(code, hdr);
        code.push(0x6A);
    }
    emit_local_get(code, L_RAW);
    if hdr != 0 {
        emit_i32_const(code, hdr);
        code.push(0x6A);
    }
    emit_local_get(code, L_LEN);
    code.extend_from_slice(&[0xFC, 10, 0x00, 0x00]); // memory.copy 0 0
    // Update L_RAW_OFF = L_USED, L_USED += L_TMP, L_RAW = L_NEW
    emit_local_get(code, L_USED);
    emit_local_set(code, L_RAW_OFF);
    emit_local_get(code, L_USED);
    emit_local_get(code, L_TMP);
    code.push(0x6A);
    emit_local_set(code, L_USED);
    emit_local_get(code, L_NEW);
    emit_local_set(code, L_RAW);
    code.push(0x0B); // end if

    emit_read_iteration(code, fd_read_fn, hdr, scratch_base, short_read_eof);
}

/// Finish one stdin iteration inside the reader's outer block and loop.
fn emit_read_iteration(
    code: &mut Vec<u8>,
    fd_read_fn: u32,
    hdr: i32,
    scratch_base: i32,
    short_read_eof: bool,
) {
    let io_count = scratch_base + 8;
    // iov.buf = L_RAW + hdr + L_LEN
    emit_i32_const(code, scratch_base);
    emit_local_get(code, L_RAW);
    emit_local_get(code, L_LEN);
    code.push(0x6A);
    if hdr != 0 {
        emit_i32_const(code, hdr);
        code.push(0x6A);
    }
    emit_i32_store(code, 0);

    // iov.len = L_CAP - L_LEN
    emit_i32_const(code, scratch_base + 4);
    emit_local_get(code, L_CAP);
    emit_local_get(code, L_LEN);
    code.push(0x6B); // i32.sub
    emit_i32_store(code, 0);

    // fd_read(0, scratch_base, 1, io_count)
    emit_i32_const(code, 0);
    emit_i32_const(code, scratch_base);
    emit_i32_const(code, 1);
    emit_i32_const(code, io_count);
    emit_call(code, fd_read_fn);
    code.extend_from_slice(&[0x0D, 1]); // br_if $done (if errno != 0)

    if short_read_eof {
        // Advance L_LEN and loop only if the buffer completely filled (L_LEN == L_CAP).
        emit_local_get(code, L_LEN);
        emit_i32_const(code, io_count);
        emit_i32_load(code, 0);
        code.push(0x6A);
        emit_local_tee(code, L_LEN);
        emit_local_get(code, L_CAP);
        code.push(0x46); // i32.eq
        code.extend_from_slice(&[0x0D, 0]); // br_if $read
    } else {
        // nread = i32.load(io_count)
        emit_i32_const(code, io_count);
        emit_i32_load(code, 0);
        emit_local_tee(code, L_TMP);
        code.push(0x45); // i32.eqz
        code.extend_from_slice(&[0x0D, 1]); // br_if $done (EOF)

        emit_local_get(code, L_LEN);
        emit_local_get(code, L_TMP);
        code.push(0x6A);
        emit_local_set(code, L_LEN);

        code.extend_from_slice(&[0x0C, 0]); // br $read
    }
    code.push(0x0B); // end loop
    code.push(0x0B); // end block
}

/// Decodes UTF-8 bytes in `L_RAW[0..L_LEN]` into `U32` codepoints at `L_PKT` (count in `L_OUT`).
/// If `with_header` is true, writes a 4-byte count header at `L_PKT + 0` and data at `L_PKT + 4`.
fn emit_utf8_to_u32_buf(code: &mut Vec<u8>, mode: StdinAllocMode, with_header: bool) {
    let hdr = if with_header { 4 } else { 0 };
    match mode {
        StdinAllocMode::None => unreachable!(),
        StdinAllocMode::DirectMemory { .. } => {
            // L_PKT = align16(L_RAW + L_LEN)
            emit_local_get(code, L_RAW);
            emit_local_get(code, L_LEN);
            code.push(0x6A);
            emit_i32_const(code, 15);
            code.push(0x6A);
            emit_i32_const(code, -16);
            code.push(0x71); // i32.and
            emit_local_tee(code, L_PKT);
            // needed_end = L_PKT + hdr + (L_LEN << 2)
            emit_local_get(code, L_LEN);
            emit_i32_const(code, 2);
            code.push(0x74);
            code.push(0x6A);
            if hdr != 0 {
                emit_i32_const(code, hdr);
                code.push(0x6A);
            }
            emit_local_tee(code, L_NEW);
            // cur_end = memory.size(0) << 16
            code.extend_from_slice(&[0x3F, 0x00]);
            emit_i32_const(code, 16);
            code.push(0x74);
            emit_local_tee(code, L_TMP);
            code.push(0x4B); // i32.gt_u
            code.extend_from_slice(&[0x04, 0x40]); // if needed_end > cur_end
            emit_local_get(code, L_NEW);
            emit_local_get(code, L_TMP);
            code.push(0x6B);
            emit_i32_const(code, 65535);
            code.push(0x6A);
            emit_i32_const(code, 16);
            code.push(0x76); // i32.shr_u
            code.extend_from_slice(&[0x40, 0x00]); // memory.grow 0
            emit_i32_const(code, 0);
            code.push(0x48); // i32.lt_s
            code.extend_from_slice(&[0x04, 0x40]);
            code.push(0x00); // unreachable
            code.push(0x0B);
            code.push(0x0B);
        }
        StdinAllocMode::AllocRaw(alloc_raw_fn) => {
            emit_local_get(code, L_LEN);
            emit_i32_const(code, 2);
            code.push(0x74); // i32.shl
            if hdr != 0 {
                emit_i32_const(code, hdr);
                code.push(0x6A);
            }
            emit_call(code, alloc_raw_fn);
            emit_local_set(code, L_PKT);
        }
        StdinAllocMode::TransportAlloc(alloc_fn) => {
            // Allocate worst-case hdr + L_LEN * 4 bytes (always 4-byte aligned).
            emit_local_get(code, L_LEN);
            emit_i32_const(code, 2);
            code.push(0x74); // i32.shl
            if hdr != 0 {
                emit_i32_const(code, hdr);
                code.push(0x6A); // i32.add
            }
            emit_local_tee(code, L_TMP);
            emit_call(code, alloc_fn);
            emit_local_set(code, L_PKT);
            // Recompute relocated L_RAW = (L_PKT - L_USED) + L_RAW_OFF in case the bank moved.
            emit_local_get(code, L_PKT);
            emit_local_get(code, L_USED);
            code.push(0x6B); // i32.sub
            emit_local_get(code, L_RAW_OFF);
            code.push(0x6A); // i32.add
            emit_local_set(code, L_RAW);
            emit_local_get(code, L_USED);
            emit_local_get(code, L_TMP);
            code.push(0x6A);
            emit_local_set(code, L_USED);
        }
    }

    emit_i32_const(code, 0);
    emit_local_set(code, L_IDX);
    emit_i32_const(code, 0);
    emit_local_set(code, L_OUT);

    code.extend_from_slice(&[0x02, 0x40]); // block $done
    code.extend_from_slice(&[0x03, 0x40]); // loop $dec

    emit_local_get(code, L_IDX);
    emit_local_get(code, L_LEN);
    code.push(0x4F); // i32.ge_u
    code.extend_from_slice(&[0x0D, 1]); // br_if $done

    // L_TMP = b0 = load8_u(L_RAW + L_IDX)
    emit_local_get(code, L_RAW);
    emit_local_get(code, L_IDX);
    code.push(0x6A);
    emit_i32_load8_u(code, 0);
    emit_local_tee(code, L_TMP);

    // ASCII fast path: b0 < 0x80
    emit_i32_const(code, 0x80);
    code.push(0x49); // i32.lt_u
    code.extend_from_slice(&[0x04, 0x40]); // if ASCII
    emit_local_get(code, L_IDX);
    emit_i32_const(code, 1);
    code.push(0x6A);
    emit_local_set(code, L_IDX);
    code.push(0x05); // else multibyte

    // 2-byte: (b0 & 0xE0) == 0xC0 && idx + 1 < len
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0xE0);
    code.push(0x71); // i32.and
    emit_i32_const(code, 0xC0);
    code.push(0x46); // i32.eq
    emit_local_get(code, L_IDX);
    emit_i32_const(code, 1);
    code.push(0x6A);
    emit_local_get(code, L_LEN);
    code.push(0x49); // i32.lt_u
    code.push(0x71); // i32.and
    code.extend_from_slice(&[0x04, 0x40]); // if 2-byte
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0x1F);
    code.push(0x71);
    emit_i32_const(code, 6);
    code.push(0x74);
    emit_local_get(code, L_RAW);
    emit_local_get(code, L_IDX);
    code.push(0x6A);
    emit_i32_load8_u(code, 1);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    code.push(0x72); // i32.or
    emit_local_set(code, L_TMP);
    emit_local_get(code, L_IDX);
    emit_i32_const(code, 2);
    code.push(0x6A);
    emit_local_set(code, L_IDX);
    code.push(0x05); // else 3/4/invalid

    // 3-byte: (b0 & 0xF0) == 0xE0 && idx + 2 < len
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0xF0);
    code.push(0x71);
    emit_i32_const(code, 0xE0);
    code.push(0x46);
    emit_local_get(code, L_IDX);
    emit_i32_const(code, 2);
    code.push(0x6A);
    emit_local_get(code, L_LEN);
    code.push(0x49);
    code.push(0x71);
    code.extend_from_slice(&[0x04, 0x40]); // if 3-byte
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0x0F);
    code.push(0x71);
    emit_i32_const(code, 12);
    code.push(0x74);
    emit_local_get(code, L_RAW);
    emit_local_get(code, L_IDX);
    code.push(0x6A);
    emit_i32_load8_u(code, 1);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    emit_i32_const(code, 6);
    code.push(0x74);
    code.push(0x72);
    emit_local_get(code, L_RAW);
    emit_local_get(code, L_IDX);
    code.push(0x6A);
    emit_i32_load8_u(code, 2);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    code.push(0x72);
    emit_local_set(code, L_TMP);
    emit_local_get(code, L_IDX);
    emit_i32_const(code, 3);
    code.push(0x6A);
    emit_local_set(code, L_IDX);
    code.push(0x05); // else 4/invalid

    // 4-byte: (b0 & 0xF8) == 0xF0 && idx + 3 < len
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0xF8);
    code.push(0x71);
    emit_i32_const(code, 0xF0);
    code.push(0x46);
    emit_local_get(code, L_IDX);
    emit_i32_const(code, 3);
    code.push(0x6A);
    emit_local_get(code, L_LEN);
    code.push(0x49);
    code.push(0x71);
    code.extend_from_slice(&[0x04, 0x40]); // if 4-byte
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0x07);
    code.push(0x71);
    emit_i32_const(code, 18);
    code.push(0x74);
    emit_local_get(code, L_RAW);
    emit_local_get(code, L_IDX);
    code.push(0x6A);
    emit_i32_load8_u(code, 1);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    emit_i32_const(code, 12);
    code.push(0x74);
    code.push(0x72);
    emit_local_get(code, L_RAW);
    emit_local_get(code, L_IDX);
    code.push(0x6A);
    emit_i32_load8_u(code, 2);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    emit_i32_const(code, 6);
    code.push(0x74);
    code.push(0x72);
    emit_local_get(code, L_RAW);
    emit_local_get(code, L_IDX);
    code.push(0x6A);
    emit_i32_load8_u(code, 3);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    code.push(0x72);
    emit_local_set(code, L_TMP);
    emit_local_get(code, L_IDX);
    emit_i32_const(code, 4);
    code.push(0x6A);
    emit_local_set(code, L_IDX);
    code.push(0x05); // else invalid -> U+FFFD
    emit_i32_const(code, 0xFFFD);
    emit_local_set(code, L_TMP);
    emit_local_get(code, L_IDX);
    emit_i32_const(code, 1);
    code.push(0x6A);
    emit_local_set(code, L_IDX);

    code.push(0x0B); // end 4-byte if
    code.push(0x0B); // end 3-byte if
    code.push(0x0B); // end 2-byte if
    code.push(0x0B); // end ASCII if

    // Store codepoint at L_PKT + hdr + L_OUT * 4
    emit_local_get(code, L_PKT);
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 2);
    code.push(0x74);
    code.push(0x6A);
    emit_local_get(code, L_TMP);
    emit_i32_store(code, hdr as u32);

    emit_local_get(code, L_OUT);
    emit_i32_const(code, 1);
    code.push(0x6A);
    emit_local_set(code, L_OUT);

    code.extend_from_slice(&[0x0C, 0]); // br $dec
    code.push(0x0B); // end loop
    code.push(0x0B); // end block

    if with_header {
        // Write codepoint count header at L_PKT + 0.
        emit_local_get(code, L_PKT);
        emit_local_get(code, L_OUT);
        emit_i32_store(code, 0);
    }
}

/// Format the magnitude backwards, leaving room at the end for the newline.
fn emit_write_decimal(
    code: &mut Vec<u8>,
    fd_write_fn: u32,
    wide: bool,
    signed: bool,
    scratch_base: i32,
) {
    let decimal_end = scratch_base + DECIMAL_OFFSET;
    let value = if wide { L_RES64 } else { L_RES32 };
    let const_op = if wide { 0x42 } else { 0x41 };
    if signed {
        emit_local_get(code, value);
        code.extend_from_slice(&[const_op, 0, if wide { 0x53 } else { 0x48 }]); // lt_s
        emit_local_tee(code, L_TMP2);
        code.extend_from_slice(&[0x04, 0x40, const_op, 0]); // if negative: 0 - value
        emit_local_get(code, value);
        code.push(if wide { 0x7d } else { 0x6b }); // wrapping sub handles MIN
        emit_local_set(code, value);
        code.push(0x0b);
    }

    emit_i32_const(code, decimal_end - 1);
    emit_local_tee(code, L_OUT);
    emit_i32_const(code, 10);
    emit_i32_store8(code, 0);
    code.extend_from_slice(&[0x03, 0x40]); // loop $digits
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 1);
    code.push(0x6b);
    emit_local_tee(code, L_OUT);
    emit_local_get(code, value);
    code.extend_from_slice(&[const_op, 10, if wide { 0x82 } else { 0x70 }]); // rem_u
    if wide {
        code.push(0xa7); // i32.wrap_i64
    }
    emit_i32_const(code, 48);
    code.push(0x6a);
    emit_i32_store8(code, 0);
    emit_local_get(code, value);
    code.extend_from_slice(&[const_op, 10, if wide { 0x80 } else { 0x6e }]); // div_u
    emit_local_tee(code, value);
    if wide {
        code.extend_from_slice(&[0x50, 0x45]); // i64.eqz, i32.eqz
    }
    code.extend_from_slice(&[0x0d, 0, 0x0b]); // br_if $digits; end

    if signed {
        emit_local_get(code, L_TMP2);
        code.extend_from_slice(&[0x04, 0x40]);
        emit_local_get(code, L_OUT);
        emit_i32_const(code, 1);
        code.push(0x6b);
        emit_local_tee(code, L_OUT);
        emit_i32_const(code, 45);
        emit_i32_store8(code, 0);
        code.push(0x0b);
    }

    emit_write_loop(code, L_OUT, None, fd_write_fn, scratch_base);
}

fn emit_write_bool(code: &mut Vec<u8>, fd_write_fn: u32, scratch_base: i32) {
    emit_i32_const(code, scratch_base + 16);
    emit_local_set(code, L_OUT);

    emit_local_get(code, L_RES32);
    code.extend_from_slice(&[0x04, 0x40]); // if true
    for (i, &b) in b"true\n".iter().enumerate() {
        emit_local_get(code, L_OUT);
        emit_i32_const(code, i32::from(b));
        emit_i32_store8(code, i as u32);
    }
    emit_i32_const(code, 5);
    emit_local_set(code, L_TMP);
    code.push(0x05); // else false
    for (i, &b) in b"false\n".iter().enumerate() {
        emit_local_get(code, L_OUT);
        emit_i32_const(code, i32::from(b));
        emit_i32_store8(code, i as u32);
    }
    emit_i32_const(code, 6);
    emit_local_set(code, L_TMP);
    code.push(0x0B);

    emit_write_slice(code, L_OUT, L_TMP, fd_write_fn, scratch_base);
}

/// Encodes `ArrayU32` (`Text`) at `L_RES32` to UTF-8 and writes it + '\n' to stdout in chunks.
fn emit_write_u32_text(code: &mut Vec<u8>, fd_write_fn: u32, scratch_base: i32) {
    // L_LEN = codepoint count; L_IDX = 0; L_OUT = chunk_len (stored at scratch_base + 16)
    emit_local_get(code, L_RES32);
    emit_i32_load(code, 0);
    emit_local_set(code, L_LEN);
    emit_i32_const(code, 0);
    emit_local_set(code, L_IDX);
    emit_i32_const(code, 0);
    emit_local_set(code, L_OUT);

    code.extend_from_slice(&[0x02, 0x40]); // block $done
    code.extend_from_slice(&[0x03, 0x40]); // loop $enc

    emit_local_get(code, L_IDX);
    emit_local_get(code, L_LEN);
    code.push(0x4F); // i32.ge_u
    code.extend_from_slice(&[0x0D, 1]); // br_if $done

    // Flush chunk if L_OUT >= 180 (scratch buffer has 208 bytes at +16..+224)
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 180);
    code.push(0x4F); // i32.ge_u
    code.extend_from_slice(&[0x04, 0x40]);
    emit_i32_const(code, scratch_base + 16);
    emit_local_set(code, L_NEW);
    emit_write_slice(code, L_NEW, L_OUT, fd_write_fn, scratch_base);
    emit_i32_const(code, 0);
    emit_local_set(code, L_OUT);
    code.push(0x0B);

    // L_TMP = codepoint = load(L_RES32 + 4 + L_IDX * 4)
    emit_local_get(code, L_RES32);
    emit_local_get(code, L_IDX);
    emit_i32_const(code, 2);
    code.push(0x74);
    code.push(0x6A);
    emit_i32_load(code, 4);
    emit_local_tee(code, L_TMP);

    // L_NEW = dest ptr = scratch_base + 16 + L_OUT
    emit_i32_const(code, scratch_base + 16);
    emit_local_get(code, L_OUT);
    code.push(0x6A);
    emit_local_set(code, L_NEW);

    // 1-byte: cp < 0x80
    emit_i32_const(code, 0x80);
    code.push(0x49); // i32.lt_u
    code.extend_from_slice(&[0x04, 0x40]);
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_store8(code, 0);
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 1);
    code.push(0x6A);
    emit_local_set(code, L_OUT);
    code.push(0x05);

    // 2-byte: cp < 0x800
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0x800);
    code.push(0x49);
    code.extend_from_slice(&[0x04, 0x40]);
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 6);
    code.push(0x76); // i32.shr_u
    emit_i32_const(code, 0xC0);
    code.push(0x72);
    emit_i32_store8(code, 0);
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    emit_i32_const(code, 0x80);
    code.push(0x72);
    emit_i32_store8(code, 1);
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 2);
    code.push(0x6A);
    emit_local_set(code, L_OUT);
    code.push(0x05);

    // 3-byte: cp < 0x10000
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0x10000);
    code.push(0x49);
    code.extend_from_slice(&[0x04, 0x40]);
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 12);
    code.push(0x76);
    emit_i32_const(code, 0xE0);
    code.push(0x72);
    emit_i32_store8(code, 0);
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 6);
    code.push(0x76);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    emit_i32_const(code, 0x80);
    code.push(0x72);
    emit_i32_store8(code, 1);
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    emit_i32_const(code, 0x80);
    code.push(0x72);
    emit_i32_store8(code, 2);
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 3);
    code.push(0x6A);
    emit_local_set(code, L_OUT);
    code.push(0x05);

    // 4-byte
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 18);
    code.push(0x76);
    emit_i32_const(code, 0x07);
    code.push(0x71);
    emit_i32_const(code, 0xF0);
    code.push(0x72);
    emit_i32_store8(code, 0);
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 12);
    code.push(0x76);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    emit_i32_const(code, 0x80);
    code.push(0x72);
    emit_i32_store8(code, 1);
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 6);
    code.push(0x76);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    emit_i32_const(code, 0x80);
    code.push(0x72);
    emit_i32_store8(code, 2);
    emit_local_get(code, L_NEW);
    emit_local_get(code, L_TMP);
    emit_i32_const(code, 0x3F);
    code.push(0x71);
    emit_i32_const(code, 0x80);
    code.push(0x72);
    emit_i32_store8(code, 3);
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 4);
    code.push(0x6A);
    emit_local_set(code, L_OUT);

    code.push(0x0B); // end 3-byte if
    code.push(0x0B); // end 2-byte if
    code.push(0x0B); // end 1-byte if

    emit_local_get(code, L_IDX);
    emit_i32_const(code, 1);
    code.push(0x6A);
    emit_local_set(code, L_IDX);

    code.extend_from_slice(&[0x0C, 0]); // br $enc
    code.push(0x0B); // end loop
    code.push(0x0B); // end block

    // Append trailing '\n' and flush remaining bytes.
    emit_i32_const(code, scratch_base);
    emit_local_get(code, L_OUT);
    code.push(0x6A);
    emit_i32_const(code, 10);
    emit_i32_store8(code, 16);
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 1);
    code.push(0x6A);
    emit_local_set(code, L_OUT);

    emit_i32_const(code, scratch_base + 16);
    emit_local_set(code, L_NEW);
    emit_write_slice(code, L_NEW, L_OUT, fd_write_fn, scratch_base);
}

/// Writes `len_local` bytes starting at `ptr_local` to fd 1, looping on short writes.
/// Clobbers `ptr_local`, `len_local`, and `L_TMP2`.
fn emit_write_slice(
    code: &mut Vec<u8>,
    ptr_local: u32,
    len_local: u32,
    fd_write_fn: u32,
    scratch_base: i32,
) {
    emit_write_loop(code, ptr_local, Some(len_local), fd_write_fn, scratch_base);
}

// A numeric result always has at least one digit and ends at scratch_base + DECIMAL_OFFSET.
// Other slices may be empty and carry their remaining length in a local.
fn emit_write_loop(
    code: &mut Vec<u8>,
    ptr_local: u32,
    remaining: Option<u32>,
    fd_write_fn: u32,
    scratch_base: i32,
) {
    let io_count = scratch_base + 8;
    let decimal_end = scratch_base + DECIMAL_OFFSET;
    code.extend_from_slice(&[0x02, 0x40]); // block $done
    code.extend_from_slice(&[0x03, 0x40]); // loop $wr

    if let Some(len) = remaining {
        emit_local_get(code, len);
        code.push(0x45); // i32.eqz
        code.extend_from_slice(&[0x0D, 1]);
    }

    emit_i32_const(code, scratch_base);
    emit_local_get(code, ptr_local);
    emit_i32_store(code, 0);

    emit_i32_const(code, scratch_base + 4);
    if let Some(len) = remaining {
        emit_local_get(code, len);
    } else {
        emit_i32_const(code, decimal_end);
        emit_local_get(code, ptr_local);
        code.push(0x6b);
    }
    emit_i32_store(code, 0);

    // fd_write(1, scratch_base, 1, io_count)
    emit_i32_const(code, 1);
    emit_i32_const(code, scratch_base);
    emit_i32_const(code, 1);
    emit_i32_const(code, io_count);
    emit_call(code, fd_write_fn);
    code.extend_from_slice(&[0x0D, 1]); // br_if $done on error

    emit_i32_const(code, io_count);
    emit_i32_load(code, 0);
    emit_local_tee(code, L_TMP2);
    code.push(0x45);
    code.extend_from_slice(&[0x0D, 1]); // br_if $done if 0 written

    emit_local_get(code, ptr_local);
    emit_local_get(code, L_TMP2);
    code.push(0x6A);
    if let Some(len) = remaining {
        emit_local_set(code, ptr_local);
        emit_local_get(code, len);
        emit_local_get(code, L_TMP2);
        code.push(0x6B);
        emit_local_set(code, len);
        code.extend_from_slice(&[0x0C, 0]); // br $wr
    } else {
        emit_local_tee(code, ptr_local);
        emit_i32_const(code, decimal_end);
        code.push(0x49); // i32.lt_u
        code.extend_from_slice(&[0x0D, 0]); // br_if $wr
    }
    code.push(0x0B); // end loop
    code.push(0x0B); // end block
}

fn emit_local_get(out: &mut Vec<u8>, idx: u32) {
    out.push(0x20);
    encode_u32_leb(out, idx);
}

fn emit_local_set(out: &mut Vec<u8>, idx: u32) {
    out.push(0x21);
    encode_u32_leb(out, idx);
}

fn emit_local_tee(out: &mut Vec<u8>, idx: u32) {
    out.push(0x22);
    encode_u32_leb(out, idx);
}

fn emit_call(out: &mut Vec<u8>, idx: u32) {
    out.push(0x10);
    encode_u32_leb(out, idx);
}

fn emit_i32_const(out: &mut Vec<u8>, val: i32) {
    out.push(0x41);
    encode_s32_leb(out, val);
}

#[cfg(test)]
fn emit_i64_const(out: &mut Vec<u8>, val: i64) {
    out.push(0x42);
    encode_s64_leb(out, val);
}

fn emit_i32_load(out: &mut Vec<u8>, offset: u32) {
    out.push(0x28);
    encode_u32_leb(out, 2); // align=4
    encode_u32_leb(out, offset);
}

fn emit_i32_load8_u(out: &mut Vec<u8>, offset: u32) {
    out.push(0x2D);
    encode_u32_leb(out, 0);
    encode_u32_leb(out, offset);
}

fn emit_i32_store(out: &mut Vec<u8>, offset: u32) {
    out.push(0x36);
    encode_u32_leb(out, 2); // align=4
    encode_u32_leb(out, offset);
}

fn emit_i32_store8(out: &mut Vec<u8>, offset: u32) {
    out.push(0x3A);
    encode_u32_leb(out, 0);
    encode_u32_leb(out, offset);
}

fn write_section(out: &mut Vec<u8>, id: u8, payload: &[u8]) {
    out.push(id);
    encode_u32_leb(out, payload.len() as u32);
    out.extend_from_slice(payload);
}

fn encode_name(out: &mut Vec<u8>, s: &str) {
    encode_u32_leb(out, s.len() as u32);
    out.extend_from_slice(s.as_bytes());
}

fn encode_u32_leb(out: &mut Vec<u8>, mut val: u32) {
    loop {
        let mut byte = (val & 0x7F) as u8;
        val >>= 7;
        if val != 0 {
            byte |= 0x80;
        }
        out.push(byte);
        if val == 0 {
            break;
        }
    }
}

fn encode_s32_leb(out: &mut Vec<u8>, mut val: i32) {
    loop {
        let mut byte = (val & 0x7F) as u8;
        val >>= 7;
        let done = (val == 0 && (byte & 0x40) == 0) || (val == -1 && (byte & 0x40) != 0);
        if !done {
            byte |= 0x80;
        }
        out.push(byte);
        if done {
            break;
        }
    }
}

fn encode_s64_leb(out: &mut Vec<u8>, mut val: i64) {
    loop {
        let mut byte = (val & 0x7F) as u8;
        val >>= 7;
        let done = (val == 0 && (byte & 0x40) == 0) || (val == -1 && (byte & 0x40) != 0);
        if !done {
            byte |= 0x80;
        }
        out.push(byte);
        if done {
            break;
        }
    }
}

struct ByteReader<'a> {
    bytes: &'a [u8],
    offset: usize,
}

impl<'a> ByteReader<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, offset: 0 }
    }

    fn remaining(&self) -> usize {
        self.bytes.len().saturating_sub(self.offset)
    }

    fn peek(&self) -> Result<u8, String> {
        self.bytes
            .get(self.offset)
            .copied()
            .ok_or_else(|| "unexpected end of Wasm binary".to_string())
    }

    fn byte(&mut self) -> Result<u8, String> {
        let b = self.peek()?;
        self.offset += 1;
        Ok(b)
    }

    fn take(&mut self, len: usize) -> Result<&'a [u8], String> {
        if len > self.remaining() {
            return Err("truncated Wasm binary".to_string());
        }
        let start = self.offset;
        self.offset += len;
        Ok(&self.bytes[start..self.offset])
    }

    fn u32_leb(&mut self) -> Result<u32, String> {
        let mut value: u32 = 0;
        let mut shift = 0u32;
        for _ in 0..5 {
            let b = self.byte()?;
            if shift == 28 && b > 0x0F {
                return Err("invalid u32 LEB128".to_string());
            }
            value |= u32::from(b & 0x7F) << shift;
            if (b & 0x80) == 0 {
                return Ok(value);
            }
            shift += 7;
        }
        Err("overlong u32 LEB128".to_string())
    }

    fn u64_leb(&mut self) -> Result<u64, String> {
        let mut value: u64 = 0;
        let mut shift = 0u32;
        for _ in 0..10 {
            let b = self.byte()?;
            if shift == 63 && b > 0x01 {
                return Err("invalid u64 LEB128".to_string());
            }
            value |= u64::from(b & 0x7F) << shift;
            if (b & 0x80) == 0 {
                return Ok(value);
            }
            shift += 7;
        }
        Err("overlong u64 LEB128".to_string())
    }

    fn sleb33(&mut self) -> Result<i64, String> {
        let mut value: i64 = 0;
        let mut shift = 0u32;
        for _ in 0..5 {
            let b = self.byte()?;
            value |= i64::from(b & 0x7F) << shift;
            shift += 7;
            if (b & 0x80) == 0 {
                if shift < 64 && (b & 0x40) != 0 {
                    value |= !0i64 << shift;
                }
                return Ok(value);
            }
        }
        Err("overlong s33 LEB128".to_string())
    }

    fn name(&mut self) -> Result<String, String> {
        let len = self.u32_leb()? as usize;
        let bytes = self.take(len)?;
        std::str::from_utf8(bytes)
            .map(|s| s.to_string())
            .map_err(|_| "invalid UTF-8 name in Wasm binary".to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use wtime_runtime::{External, Linker, Memory, RunOutcome, Store, Value};

    fn run_wasi_module(wasm: &[u8], stdin_bytes: &[u8]) -> Vec<u8> {
        let engine = Engine::new(Config::default()).expect("engine");
        let module = engine.compile(wasm).expect("compile wasi module");
        let mut store = Store::new(&engine);
        let mut linker = Linker::new(&engine);

        let mem_cell: Arc<Mutex<Option<Memory>>> = Arc::new(Mutex::new(None));
        let stdin_buf = Arc::new(stdin_bytes.to_vec());
        let stdin_pos = Arc::new(Mutex::new(0usize));
        let stdout_buf: Arc<Mutex<Vec<u8>>> = Arc::new(Mutex::new(Vec::new()));

        for (m, name, _, fty) in module.function_imports() {
            if m == "wasi_snapshot_preview1" && name == "fd_read" {
                let mem_ref = Arc::clone(&mem_cell);
                let in_buf = Arc::clone(&stdin_buf);
                let in_pos = Arc::clone(&stdin_pos);
                let f = store
                    .create_host_func_with_caller(fty.clone(), move |caller, args| {
                        let mem = mem_ref.lock().unwrap().expect("memory initialized");
                        let iovs = match args[1] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let iovs_len = match args[2] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let nread_ptr = match args[3] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let mut total = 0u32;
                        let mut pos = in_pos.lock().unwrap();
                        for idx in 0..iovs_len {
                            let hdr = caller.store().read_memory(mem, u64::from(iovs + idx * 8), 8)?;
                            let ptr = u32::from_le_bytes(hdr[0..4].try_into().unwrap());
                            let len = u32::from_le_bytes(hdr[4..8].try_into().unwrap()) as usize;
                            let avail = in_buf.len().saturating_sub(*pos);
                            let n = avail.min(len).min(137); // force short reads
                            if n > 0 {
                                caller.store().write_memory(mem, u64::from(ptr), &in_buf[*pos..*pos + n])?;
                                *pos += n;
                                total += n as u32;
                            }
                        }
                        caller.store().write_memory(mem, u64::from(nread_ptr), &total.to_le_bytes())?;
                        Ok(vec![Value::I32(0)])
                    })
                    .expect("create fd_read");
                linker
                    .define("wasi_snapshot_preview1", "fd_read", External::Func(f))
                    .expect("link fd_read");
            } else if m == "wasi_snapshot_preview1" && name == "fd_write" {
                let mem_ref = Arc::clone(&mem_cell);
                let out_buf = Arc::clone(&stdout_buf);
                let f = store
                    .create_host_func_with_caller(fty.clone(), move |caller, args| {
                        let mem = mem_ref.lock().unwrap().expect("memory initialized");
                        let iovs = match args[1] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let iovs_len = match args[2] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let nwritten_ptr = match args[3] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let mut total = 0u32;
                        let mut out = out_buf.lock().unwrap();
                        for idx in 0..iovs_len {
                            let hdr = caller.store().read_memory(mem, u64::from(iovs + idx * 8), 8)?;
                            let ptr = u32::from_le_bytes(hdr[0..4].try_into().unwrap());
                            let len = u32::from_le_bytes(hdr[4..8].try_into().unwrap()) as usize;
                            if len > 0 {
                                let len = 1; // force a short write for every multi-byte slice
                                let data = caller.store().read_memory(mem, u64::from(ptr), len)?;
                                out.extend_from_slice(&data);
                                total += len as u32;
                            }
                        }
                        caller.store().write_memory(mem, u64::from(nwritten_ptr), &total.to_le_bytes())?;
                        Ok(vec![Value::I32(0)])
                    })
                    .expect("create fd_write");
                linker
                    .define("wasi_snapshot_preview1", "fd_write", External::Func(f))
                    .expect("link fd_write");
            }
        }

        let instance = linker
            .instantiate(&mut store, &module)
            .expect("instantiate wasi module");
        if let Ok(External::Memory(mem)) = instance.export(&store, "memory") {
            *mem_cell.lock().unwrap() = Some(mem);
        }
        let start = match instance.export(&store, "_start").expect("_start export") {
            External::Func(f) => f,
            _ => panic!("_start is not a function"),
        };
        match store.invoke(start, &[]).expect("invoke _start") {
            RunOutcome::Returned(_) => {}
            other => panic!("unexpected _start outcome: {other:?}"),
        }
        let result = stdout_buf.lock().unwrap().clone();
        result
    }

    fn build_scalar_squid_module(export_name: &str, return_val: i64) -> Vec<u8> {
        scalar_fixture(export_name, 16, return_val)
    }

    fn scalar_fixture(export_name: &str, tag: u8, return_val: i64) -> Vec<u8> {
        let wide = matches!(tag, 16 | 17);
        let mut wasm = WASM_MAGIC.to_vec();
        // Scalar entry with the unit parameter
        let mut ty = Vec::new();
        encode_u32_leb(&mut ty, 1);
        ty.extend_from_slice(&[0x60, 1, VAL_I32, 1, if wide { VAL_I64 } else { VAL_I32 }]);
        write_section(&mut wasm, SEC_TYPE, &ty);
        // Function section: 1 func of type 0
        write_section(&mut wasm, SEC_FUNCTION, &[1, 0]);
        // Export section: export_name -> func 0
        let mut exp = Vec::new();
        encode_u32_leb(&mut exp, 1);
        encode_name(&mut exp, export_name);
        exp.push(0x00);
        encode_u32_leb(&mut exp, 0);
        write_section(&mut wasm, SEC_EXPORT, &exp);
        // Return the constant in its ABI lane.
        let mut body = vec![0]; // 0 locals
        if wide {
            emit_i64_const(&mut body, return_val);
        } else {
            emit_i32_const(&mut body, return_val as i32);
        }
        body.push(0x0B);
        let mut code = Vec::new();
        encode_u32_leb(&mut code, 1);
        encode_u32_leb(&mut code, body.len() as u32);
        code.extend_from_slice(&body);
        write_section(&mut wasm, SEC_CODE, &code);
        // squid:abi v8, one function and zero constants
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.push(8); // version 8
        abi.push(1); // 1 func
        encode_name(&mut abi, export_name);
        abi.push(0); // Unit
        abi.push(tag);
        abi.push(0); // 0 consts
        write_section(&mut wasm, SEC_CUSTOM, &abi);
        wasm
    }

    #[test]
    fn wraps_scalar_squid_module_into_valid_wasi() {
        let raw = build_scalar_squid_module("solve", 42);
        let wrapped = wrap_module_as_wasi(&raw, None).expect("wrap should succeed");
        assert_eq!(wrapped.export_name, "solve");

        let sections = parse_sections(&wrapped.bytes).expect("parse wrapped");
        let exp_sec = sections
            .iter()
            .find(|s| s.id == SEC_EXPORT)
            .expect("export section");
        let exports = parse_exports(exp_sec.payload).expect("parse exports");
        assert_eq!(exports.len(), 2);
        assert!(exports.iter().any(|e| e.name == "_start" && e.kind == 0x00));
        assert!(exports.iter().any(|e| e.name == "memory" && e.kind == 0x02));
        assert!(!sections.iter().any(|s| s.id == SEC_CUSTOM));

        // Unit -> U64 imports only fd_write (no fd_read).
        let imp_sec = sections
            .iter()
            .find(|s| s.id == SEC_IMPORT)
            .expect("import section");
        let mut r = ByteReader::new(imp_sec.payload);
        assert_eq!(r.u32_leb().unwrap(), 1);
        assert_eq!(r.name().unwrap(), "wasi_snapshot_preview1");
        assert_eq!(r.name().unwrap(), "fd_write");

        assert_eq!(run_wasi_module(&wrapped.bytes, b""), b"42\n");
    }

    #[test]
    fn prunes_dead_functions_globals_types_and_tables() {
        let mut wasm = WASM_MAGIC.to_vec();
        // Types:
        // 0: (i32) -> (i64)  [live: solve]
        // 1: () -> (i32)     [dead: unused helper]
        // 2: (i32) -> (i64)  [duplicate of 0, unused]
        // 3: (i32) -> (i32)  [dead: cleanup helper]
        let mut ty = Vec::new();
        encode_u32_leb(&mut ty, 4);
        ty.extend_from_slice(&[0x60, 1, VAL_I32, 1, VAL_I64]);
        ty.extend_from_slice(&[0x60, 0, 1, VAL_I32]);
        ty.extend_from_slice(&[0x60, 1, VAL_I32, 1, VAL_I64]);
        ty.extend_from_slice(&[0x60, 1, VAL_I32, 1, VAL_I32]);
        write_section(&mut wasm, SEC_TYPE, &ty);

        // Functions:
        // 0: dead_fn (type 1)
        // 1: solve (type 0) -> returns global 1
        // 2: cleanup helper (type 3) -> reads global 0
        write_section(&mut wasm, SEC_FUNCTION, &[3, 1, 0, 3]);

        // Unused table + element section referencing dead_fn.
        write_section(&mut wasm, SEC_TABLE, &[1, 0x70, 0x00, 1]);
        write_section(&mut wasm, SEC_MEMORY, &[1, 0x01, 1, 1]);

        // Globals:
        // 0: dead i32 = 99
        // 1: live i64 = 123456
        let mut glob = Vec::new();
        encode_u32_leb(&mut glob, 2);
        glob.extend_from_slice(&[VAL_I32, 1]);
        emit_i32_const(&mut glob, 99);
        glob.push(0x0B);
        glob.extend_from_slice(&[VAL_I64, 0]);
        emit_i64_const(&mut glob, 123456);
        glob.push(0x0B);
        write_section(&mut wasm, SEC_GLOBAL, &glob);

        let exports = [ExportEntry {
            name: "solve".to_string(),
            kind: 0x00,
            index: 1,
        }];
        write_section(&mut wasm, SEC_EXPORT, &encode_exports(&exports));

        // Element section: table 0 offset 0 -> [fn 0]
        let mut elem = Vec::new();
        encode_u32_leb(&mut elem, 1);
        encode_u32_leb(&mut elem, 0);
        emit_i32_const(&mut elem, 0);
        elem.push(0x0B);
        encode_u32_leb(&mut elem, 1);
        encode_u32_leb(&mut elem, 0);
        write_section(&mut wasm, SEC_ELEMENT, &elem);

        // Code bodies:
        let mut b0 = vec![0];
        emit_i32_const(&mut b0, 7);
        b0.push(0x0B);

        let mut b1 = vec![0];
        b1.push(0x23); // global.get 1
        encode_u32_leb(&mut b1, 1);
        b1.push(0x0B);

        let mut b2 = vec![0];
        b2.push(0x23); // global.get 0
        encode_u32_leb(&mut b2, 0);
        b2.push(0x0B);

        let mut code = Vec::new();
        encode_u32_leb(&mut code, 3);
        for b in [&b0, &b1, &b2] {
            encode_u32_leb(&mut code, b.len() as u32);
            code.extend_from_slice(b);
        }
        write_section(&mut wasm, SEC_CODE, &code);

        // Custom sections: squid:abi + name
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1]);
        encode_name(&mut abi, "solve");
        abi.extend_from_slice(&[0, 16, 0]);
        write_section(&mut wasm, SEC_CUSTOM, &abi);

        let mut name_sec = Vec::new();
        encode_name(&mut name_sec, "name");
        name_sec.extend_from_slice(&[0, 0]);
        write_section(&mut wasm, SEC_CUSTOM, &name_sec);

        // Check pure-Rust pruning invariants directly.
        let pruned = wrap_module_as_wasi_inner(
            &wasm,
            None,
            Command::new("squid-test-absent-wasm-opt"),
            WasiOptions::default(),
        )
        .expect("prune");
        let sections = parse_sections(&pruned.bytes).expect("parse pruned");
        assert!(!sections.iter().any(|s| s.id == SEC_TABLE));
        assert!(!sections.iter().any(|s| s.id == SEC_ELEMENT));
        assert!(!sections.iter().any(|s| s.id == SEC_CUSTOM));

        // Only solve + _start should remain in function section (2 defined functions).
        let fn_sec = sections.iter().find(|s| s.id == SEC_FUNCTION).unwrap();
        assert_eq!(parse_u32_vec(fn_sec.payload).unwrap().len(), 2);

        // Only live global (123456) should remain.
        let glob_sec = sections.iter().find(|s| s.id == SEC_GLOBAL).unwrap();
        assert_eq!(parse_globals(glob_sec.payload).unwrap().len(), 1);

        // Only 3 distinct types should remain: fd_write, solve, _start.
        let ty_sec = sections.iter().find(|s| s.id == SEC_TYPE).unwrap();
        assert_eq!(parse_type_entries(ty_sec.payload).unwrap().len(), 3);

        assert_eq!(run_wasi_module(&pruned.bytes, b""), b"123456\n");

        // Full path (including wasm-opt when available) must produce identical stdout.
        let full = wrap_module_as_wasi(&wasm, None).expect("full wrap");
        assert_eq!(run_wasi_module(&full.bytes, b""), b"123456\n");
    }

    #[test]
    fn preserves_indirect_calls_when_optimizing_multiple_tables() {
        let mut wasm = WASM_MAGIC.to_vec();
        // Types:
        // 0: (i32) -> (i64)  [solve]
        // 1: () -> (i64)     [indirect target]
        // 2: () -> (i32)     [dead]
        let mut ty = Vec::new();
        encode_u32_leb(&mut ty, 3);
        ty.extend_from_slice(&[0x60, 1, VAL_I32, 1, VAL_I64]);
        ty.extend_from_slice(&[0x60, 0, 1, VAL_I64]);
        ty.extend_from_slice(&[0x60, 0, 1, VAL_I32]);
        write_section(&mut wasm, SEC_TYPE, &ty);

        // Functions: 0 = dead, 1 = indirect_target, 2 = solve
        write_section(&mut wasm, SEC_FUNCTION, &[3, 2, 1, 0]);
        write_section(&mut wasm, SEC_TABLE, &[2, 0x70, 0x00, 1, 0x70, 0x00, 0]);
        write_section(&mut wasm, SEC_MEMORY, &[1, 0x01, 1, 1]);

        let exports = [ExportEntry {
            name: "solve".to_string(),
            kind: 0x00,
            index: 2,
        }];
        write_section(&mut wasm, SEC_EXPORT, &encode_exports(&exports));

        // Element section: slot 0 -> fn 1
        let mut elem = Vec::new();
        encode_u32_leb(&mut elem, 1);
        encode_u32_leb(&mut elem, 0);
        emit_i32_const(&mut elem, 0);
        elem.push(0x0B);
        encode_u32_leb(&mut elem, 1);
        encode_u32_leb(&mut elem, 1);
        write_section(&mut wasm, SEC_ELEMENT, &elem);

        let mut b0 = vec![0];
        emit_i32_const(&mut b0, 0);
        b0.push(0x0B);

        let mut b1 = vec![0];
        emit_i64_const(&mut b1, 777);
        b1.push(0x0B);

        let mut b2 = vec![0];
        emit_i32_const(&mut b2, 0); // table slot 0
        b2.push(0x11); // call_indirect type 1 table 0
        encode_u32_leb(&mut b2, 1);
        encode_u32_leb(&mut b2, 0);
        b2.push(0x0B);

        let mut code = Vec::new();
        encode_u32_leb(&mut code, 3);
        for b in [&b0, &b1, &b2] {
            encode_u32_leb(&mut code, b.len() as u32);
            code.extend_from_slice(b);
        }
        write_section(&mut wasm, SEC_CODE, &code);

        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1]);
        encode_name(&mut abi, "solve");
        abi.extend_from_slice(&[0, 16, 0]);
        write_section(&mut wasm, SEC_CUSTOM, &abi);

        let pruned = wrap_module_as_wasi_inner(
            &wasm,
            None,
            Command::new("squid-test-absent-wasm-opt"),
            WasiOptions::default(),
        )
        .expect("prune");
        let sections = parse_sections(&pruned.bytes).expect("parse");
        assert!(sections.iter().any(|s| s.id == SEC_TABLE));
        assert!(sections.iter().any(|s| s.id == SEC_ELEMENT));
        // Dead fn 0 pruned; indirect_target + solve + _start = 3 defined funcs.
        let fn_sec = sections.iter().find(|s| s.id == SEC_FUNCTION).unwrap();
        assert_eq!(parse_u32_vec(fn_sec.payload).unwrap().len(), 3);
        assert_eq!(run_wasi_module(&pruned.bytes, b""), b"777\n");

        let full = wrap_module_as_wasi(&wasm, None).expect("full");
        assert!(
            !matches!(full.wasm_opt, WasmOptStatus::Failed(_)),
            "{:?}",
            full.wasm_opt
        );
        assert_eq!(run_wasi_module(&full.bytes, b""), b"777\n");
    }

    #[test]
    fn unit_to_unit_omits_import_section() {
        let mut wasm = WASM_MAGIC.to_vec();
        let mut ty = Vec::new();
        encode_u32_leb(&mut ty, 1);
        ty.extend_from_slice(&[0x60, 1, VAL_I32, 1, VAL_I32]);
        write_section(&mut wasm, SEC_TYPE, &ty);
        write_section(&mut wasm, SEC_FUNCTION, &[1, 0]);
        let exports = [ExportEntry {
            name: "main".to_string(),
            kind: 0x00,
            index: 0,
        }];
        write_section(&mut wasm, SEC_EXPORT, &encode_exports(&exports));
        let mut body = vec![0];
        emit_i32_const(&mut body, 0);
        body.push(0x0B);
        let mut code = Vec::new();
        encode_u32_leb(&mut code, 1);
        encode_u32_leb(&mut code, body.len() as u32);
        code.extend_from_slice(&body);
        write_section(&mut wasm, SEC_CODE, &code);
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1]);
        encode_name(&mut abi, "main");
        abi.extend_from_slice(&[0, 0, 0]); // Unit -> Unit
        write_section(&mut wasm, SEC_CUSTOM, &abi);

        let wrapped = wrap_module_as_wasi(&wasm, None).expect("wrap");
        let sections = parse_sections(&wrapped.bytes).expect("parse");
        assert!(!sections.iter().any(|s| s.id == SEC_IMPORT));
        assert_eq!(run_wasi_module(&wrapped.bytes, b""), b"");
    }

    #[test]
    fn single_shot_view_u8_zero_runtime_and_grows() {
        let mut wasm = WASM_MAGIC.to_vec();
        // Type 0: (start: i32, len: i32) -> (i64)
        let mut ty = Vec::new();
        encode_u32_leb(&mut ty, 1);
        ty.extend_from_slice(&[0x60, 2, VAL_I32, VAL_I32, 1, VAL_I64]);
        write_section(&mut wasm, SEC_TYPE, &ty);
        write_section(&mut wasm, SEC_FUNCTION, &[1, 0]);
        // Memory: min=1, max=16 pages
        write_section(&mut wasm, SEC_MEMORY, &[1, 0x01, 1, 16]);
        let exports = [ExportEntry {
            name: "solve".to_string(),
            kind: 0x00,
            index: 0,
        }];
        write_section(&mut wasm, SEC_EXPORT, &encode_exports(&exports));
        // Body: sum bytes in [param0 .. param0 + param1)
        let mut body = vec![2, 1, VAL_I32, 1, VAL_I64]; // local 2 = i (i32), local 3 = sum (i64)
        body.extend_from_slice(&[0x02, 0x40, 0x03, 0x40]); // block; loop
        emit_local_get(&mut body, 2);
        emit_local_get(&mut body, 1);
        body.push(0x4F); // i32.ge_u
        body.extend_from_slice(&[0x0D, 1]); // br_if block
        emit_local_get(&mut body, 3);
        emit_local_get(&mut body, 0);
        emit_local_get(&mut body, 2);
        body.push(0x6A);
        emit_i32_load8_u(&mut body, 0);
        body.push(0xAD); // i64.extend_i32_u
        body.push(0x7C); // i64.add
        emit_local_set(&mut body, 3);
        emit_local_get(&mut body, 2);
        emit_i32_const(&mut body, 1);
        body.push(0x6A);
        emit_local_set(&mut body, 2);
        body.extend_from_slice(&[0x0C, 0, 0x0B, 0x0B]); // br loop; end; end
        emit_local_get(&mut body, 3);
        body.push(0x0B);
        let mut code = Vec::new();
        encode_u32_leb(&mut code, 1);
        encode_u32_leb(&mut code, body.len() as u32);
        code.extend_from_slice(&body);
        write_section(&mut wasm, SEC_CODE, &code);
        // Custom section: squid:abi v8, 1 func (&[U8] (tag 26) -> U64 (tag 16))
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1]);
        encode_name(&mut abi, "solve");
        abi.extend_from_slice(&[26, 16, 0]);
        write_section(&mut wasm, SEC_CUSTOM, &abi);
        // Custom section: squid:single_shot with rodata_end = 2048
        let mut ss = Vec::new();
        encode_name(&mut ss, "squid:single_shot");
        ss.push(1);
        ss.extend_from_slice(&2048u32.to_le_bytes());
        write_section(&mut wasm, SEC_CUSTOM, &ss);

        let wrapped = wrap_module_as_wasi(&wasm, None).expect("wrap single-shot view");
        let sections = parse_sections(&wrapped.bytes).expect("parse");
        assert!(!sections.iter().any(|s| s.id == SEC_GLOBAL));
        assert!(!sections.iter().any(|s| s.id == SEC_CUSTOM));
        assert_eq!(run_wasi_module(&wrapped.bytes, b""), b"0\n");
        assert_eq!(run_wasi_module(&wrapped.bytes, b"ABC"), b"198\n");
        let big = vec![3u8; 80_000];
        assert_eq!(run_wasi_module(&wrapped.bytes, &big), b"240000\n");
        // Exercise multiple `memory.grow(memory.size)` doublings (1 -> 2 -> 4 pages) under 137-byte reads.
        let multi_grow = vec![5u8; 140_000];
        assert_eq!(run_wasi_module(&wrapped.bytes, &multi_grow), b"700000\n");

        // Runtime-free single-shot modules place WASI scratch at page-0 [0..224) rather than 800.
        let unopt = wrap_module_as_wasi_inner(
            &wasm,
            None,
            Command::new("squid-test-absent-wasm-opt"),
            WasiOptions::default(),
        )
        .expect("wrap unopt");
        assert_eq!(run_wasi_module(&unopt.bytes, &multi_grow), b"700000\n");
        let unopt_sections = parse_sections(&unopt.bytes).expect("parse unopt");
        let code_sec = unopt_sections.iter().find(|s| s.id == SEC_CODE).unwrap();
        let bodies = parse_code_bodies(code_sec.payload).unwrap();
        let start_body = bodies.last().unwrap();
        // Low scratch emits `i32.const 62` (`41 3e`) for decimal newline instead of `862` (`41 de 06`),
        // strips the unnecessary memory max limit (`[1, 0x00, 1]`), and starts DirectMemory stdin at
        // byte 16 (`41 10`) when no static `.bss`/`.rodata` exists.
        assert!(start_body.windows(2).any(|w| w == [0x41, 62]));
        assert!(!start_body.windows(3).any(|w| w == [0x41, 0xde, 0x06]));
        assert!(start_body.windows(2).any(|w| w == [0x41, 16]));
        assert!(!start_body.windows(3).any(|w| w == [0x41, 0x80, 0x10]));
        let mem_sec = unopt_sections.iter().find(|s| s.id == SEC_MEMORY).unwrap();
        assert_eq!(mem_sec.payload, &[1, 0x00, 1]);
    }

    #[test]
    fn single_shot_with_bss_keeps_rodata_end_stdin_base() {
        let mut wasm = WASM_MAGIC.to_vec();
        let mut ty = Vec::new();
        encode_u32_leb(&mut ty, 1);
        ty.extend_from_slice(&[0x60, 2, VAL_I32, VAL_I32, 1, VAL_I32]);
        write_section(&mut wasm, SEC_TYPE, &ty);
        write_section(&mut wasm, SEC_FUNCTION, &[1, 0]);
        write_section(&mut wasm, SEC_MEMORY, &[1, 0x01, 1, 16]);
        write_section(
            &mut wasm,
            SEC_EXPORT,
            &encode_exports(&[ExportEntry {
                name: "solve".to_string(),
                kind: 0x00,
                index: 0,
            }]),
        );
        // Return param0 (stdin base) so we verify `.bss` [2048..6048) is not overlapped.
        let body = [0, 0x20, 0, 0x0b];
        let mut code = vec![1, body.len() as u8];
        code.extend(body);
        write_section(&mut wasm, SEC_CODE, &code);
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1, 5, b's', b'o', b'l', b'v', b'e', 26, 1, 0]);
        write_section(&mut wasm, SEC_CUSTOM, &abi);
        let mut ss = Vec::new();
        encode_name(&mut ss, "squid:single_shot");
        ss.push(1);
        ss.extend_from_slice(&6048u32.to_le_bytes());
        write_section(&mut wasm, SEC_CUSTOM, &ss);

        let wrapped = wrap_module_as_wasi(&wasm, None).expect("wrap bss module");
        assert_eq!(run_wasi_module(&wrapped.bytes, b"abc"), b"6048\n");
    }

    #[test]
    fn single_shot_with_live_global_keeps_high_scratch_base() {
        let mut wasm = WASM_MAGIC.to_vec();
        let mut ty = Vec::new();
        encode_u32_leb(&mut ty, 1);
        ty.extend_from_slice(&[0x60, 2, VAL_I32, VAL_I32, 1, VAL_I32]);
        write_section(&mut wasm, SEC_TYPE, &ty);
        write_section(&mut wasm, SEC_FUNCTION, &[1, 0]);
        write_section(&mut wasm, SEC_MEMORY, &[1, 0x01, 1, 16]);
        // One live mutable global so `low_scratch` must stay off (scratch at 800).
        write_section(&mut wasm, SEC_GLOBAL, &[1, VAL_I32, 1, 0x41, 7, 0x0b]);
        write_section(
            &mut wasm,
            SEC_EXPORT,
            &encode_exports(&[ExportEntry {
                name: "solve".into(),
                kind: 0,
                index: 0,
            }]),
        );
        // Return global 0 + param 1 + i32.load(0) (must stay 0 if page-0 [0..224) was untouched).
        let body = [0, 0x23, 0, 0x20, 1, 0x6a, 0x41, 0, 0x28, 2, 0, 0x6a, 0x0b];
        let mut code = vec![1, body.len() as u8];
        code.extend(body);
        write_section(&mut wasm, SEC_CODE, &code);
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1, 5, b's', b'o', b'l', b'v', b'e', 26, 1, 0]);
        write_section(&mut wasm, SEC_CUSTOM, &abi);
        let mut ss = Vec::new();
        encode_name(&mut ss, "squid:single_shot");
        ss.push(1);
        ss.extend_from_slice(&2048u32.to_le_bytes());
        write_section(&mut wasm, SEC_CUSTOM, &ss);

        let wrapped = wrap_module_as_wasi_inner(
            &wasm,
            None,
            Command::new("squid-test-absent-wasm-opt"),
            WasiOptions::default(),
        )
        .expect("wrap");
        assert_eq!(run_wasi_module(&wrapped.bytes, b"hello"), b"12\n");
    }

    #[test]
    fn decimal_limits_and_bool_survive_one_byte_writes() {
        for (tag, bits, expected) in [
            (1, 0, "0"),
            (14, -1, "255"),
            (1, -1, "4294967295"),
            (15, i32::MIN as i64, "-2147483648"),
            (15, i32::MAX as i64, "2147483647"),
            (16, -1, "18446744073709551615"),
            (17, i64::MIN, "-9223372036854775808"),
            (17, i64::MAX, "9223372036854775807"),
            (2, 0, "false"),
            (2, 1, "true"),
        ] {
            let raw = scalar_fixture("solve", tag, bits);
            for opt in ["squid-test-absent-wasm-opt", "wasm-opt"] {
                let wrapped = wrap_module_as_wasi_inner(
                    &raw,
                    None,
                    Command::new(opt),
                    WasiOptions::default(),
                )
                .unwrap();
                assert_eq!(
                    run_wasi_module(&wrapped.bytes, b""),
                    format!("{expected}\n").as_bytes()
                );
                if !matches!(tag, 16 | 17) && opt != "wasm-opt" {
                    let sections = parse_sections(&wrapped.bytes).unwrap();
                    let code = sections.iter().find(|s| s.id == SEC_CODE).unwrap();
                    let bodies = parse_code_bodies(code.payload).unwrap();
                    assert_eq!(&bodies.last().unwrap()[..3], &[1, L_RES64 as u8, VAL_I32]);
                }
            }
        }
    }

    #[test]
    fn packets_round_trip_through_raw_and_transport_allocators_on_short_io() {
        for (tag, input, text) in [(19, &b"abc"[..], false), (5, "aé日🦑".as_bytes(), true)] {
            for single_shot in [false, true] {
                // solve(packet) returns it untouched. A contiguous bump allocator
                // supplies enough linear memory for several capacity doublings.
                let mut raw = WASM_MAGIC.to_vec();
                write_section(&mut raw, SEC_TYPE, &[1, 0x60, 1, VAL_I32, 1, VAL_I32]);
                write_section(&mut raw, SEC_FUNCTION, &[2, 0, 0]);
                write_section(&mut raw, SEC_MEMORY, &[1, 0, 32]);
                write_section(
                    &mut raw,
                    SEC_GLOBAL,
                    &[1, VAL_I32, 1, 0x41, 0x80, 0x10, 0x0b],
                );
                let alloc = if single_shot {
                    "squid:alloc_raw"
                } else {
                    "squid:allocate"
                };
                let mut exports = vec![
                    ExportEntry {
                        name: "solve".into(),
                        kind: 0,
                        index: 0,
                    },
                    ExportEntry {
                        name: alloc.into(),
                        kind: 0,
                        index: 1,
                    },
                ];
                if !single_shot {
                    exports.push(ExportEntry {
                        name: "squid:reset".into(),
                        kind: 0,
                        index: 0,
                    });
                    exports.push(ExportEntry {
                        name: "squid:memory".into(),
                        kind: 2,
                        index: 0,
                    });
                }
                write_section(&mut raw, SEC_EXPORT, &encode_exports(&exports));
                write_section(
                    &mut raw,
                    SEC_CODE,
                    &[
                        2, 4, 0, 0x20, 0, 0x0b, // return the packet
                        11, 0, 0x23, 0, 0x23, 0, 0x20, 0, 0x6a, 0x24, 0, 0x0b,
                    ],
                );
                let mut abi = Vec::new();
                encode_name(&mut abi, "squid:abi");
                abi.extend_from_slice(&[8, 1, 5, b's', b'o', b'l', b'v', b'e', tag, tag, 0]);
                write_section(&mut raw, SEC_CUSTOM, &abi);
                if single_shot {
                    let mut marker = Vec::new();
                    encode_name(&mut marker, "squid:single_shot");
                    marker.extend_from_slice(&[1, 0, 8, 0, 0]);
                    write_section(&mut raw, SEC_CUSTOM, &marker);
                }
                let wrapped = wrap_module_as_wasi_inner(
                    &raw,
                    None,
                    Command::new("squid-test-absent-wasm-opt"),
                    WasiOptions::default(),
                )
                .unwrap();
                // Exercise packet headers, growth/copy, UTF-8 chunk flushing, and empty writes.
                for bytes in [vec![], input.repeat(if text { 120 } else { 23_900 })] {
                    let mut expected = bytes.clone();
                    if text {
                        expected.push(b'\n');
                    }
                    assert_eq!(run_wasi_module(&wrapped.bytes, &bytes), expected);
                }
            }
        }
    }

    #[test]
    fn direct_u32_view_decodes_utf8_and_passes_element_indices() {
        let mut raw = WASM_MAGIC.to_vec();
        write_section(
            &mut raw,
            SEC_TYPE,
            &[1, 0x60, 2, VAL_I32, VAL_I32, 1, VAL_I32],
        );
        write_section(&mut raw, SEC_FUNCTION, &[1, 0]);
        write_section(&mut raw, SEC_MEMORY, &[1, 1, 1, 16]);
        write_section(
            &mut raw,
            SEC_EXPORT,
            &encode_exports(&[ExportEntry {
                name: "solve".into(),
                kind: 0,
                index: 0,
            }]),
        );
        // Read the last decoded codepoint at (start_elem + len - 1) * 4.
        let body = [
            0, 0x20, 0, 0x20, 1, 0x6a, 0x41, 1, 0x6b, 0x41, 2, 0x74, 0x28, 2, 0, 0x0b,
        ];
        let mut code = vec![1, body.len() as u8];
        code.extend(body);
        write_section(&mut raw, SEC_CODE, &code);
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1, 5, b's', b'o', b'l', b'v', b'e', 24, 1, 0]);
        write_section(&mut raw, SEC_CUSTOM, &abi);
        let mut marker = Vec::new();
        encode_name(&mut marker, "squid:single_shot");
        marker.extend_from_slice(&[1, 0, 8, 0, 0]);
        write_section(&mut raw, SEC_CUSTOM, &marker);
        let wrapped = wrap_module_as_wasi(&raw, None).unwrap();
        let input = "aé日🦑".repeat(8000);
        assert_eq!(
            run_wasi_module(&wrapped.bytes, input.as_bytes()),
            format!("{}\n", '🦑' as u32).as_bytes()
        );
    }

    #[test]
    fn rejects_defined_and_imported_memory64_before_emitting_start() {
        for (id, payload) in [
            (SEC_MEMORY, vec![2, 0, 1, 5, 1, 2]),
            (SEC_IMPORT, vec![1, 1, b'm', 1, b'x', 2, 4, 1]),
        ] {
            let original = scalar_fixture("solve", 1, 0);
            let mut raw = WASM_MAGIC.to_vec();
            for sec in parse_sections(&original).unwrap() {
                if sec.id
                    == if id == SEC_IMPORT {
                        SEC_FUNCTION
                    } else {
                        SEC_EXPORT
                    }
                {
                    write_section(&mut raw, id, &payload);
                }
                write_section(&mut raw, sec.id, sec.payload);
            }
            let error = wrap_module_as_wasi(&raw, None).unwrap_err();
            assert!(
                error.contains("WASI Preview 1") && error.contains("without --memory64"),
                "{error}"
            );
        }
    }

    #[test]
    fn peepholes_respect_instruction_boundaries_and_all_local_accesses() {
        fn rewrite(code: &[u8]) -> Vec<u8> {
            let mut ctx = RemapCtx::new(&[], &[], &[], None);
            let mut body = vec![1, 127, VAL_I32]; // parameter 0 and locals 1..127
            body.extend_from_slice(code);
            body.push(0x0b);
            let out = rewrite_function_body(&body, 1, true, &mut ctx).unwrap();
            out[3..out.len() - 1].to_vec()
        }
        let value = [0x41, 5];
        for (local, extra, keep) in [
            (0, vec![], true),
            (127, vec![], false),
            (1, vec![0x20, 1], true),
            (1, vec![0x21, 1], true),
            (1, vec![0x22, 1], true),
        ] {
            let mut input = value.to_vec();
            input.extend([0x21, local, 0x20, local]);
            input.extend(&extra);
            let mut expected = value.to_vec();
            if keep {
                expected.extend([0x22, local]);
            }
            expected.extend(extra);
            assert_eq!(rewrite(&input), expected);
        }
        for code in [
            vec![0x21, 1, 0x20, 2],
            vec![0x21, 1, 0x02, 0x40, 0x20, 1, 0x0b],
            vec![0x43, 0x21, 1, 0x20, 1], // f32.const immediate
        ] {
            assert_eq!(rewrite(&code), code);
        }
        let trap = [0x41, 0x84, 0x06, 0x41, 0x81, 0x01, 0x36, 2, 0, 0];
        assert_eq!(rewrite(&trap), [0]);
        for (index, replacement) in [(1, 0x85), (7, 1), (8, 4), (9, 1)] {
            let mut other = trap;
            other[index] = replacement;
            assert_eq!(rewrite(&other), other);
        }
        let mut simd = vec![0xfd, 0x0c]; // v128.const containing the entire trap pattern
        simd.extend(trap);
        simd.resize(18, 0);
        assert_eq!(rewrite(&simd), simd);
    }

    #[cfg(unix)]
    #[test]
    fn optimizer_status_distinguishes_process_size_and_validation_results() {
        let engine = Engine::new(Config::default()).unwrap();
        let mut original = WASM_MAGIC.to_vec();
        write_section(&mut original, SEC_CUSTOM, &[1, b'x']);
        let run = |cmd| {
            let mut bytes = original.clone();
            let status = try_optimize_with_wasm_opt(
                cmd,
                &mut bytes,
                &WasmFeaturesUsed::default(),
                &engine,
                WasmOptLevel::Default,
                &[],
            );
            (status, bytes)
        };
        let shell = |script: &str| {
            let mut cmd = Command::new("sh");
            cmd.args(["-c", script]);
            cmd
        };
        assert_eq!(
            run(Command::new("squid-test-absent-wasm-opt")),
            (WasmOptStatus::NotFound, original.clone())
        );
        assert_eq!(
            run(shell("cat")),
            (WasmOptStatus::NotSmaller, original.clone())
        );
        let (status, bytes) = run(shell(
            "cat >/dev/null; echo 'optimizer diagnostic' >&2; exit 7",
        ));
        assert!(matches!(status, WasmOptStatus::Failed(e) if e.contains("optimizer diagnostic")));
        assert_eq!(bytes, original);
        for script in ["cat >/dev/null", "cat >/dev/null; echo broken"] {
            let (status, bytes) = run(shell(script));
            assert!(
                matches!(status, WasmOptStatus::Failed(e) if e.contains("invalid optimizer output"))
            );
            assert_eq!(bytes, original);
        }
        assert_eq!(
            run(shell("head -c 8")),
            (
                WasmOptStatus::Applied {
                    before: original.len(),
                    after: 8,
                },
                WASM_MAGIC.to_vec()
            )
        );
    }

    #[test]
    fn guest_optimization_rejects_lost_squid_metadata() {
        let mut original = WASM_MAGIC.to_vec();
        let mut metadata = Vec::new();
        encode_name(&mut metadata, "squid:tests");
        metadata.push(1);
        write_section(&mut original, SEC_CUSTOM, &metadata);

        assert_eq!(
            validate_guest_optimization(&original, &WASM_MAGIC).unwrap_err(),
            "wasm-opt changed Squid guest metadata"
        );
    }

    #[test]
    fn rejects_unknown_requested_export() {
        let raw = build_scalar_squid_module("solve", 42);
        let err = wrap_module_as_wasi(&raw, Some("missing")).err().expect("should fail");
        assert!(err.contains("missing"));
    }

    #[test]
    fn alloc_raw_stdin_streams_in_place_single_page_and_multipage() {
        // Build a single-shot module exporting `solve(ptr: i32, len: i32) -> i64` (ViewU8 -> U64)
        // and a realistic `squid:alloc_raw(bytes: i32) -> i32` that aligns to 16 bytes and grows
        // linear memory on demand via `memory.grow`, starting at arena_top = 6144, page_top = 65536.
        // `solve` allocates 14000 bytes of scratch via `alloc_raw`, fills scratch with 0xAA,
        // sums all input bytes, and returns `(memory.size << 32) | sum`.
        let mut raw = WASM_MAGIC.to_vec();
        // Type 0: (i32, i32) -> i64  (solve)
        // Type 1: (i32) -> i32       (alloc_raw)
        write_section(
            &mut raw,
            SEC_TYPE,
            &[
                2,
                0x60, 2, VAL_I32, VAL_I32, 1, VAL_I64,
                0x60, 1, VAL_I32, 1, VAL_I32,
            ],
        );
        write_section(&mut raw, SEC_FUNCTION, &[2, 0, 1]);
        // Initial 1 page, max 32 pages.
        write_section(&mut raw, SEC_MEMORY, &[1, 1, 1, 32]);
        // Global 0: mutable i32 arena_top = 6144 (0x1800)
        // Global 1: mutable i32 page_top  = 65536 (0x10000)
        let mut globals = Vec::new();
        encode_u32_leb(&mut globals, 2);
        globals.extend_from_slice(&[VAL_I32, 1]);
        emit_i32_const(&mut globals, 6144);
        globals.push(0x0B);
        globals.extend_from_slice(&[VAL_I32, 1]);
        emit_i32_const(&mut globals, 65536);
        globals.push(0x0B);
        write_section(&mut raw, SEC_GLOBAL, &globals);
        write_section(
            &mut raw,
            SEC_EXPORT,
            &encode_exports(&[
                ExportEntry {
                    name: "solve".into(),
                    kind: 0,
                    index: 0,
                },
                ExportEntry {
                    name: "squid:alloc_raw".into(),
                    kind: 0,
                    index: 1,
                },
            ]),
        );

        // Func 0: solve(ptr=0, len=1) -> i64
        // locals: 2: i32 (scratch), 3: i32 (i), 4: i64 (sum)
        let mut f0 = Vec::new();
        f0.extend_from_slice(&[2, 2, VAL_I32, 1, VAL_I64]);
        // scratch = alloc_raw(14000)
        emit_i32_const(&mut f0, 14000);
        emit_call(&mut f0, 1);
        emit_local_set(&mut f0, 2);
        // memory.fill(scratch, 0xAA, 14000) to detect any overlap with stdin!
        emit_local_get(&mut f0, 2);
        emit_i32_const(&mut f0, 0xAA);
        emit_i32_const(&mut f0, 14000);
        f0.extend_from_slice(&[0xFC, 11, 0x00]); // memory.fill 0
        // sum = sum(mem[ptr + i] for i in 0..len)
        f0.extend_from_slice(&[0x02, 0x40, 0x03, 0x40]); // block, loop
        emit_local_get(&mut f0, 3);
        emit_local_get(&mut f0, 1);
        f0.push(0x4E); // i32.ge_u
        f0.extend_from_slice(&[0x0D, 1]); // br_if block
        emit_local_get(&mut f0, 4);
        emit_local_get(&mut f0, 0);
        emit_local_get(&mut f0, 3);
        f0.push(0x6A); // i32.add
        f0.extend_from_slice(&[0x2D, 0, 0]); // i32.load8_u
        f0.push(0xAD); // i64.extend_i32_u
        f0.push(0x7C); // i64.add
        emit_local_set(&mut f0, 4);
        emit_local_get(&mut f0, 3);
        emit_i32_const(&mut f0, 1);
        f0.push(0x6A);
        emit_local_set(&mut f0, 3);
        f0.extend_from_slice(&[0x0C, 0, 0x0B, 0x0B]); // br loop, end loop, end block
        // return (i64(memory.size) << 32) | sum
        f0.extend_from_slice(&[0x3F, 0x00, 0xAD]); // memory.size 0; i64.extend_i32_u
        f0.extend_from_slice(&[0x42, 32, 0x86]); // i64.const 32; i64.shl
        emit_local_get(&mut f0, 4);
        f0.push(0x84); // i64.or
        f0.push(0x0B);

        // Func 1: alloc_raw(bytes=0) -> i32
        // locals: 1: i32 (addr), 2: i32 (next), 3: i32 (need_pages), 4: i32 (old_pages)
        let mut f1 = Vec::new();
        f1.extend_from_slice(&[1, 4, VAL_I32]);
        // addr = (arena_top + 15) & -16
        f1.extend_from_slice(&[0x23, 0]);
        emit_i32_const(&mut f1, 15);
        f1.push(0x6A);
        emit_i32_const(&mut f1, -16);
        f1.push(0x71); // i32.and
        emit_local_tee(&mut f1, 1);
        emit_local_get(&mut f1, 0);
        f1.push(0x6A);
        emit_local_tee(&mut f1, 2);
        f1.extend_from_slice(&[0x23, 1]); // global.get page_top
        f1.push(0x4B); // i32.gt_u
        f1.extend_from_slice(&[0x04, 0x40]); // if
        emit_local_get(&mut f1, 2);
        f1.extend_from_slice(&[0x23, 1]);
        f1.push(0x6B);
        emit_i32_const(&mut f1, 65535);
        f1.push(0x6A);
        emit_i32_const(&mut f1, 16);
        f1.push(0x76); // i32.shr_u
        emit_local_tee(&mut f1, 3);
        f1.extend_from_slice(&[0x40, 0x00]); // memory.grow 0
        emit_local_set(&mut f1, 4);
        emit_local_get(&mut f1, 4);
        emit_local_get(&mut f1, 3);
        f1.push(0x6A);
        emit_i32_const(&mut f1, 16);
        f1.push(0x74); // i32.shl
        f1.extend_from_slice(&[0x24, 1]); // global.set page_top
        f1.push(0x0B);
        emit_local_get(&mut f1, 2);
        f1.extend_from_slice(&[0x24, 0]); // global.set arena_top
        emit_local_get(&mut f1, 1);
        f1.push(0x0B);

        let mut code = Vec::new();
        encode_u32_leb(&mut code, 2);
        for body in [&f0, &f1] {
            encode_u32_leb(&mut code, body.len() as u32);
            code.extend_from_slice(body);
        }
        write_section(&mut raw, SEC_CODE, &code);

        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        // ViewU8 (tag 26) -> U64 (tag 16)
        abi.extend_from_slice(&[8, 1, 5, b's', b'o', b'l', b'v', b'e', 26, 16, 0]);
        write_section(&mut raw, SEC_CUSTOM, &abi);

        let mut marker = Vec::new();
        encode_name(&mut marker, "squid:single_shot");
        marker.extend_from_slice(&[1, 0, 0x18, 0, 0]); // rodata_end = 6144
        write_section(&mut raw, SEC_CUSTOM, &marker);

        let wrapped = wrap_module_as_wasi_inner(
            &raw,
            None,
            Command::new("squid-test-absent-wasm-opt"),
            WasiOptions::default(),
        )
        .unwrap();

        // 0 B, 20 KiB (must stay on 1 page even with 14 KiB scratch!), exact Page-0 fill (59392 B),
        // and multi-page 150 KiB (3 pages) must all produce exact checksums with zero overlap.
        for (len, expect_one_page) in [
            (0usize, true),
            (20_000, true),
            (59_392, false),
            (150_000, false),
        ] {
            let input: Vec<u8> = (0..len).map(|i| ((i * 31 + 7) % 97) as u8).collect();
            let expected_sum: u64 = input.iter().map(|&b| b as u64).sum();
            let out = String::from_utf8(run_wasi_module(&wrapped.bytes, &input)).unwrap();
            let val: u64 = out.trim().parse().unwrap();
            let pages = val >> 32;
            let got_sum = val & 0xffff_ffff;
            assert_eq!(got_sum, expected_sum, "checksum mismatch for len={len}");
            if expect_one_page {
                assert_eq!(pages, 1, "expected 1 memory page for len={len}, got {pages}");
            }
        }
    }

    fn run_wasi_module_counting_reads(
        wasm: &[u8],
        stdin_bytes: &[u8],
        max_read_chunk: usize,
    ) -> (Vec<u8>, usize) {
        let engine = Engine::new(Config::default()).expect("wtime engine");
        let module = engine.compile(wasm).expect("compile wasi module");
        let mut store = Store::new(&engine);
        let mut linker = Linker::new(&engine);

        let mem_cell: Arc<Mutex<Option<Memory>>> = Arc::new(Mutex::new(None));
        let stdin_buf = Arc::new(stdin_bytes.to_vec());
        let stdin_pos = Arc::new(Mutex::new(0usize));
        let read_calls = Arc::new(Mutex::new(0usize));
        let stdout_buf: Arc<Mutex<Vec<u8>>> = Arc::new(Mutex::new(Vec::new()));

        for (m, name, _, fty) in module.function_imports() {
            if m == "wasi_snapshot_preview1" && name == "fd_read" {
                let mem_ref = Arc::clone(&mem_cell);
                let in_buf = Arc::clone(&stdin_buf);
                let in_pos = Arc::clone(&stdin_pos);
                let calls = Arc::clone(&read_calls);
                let f = store
                    .create_host_func_with_caller(fty.clone(), move |caller, args| {
                        *calls.lock().unwrap() += 1;
                        let mem = mem_ref.lock().unwrap().expect("memory initialized");
                        let iovs = match args[1] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let iovs_len = match args[2] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let nread_ptr = match args[3] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let mut total = 0u32;
                        let mut pos = in_pos.lock().unwrap();
                        for idx in 0..iovs_len {
                            let hdr = caller.store().read_memory(mem, u64::from(iovs + idx * 8), 8)?;
                            let ptr = u32::from_le_bytes(hdr[0..4].try_into().unwrap());
                            let len = u32::from_le_bytes(hdr[4..8].try_into().unwrap()) as usize;
                            let avail = in_buf.len().saturating_sub(*pos);
                            let n = avail.min(len).min(max_read_chunk);
                            if n > 0 {
                                caller.store().write_memory(mem, u64::from(ptr), &in_buf[*pos..*pos + n])?;
                                *pos += n;
                                total += n as u32;
                            }
                        }
                        caller.store().write_memory(mem, u64::from(nread_ptr), &total.to_le_bytes())?;
                        Ok(vec![Value::I32(0)])
                    })
                    .expect("create fd_read");
                linker
                    .define("wasi_snapshot_preview1", "fd_read", External::Func(f))
                    .expect("link fd_read");
            } else if m == "wasi_snapshot_preview1" && name == "fd_write" {
                let mem_ref = Arc::clone(&mem_cell);
                let out_buf = Arc::clone(&stdout_buf);
                let f = store
                    .create_host_func_with_caller(fty.clone(), move |caller, args| {
                        let mem = mem_ref.lock().unwrap().expect("memory initialized");
                        let iovs = match args[1] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let iovs_len = match args[2] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let nwritten_ptr = match args[3] {
                            Value::I32(v) => v as u32,
                            _ => unreachable!(),
                        };
                        let mut total = 0u32;
                        let mut out = out_buf.lock().unwrap();
                        for idx in 0..iovs_len {
                            let hdr = caller.store().read_memory(mem, u64::from(iovs + idx * 8), 8)?;
                            let ptr = u32::from_le_bytes(hdr[0..4].try_into().unwrap());
                            let len = u32::from_le_bytes(hdr[4..8].try_into().unwrap()) as usize;
                            if len > 0 {
                                let data = caller.store().read_memory(mem, u64::from(ptr), len)?;
                                out.extend_from_slice(&data);
                                total += len as u32;
                            }
                        }
                        caller.store().write_memory(mem, u64::from(nwritten_ptr), &total.to_le_bytes())?;
                        Ok(vec![Value::I32(0)])
                    })
                    .expect("create fd_write");
                linker
                    .define("wasi_snapshot_preview1", "fd_write", External::Func(f))
                    .expect("link fd_write");
            }
        }

        let instance = linker.instantiate(&mut store, &module).expect("instantiate");
        if let Ok(External::Memory(mem)) = instance.export(&store, "memory") {
            *mem_cell.lock().unwrap() = Some(mem);
        }
        let start = match instance.export(&store, "_start").expect("_start") {
            External::Func(f) => f,
            _ => panic!("_start is not a function"),
        };
        match store.invoke(start, &[]).expect("run _start") {
            RunOutcome::Returned(_) => {}
            other => panic!("unexpected _start outcome: {other:?}"),
        }
        let out = stdout_buf.lock().unwrap().clone();
        let calls = *read_calls.lock().unwrap();
        (out, calls)
    }

    #[test]
    fn short_read_eof_avoids_second_fd_read_and_still_grows_for_large_inputs() {
        // Single-shot ViewU8 -> U32 summing all input bytes.
        let mut raw = WASM_MAGIC.to_vec();
        write_section(&mut raw, SEC_TYPE, &[1, 0x60, 2, VAL_I32, VAL_I32, 1, VAL_I32]);
        write_section(&mut raw, SEC_FUNCTION, &[1, 0]);
        write_section(&mut raw, SEC_MEMORY, &[1, 1, 1, 32]);
        write_section(&mut raw, SEC_EXPORT, &encode_exports(&[ExportEntry {
            name: "solve".to_string(),
            kind: 0x00,
            index: 0,
        }]));
        let mut f0 = vec![1, 2, VAL_I32]; // local 2 = i, local 3 = sum
        f0.extend_from_slice(&[0x02, 0x40, 0x03, 0x40]);
        emit_local_get(&mut f0, 2);
        emit_local_get(&mut f0, 1);
        f0.push(0x4F); // i32.ge_u
        f0.extend_from_slice(&[0x0D, 1]);
        emit_local_get(&mut f0, 3);
        emit_local_get(&mut f0, 0);
        emit_local_get(&mut f0, 2);
        f0.push(0x6A);
        emit_i32_load8_u(&mut f0, 0);
        f0.push(0x6A);
        emit_local_set(&mut f0, 3);
        emit_local_get(&mut f0, 2);
        emit_i32_const(&mut f0, 1);
        f0.push(0x6A);
        emit_local_set(&mut f0, 2);
        f0.extend_from_slice(&[0x0C, 0, 0x0B, 0x0B]);
        emit_local_get(&mut f0, 3);
        f0.push(0x0B);
        let mut code = Vec::new();
        encode_u32_leb(&mut code, 1);
        encode_u32_leb(&mut code, f0.len() as u32);
        code.extend_from_slice(&f0);
        write_section(&mut raw, SEC_CODE, &code);
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1, 5, b's', b'o', b'l', b'v', b'e', 26, 1, 0]);
        write_section(&mut raw, SEC_CUSTOM, &abi);
        let mut marker = Vec::new();
        encode_name(&mut marker, "squid:single_shot");
        marker.extend_from_slice(&[1, 0, 0x08, 0, 0]); // rodata_end = 2048
        write_section(&mut raw, SEC_CUSTOM, &marker);

        let wrapped = wrap_module_as_wasi_inner(
            &raw,
            None,
            Command::new("squid-test-absent-wasm-opt"),
            WasiOptions {
                short_read_eof: true,
                ..WasiOptions::default()
            },
        )
        .unwrap();

        // Small input: must stop after exactly 1 fd_read call.
        let small = vec![3u8; 1063];
        let (out, calls) = run_wasi_module_counting_reads(&wrapped.bytes, &small, usize::MAX);
        assert_eq!(out, format!("{}\n", 1063 * 3).as_bytes());
        assert_eq!(calls, 1, "short_read_eof should stop after 1 fd_read");

        // Large > 64 KiB input: must grow memory and read all chunks cleanly.
        let large: Vec<u8> = (0..100_000).map(|i| (i % 13) as u8).collect();
        let expected: u32 = large.iter().map(|&b| u32::from(b)).sum();
        let (out, calls) = run_wasi_module_counting_reads(&wrapped.bytes, &large, usize::MAX);
        assert_eq!(out, format!("{expected}\n").as_bytes());
        assert_eq!(calls, 2, "100 KiB fits in 2 buffered reads across 1 -> 2 pages");
    }

    #[test]
    fn streaming_callback_view_u8_devirtualizes_and_streams_in_page_zero() {
        // Synthetic single-shot module matching squidc-goose's layout for
        // `io solve (read_at: U32 -> &[U8]): U32`:
        // - import 0: squid:host/1.call_u32_view_u8 (externref, i32) -> i32
        // - func 1: inner solve(table_idx: i32, env: i32) -> i32 (sums all bytes across chunks)
        // - func 2 (export "solve"): wrapper(externref) -> i32 calling func 1
        // - func 3 (elem[0]): host adapter(env: i32, arg: i32) -> (i32, i32, i32, i32) calling import 0
        let mut raw = WASM_MAGIC.to_vec();
        let mut types = Vec::new();
        encode_u32_leb(&mut types, 4);
        // type 0: (externref, i32) -> i32
        types.extend_from_slice(&[0x60, 2, 0x6F, VAL_I32, 1, VAL_I32]);
        // type 1: (i32, i32) -> i32
        types.extend_from_slice(&[0x60, 2, VAL_I32, VAL_I32, 1, VAL_I32]);
        // type 2: (externref) -> i32
        types.extend_from_slice(&[0x60, 1, 0x6F, 1, VAL_I32]);
        // type 3: (i32, i32) -> (i32, i32, i32, i32)
        types.extend_from_slice(&[0x60, 2, VAL_I32, VAL_I32, 4, VAL_I32, VAL_I32, VAL_I32, VAL_I32]);
        write_section(&mut raw, SEC_TYPE, &types);

        let mut imports = Vec::new();
        encode_u32_leb(&mut imports, 1);
        encode_name(&mut imports, "squid:host/1");
        encode_name(&mut imports, "call_u32_view_u8");
        imports.push(0x00);
        encode_u32_leb(&mut imports, 0);
        write_section(&mut raw, SEC_IMPORT, &imports);

        write_section(&mut raw, SEC_FUNCTION, &[3, 1, 2, 3]);
        // table 0: funcref 1..1, table 1: externref 1..1
        write_section(&mut raw, SEC_TABLE, &[2, 0x70, 1, 1, 1, 0x6F, 1, 1, 1]);
        write_section(&mut raw, SEC_MEMORY, &[1, 1, 1, 32]);
        write_section(&mut raw, SEC_EXPORT, &encode_exports(&[ExportEntry {
            name: "solve".to_string(),
            kind: 0x00,
            index: 2,
        }]));
        // elem 0: table 0, offset 0, [func 3]
        write_section(&mut raw, SEC_ELEMENT, &[1, 0, 0x41, 0x00, 0x0B, 1, 3]);

        // func 1 (inner solve): loops calling call_indirect(type 3, table 0) and sums chunk bytes.
        let mut f1 = vec![1, 5, VAL_I32]; // 2: sum, 3: start, 4: len, 5: i, 6: off
        f1.extend_from_slice(&[0x02, 0x40, 0x03, 0x40]);
        emit_local_get(&mut f1, 1); // env
        emit_local_get(&mut f1, 6); // off
        emit_local_get(&mut f1, 0); // table_idx
        f1.extend_from_slice(&[0x11, 3, 0]); // call_indirect type 3 table 0
        emit_local_set(&mut f1, 4); // len
        emit_local_set(&mut f1, 3); // start
        f1.push(0x1A); // drop gen
        f1.push(0x1A); // drop slot
        emit_local_get(&mut f1, 4);
        f1.push(0x45); // i32.eqz
        f1.extend_from_slice(&[0x0D, 1]); // br_if $eof
        emit_local_get(&mut f1, 6);
        emit_local_get(&mut f1, 4);
        f1.push(0x6A);
        emit_local_set(&mut f1, 6);
        emit_i32_const(&mut f1, 0);
        emit_local_set(&mut f1, 5);
        f1.extend_from_slice(&[0x02, 0x40, 0x03, 0x40]);
        emit_local_get(&mut f1, 5);
        emit_local_get(&mut f1, 4);
        f1.push(0x4F); // i32.ge_u
        f1.extend_from_slice(&[0x0D, 1]);
        emit_local_get(&mut f1, 2);
        emit_local_get(&mut f1, 3);
        emit_local_get(&mut f1, 5);
        f1.push(0x6A);
        emit_i32_load8_u(&mut f1, 0);
        f1.push(0x6A);
        emit_local_set(&mut f1, 2);
        emit_local_get(&mut f1, 5);
        emit_i32_const(&mut f1, 1);
        f1.push(0x6A);
        emit_local_set(&mut f1, 5);
        f1.extend_from_slice(&[0x0C, 0, 0x0B, 0x0B]);
        f1.extend_from_slice(&[0x0C, 0, 0x0B, 0x0B]);
        emit_local_get(&mut f1, 2);
        f1.push(0x0B);

        // func 2 (wrapper): table.set 1; call func 1(0, 0)
        let mut f2 = vec![0];
        emit_i32_const(&mut f2, 0);
        emit_local_get(&mut f2, 0);
        f2.extend_from_slice(&[0x26, 1]); // table.set 1
        emit_i32_const(&mut f2, 0);
        emit_i32_const(&mut f2, 0);
        emit_call(&mut f2, 1);
        f2.push(0x0B);

        // func 3 (host adapter): calls import 0
        let mut f3 = vec![0];
        emit_i32_const(&mut f3, -255);
        emit_i32_const(&mut f3, 1);
        emit_i32_const(&mut f3, 0);
        emit_i32_const(&mut f3, 0);
        f3.extend_from_slice(&[0x25, 1]); // table.get 1
        emit_local_get(&mut f3, 1);
        emit_call(&mut f3, 0);
        f3.push(0x0B);

        let mut code = Vec::new();
        encode_u32_leb(&mut code, 3);
        for body in [&f1, &f2, &f3] {
            encode_u32_leb(&mut code, body.len() as u32);
            code.extend_from_slice(body);
        }
        write_section(&mut raw, SEC_CODE, &code);

        // squid:abi: Callback(4) param=U32(1) result=ViewU8(26), fn result=U32(1)
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1, 5, b's', b'o', b'l', b'v', b'e', 4, 1, 26, 1, 0]);
        write_section(&mut raw, SEC_CUSTOM, &abi);

        let mut marker = Vec::new();
        encode_name(&mut marker, "squid:single_shot");
        marker.extend_from_slice(&[1, 0, 0x08, 0, 0]); // rodata_end = 2048
        write_section(&mut raw, SEC_CUSTOM, &marker);

        // 1. Default mode: must handle forced short reads (137 B chunks) and prune tables/elem.
        let default_wrapped = wrap_module_as_wasi_inner(
            &raw,
            None,
            Command::new("squid-test-absent-wasm-opt"),
            WasiOptions::default(),
        )
        .unwrap();
        let secs = parse_sections(&default_wrapped.bytes).unwrap();
        assert!(!secs.iter().any(|s| s.id == SEC_TABLE), "sole streaming callback should drop tables");
        assert!(!secs.iter().any(|s| s.id == SEC_ELEMENT), "sole streaming callback should drop elem");

        let data: Vec<u8> = (0..7988).map(|i| ((i * 17 + 5) % 91) as u8).collect();
        let expected: u32 = data.iter().map(|&b| u32::from(b)).sum();
        assert_eq!(
            run_wasi_module(&default_wrapped.bytes, &data),
            format!("{expected}\n").as_bytes()
        );

        // 2. Buffered stdin mode: 7988 B = 3*2016 + 1940 => exactly 4 fd_read calls (no 5th EOF call).
        let fast_wrapped = wrap_module_as_wasi_inner(
            &raw,
            None,
            Command::new("squid-test-absent-wasm-opt"),
            WasiOptions {
                short_read_eof: true,
                ..WasiOptions::default()
            },
        )
        .unwrap();
        let (out, calls) = run_wasi_module_counting_reads(&fast_wrapped.bytes, &data, usize::MAX);
        assert_eq!(out, format!("{expected}\n").as_bytes());
        assert_eq!(calls, 4, "7988 B in 2016 B chunks should take exactly 4 fd_read calls");
    }

    #[test]
    fn cold_metadata_prevents_wasm_opt_single_caller_inlining_and_opt_levels_work() {
        // Synthetic single-shot module:
        // - func 0 (cold): () -> i32 { i32.const 42 }
        // - func 1 (export "solve"): () -> i32 { call 0 }
        let mut raw_wasi = WASM_MAGIC.to_vec();
        let mut types_w = Vec::new();
        encode_u32_leb(&mut types_w, 1);
        types_w.extend_from_slice(&[0x60, 1, VAL_I32, 1, VAL_I32]);
        write_section(&mut raw_wasi, SEC_TYPE, &types_w);
        write_section(&mut raw_wasi, SEC_FUNCTION, &[2, 0, 0]);
        write_section(&mut raw_wasi, SEC_MEMORY, &[1, 0, 1]);
        write_section(&mut raw_wasi, SEC_EXPORT, &encode_exports(&[ExportEntry {
            name: "solve".to_string(),
            kind: 0x00,
            index: 1,
        }]));
        let mut wf0 = vec![0];
        emit_local_get(&mut wf0, 0);
        emit_i32_const(&mut wf0, 42);
        wf0.push(0x6A);
        wf0.push(0x0B);
        let mut wf1 = vec![0];
        emit_local_get(&mut wf1, 0);
        emit_call(&mut wf1, 0);
        wf1.push(0x0B);
        let mut wcode = Vec::new();
        encode_u32_leb(&mut wcode, 2);
        for body in [&wf0, &wf1] {
            encode_u32_leb(&mut wcode, body.len() as u32);
            wcode.extend_from_slice(body);
        }
        write_section(&mut raw_wasi, SEC_CODE, &wcode);
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.extend_from_slice(&[8, 1, 5, b's', b'o', b'l', b'v', b'e', 0, 1, 0]);
        write_section(&mut raw_wasi, SEC_CUSTOM, &abi);
        let mut cold = Vec::new();
        encode_name(&mut cold, "squid:cold");
        cold.extend_from_slice(&[1, 1, 0]); // version 1, count 1, func 0
        write_section(&mut raw_wasi, SEC_CUSTOM, &cold);

        // 1. WasmOptLevel::None skips wasm-opt.
        let skipped = wrap_module_as_wasi_with_options(
            &raw_wasi,
            None,
            WasiOptions {
                wasm_opt_level: WasmOptLevel::None,
                ..WasiOptions::default()
            },
        )
        .unwrap();
        assert_eq!(skipped.wasm_opt, WasmOptStatus::Skipped);

        // 2. When wasm-opt is installed, O4 preserves the cold function out-of-line
        //    and applies optimization even when the output is not smaller.
        let opt = wrap_module_as_wasi_with_options(
            &raw_wasi,
            None,
            WasiOptions {
                wasm_opt_level: WasmOptLevel::O4,
                ..WasiOptions::default()
            },
        )
        .unwrap();
        if let WasmOptStatus::Applied { .. } = opt.wasm_opt {
            let secs = parse_sections(&opt.bytes).unwrap();
            let func_sec = secs.iter().find(|s| s.id == SEC_FUNCTION).unwrap();
            let defined_funcs = parse_u32_vec(func_sec.payload).unwrap();
            assert!(
                defined_funcs.len() >= 2,
                "cold helper must remain out-of-line under wasm-opt -O4 (got {} defined funcs)",
                defined_funcs.len()
            );
            assert!(
                !secs.iter().any(|s| s.id == SEC_CUSTOM),
                "WASI output must not retain temporary name section"
            );
            assert_eq!(run_wasi_module(&opt.bytes, &[]), b"42\n");
        }
    }
}
