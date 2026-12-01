use crate::wasm_abi::{
    AbiFunction, ArrayType, ParamType, ResultType, ScalarType, ValueType, parse_abi_manifest,
};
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

const FUNC_SHIFT: u32 = 2; // fd_read = 0, fd_write = 1

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum WasiInputKind {
    Unit,
    ArrayU8,
    ArrayU32,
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

pub struct WasiWrapResult {
    pub bytes: Vec<u8>,
    pub export_name: String,
}

pub fn wrap_module_as_wasi(
    wasm: &[u8],
    requested_export: Option<&str>,
) -> Result<WasiWrapResult, String> {
    if wasm.len() < 8 || wasm[..8] != WASM_MAGIC {
        return Err("input is not a valid WebAssembly binary".to_string());
    }
    let abi = parse_abi_manifest(wasm)?
        .ok_or_else(|| "module does not contain a squid:abi section".to_string())?;
    let target = select_export(&abi.functions, requested_export)?;

    let input_kind = match &target.parameter {
        ParamType::Value(ValueType::Scalar(ScalarType::Unit)) => WasiInputKind::Unit,
        ParamType::Value(ValueType::Array(ArrayType::U8)) => WasiInputKind::ArrayU8,
        ParamType::Value(ValueType::Array(ArrayType::U32)) => WasiInputKind::ArrayU32,
        other => {
            return Err(format!(
                "WASI export `{}` has unsupported parameter type `{other}` (expected `Unit`, `Text` (`#[U32]`), or `#[U8]`)",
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

    let sections = parse_sections(wasm)?;
    if let Some(import_sec) = sections.iter().find(|s| s.id == SEC_IMPORT) {
        check_no_function_imports(import_sec.payload)?;
    }

    let exports = match sections.iter().find(|s| s.id == SEC_EXPORT) {
        Some(sec) => parse_exports(sec.payload)?,
        None => Vec::new(),
    };

    let target_fn_orig = exports
        .iter()
        .find(|e| e.kind == 0x00 && e.name == target.name)
        .map(|e| e.index)
        .ok_or_else(|| format!("Wasm export `{}` not found", target.name))?;

    let alloc_fn_orig = exports
        .iter()
        .find(|e| e.kind == 0x00 && e.name == "squid:allocate")
        .map(|e| e.index);
    let reset_fn_orig = exports
        .iter()
        .find(|e| e.kind == 0x00 && e.name == "squid:reset")
        .map(|e| e.index);
    let finish_fn_orig = exports
        .iter()
        .find(|e| e.kind == 0x00 && e.name == "squid:finish_invocation")
        .map(|e| e.index);

    if matches!(input_kind, WasiInputKind::ArrayU8 | WasiInputKind::ArrayU32)
        && alloc_fn_orig.is_none()
    {
        return Err("module takes an array/Text input but does not export `squid:allocate`".to_string());
    }

    let has_memory_section = sections.iter().any(|s| s.id == SEC_MEMORY);
    let _ = has_memory_section;

    let (type_count, mut type_payload) = match sections.iter().find(|s| s.id == SEC_TYPE) {
        Some(sec) => split_vec_section(sec.payload)?,
        None => (0, Vec::new()),
    };
    let wasi_io_type_idx = type_count;
    // (i32, i32, i32, i32) -> (i32)
    type_payload.extend_from_slice(&[0x60, 4, VAL_I32, VAL_I32, VAL_I32, VAL_I32, 1, VAL_I32]);
    let start_type_idx = type_count + 1;
    // () -> ()
    type_payload.extend_from_slice(&[0x60, 0, 0]);
    let new_type_sec = encode_vec_section(type_count + 2, &type_payload);

    let (orig_import_count, orig_import_body) = match sections.iter().find(|s| s.id == SEC_IMPORT) {
        Some(sec) => split_vec_section(sec.payload)?,
        None => (0, Vec::new()),
    };
    let mut import_body = Vec::new();
    encode_name(&mut import_body, "wasi_snapshot_preview1");
    encode_name(&mut import_body, "fd_read");
    import_body.push(0x00);
    encode_u32_leb(&mut import_body, wasi_io_type_idx);
    encode_name(&mut import_body, "wasi_snapshot_preview1");
    encode_name(&mut import_body, "fd_write");
    import_body.push(0x00);
    encode_u32_leb(&mut import_body, wasi_io_type_idx);
    import_body.extend_from_slice(&orig_import_body);
    let new_import_sec = encode_vec_section(orig_import_count + 2, &import_body);

    let (orig_func_count, mut func_body) = match sections.iter().find(|s| s.id == SEC_FUNCTION) {
        Some(sec) => split_vec_section(sec.payload)?,
        None => (0, Vec::new()),
    };
    encode_u32_leb(&mut func_body, start_type_idx);
    let new_func_sec = encode_vec_section(orig_func_count + 1, &func_body);
    let start_fn_idx = FUNC_SHIFT + orig_func_count;

    let new_mem_sec = match sections.iter().find(|s| s.id == SEC_MEMORY) {
        Some(sec) => sec.payload.to_vec(),
        None => {
            // Scalar-only Squid module without memory: add 1 scratch page for WASI I/O.
            let mut m = Vec::new();
            encode_u32_leb(&mut m, 1);
            m.push(0x01); // has max
            encode_u32_leb(&mut m, 1);
            encode_u32_leb(&mut m, 1);
            m
        }
    };

    let new_global_sec = match sections.iter().find(|s| s.id == SEC_GLOBAL) {
        Some(sec) => Some(rewrite_global_section(sec.payload)?),
        None => None,
    };

    let mut new_exports = Vec::with_capacity(exports.len() + 2);
    let mut has_memory_export = false;
    let mut has_start_export = false;
    for exp in &exports {
        if exp.name == "memory" {
            has_memory_export = true;
        }
        if exp.name == "_start" {
            has_start_export = true;
        }
        let shifted_idx = if exp.kind == 0x00 {
            exp.index + FUNC_SHIFT
        } else {
            exp.index
        };
        new_exports.push(ExportEntry {
            name: exp.name.clone(),
            kind: exp.kind,
            index: shifted_idx,
        });
    }
    if !has_memory_export {
        new_exports.push(ExportEntry {
            name: "memory".to_string(),
            kind: 0x02,
            index: 0,
        });
    }
    if has_start_export {
        return Err("module already exports `_start`".to_string());
    }
    new_exports.push(ExportEntry {
        name: "_start".to_string(),
        kind: 0x00,
        index: start_fn_idx,
    });
    let new_export_sec = encode_exports(&new_exports);

    let new_start_sec = match sections.iter().find(|s| s.id == SEC_START) {
        Some(sec) => {
            let mut r = ByteReader::new(sec.payload);
            let idx = r.u32_leb()?;
            let mut out = Vec::new();
            encode_u32_leb(&mut out, idx + FUNC_SHIFT);
            Some(out)
        }
        None => None,
    };

    let new_elem_sec = match sections.iter().find(|s| s.id == SEC_ELEMENT) {
        Some(sec) => Some(rewrite_element_section(sec.payload)?),
        None => None,
    };

    let new_data_sec = match sections.iter().find(|s| s.id == SEC_DATA) {
        Some(sec) => Some(rewrite_data_section(sec.payload)?),
        None => None,
    };

    let type_result_counts = match sections.iter().find(|s| s.id == SEC_TYPE) {
        Some(sec) => parse_type_result_counts(sec.payload)?,
        None => Vec::new(),
    };
    let func_type_indices = match sections.iter().find(|s| s.id == SEC_FUNCTION) {
        Some(sec) => parse_u32_vec(sec.payload)?,
        None => Vec::new(),
    };
    let result_arity = |orig_fn_idx: u32| -> usize {
        func_type_indices
            .get(orig_fn_idx as usize)
            .and_then(|&ti| type_result_counts.get(ti as usize))
            .copied()
            .unwrap_or(0)
    };

    let start_body = build_wasi_start_body(StartBuildParams {
        target_fn: target_fn_orig + FUNC_SHIFT,
        alloc_fn: alloc_fn_orig.map(|i| i + FUNC_SHIFT),
        reset_fn: reset_fn_orig.map(|i| (i + FUNC_SHIFT, result_arity(i))),
        finish_fn: finish_fn_orig.map(|i| (i + FUNC_SHIFT, result_arity(i))),
        input_kind,
        output_kind,
    });

    let new_code_sec = match sections.iter().find(|s| s.id == SEC_CODE) {
        Some(sec) => rewrite_code_section(sec.payload, &start_body)?,
        None => {
            let mut out = Vec::new();
            encode_u32_leb(&mut out, 1);
            encode_u32_leb(&mut out, start_body.len() as u32);
            out.extend_from_slice(&start_body);
            out
        }
    };

    // Assemble final module in canonical Wasm section order.
    let mut out = Vec::with_capacity(wasm.len() + start_body.len() + 256);
    out.extend_from_slice(&WASM_MAGIC);
    write_section(&mut out, SEC_TYPE, &new_type_sec);
    write_section(&mut out, SEC_IMPORT, &new_import_sec);
    write_section(&mut out, SEC_FUNCTION, &new_func_sec);
    if let Some(sec) = sections.iter().find(|s| s.id == SEC_TABLE) {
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
    for sec in &sections {
        if sec.id == SEC_CUSTOM {
            // Drop sections containing raw function indices that would be stale after shifting.
            if matches!(
                custom_section_name(sec.payload).as_deref(),
                Some("squid:cold" | "name")
            ) {
                continue;
            }
            write_section(&mut out, SEC_CUSTOM, sec.payload);
        }
    }

    // Validate the emitted WASI module immediately with wtime's Wasm validator.
    let engine = Engine::new(Config::default())
        .map_err(|e| format!("wtime engine error while validating WASI output: {e}"))?;
    engine
        .compile(&out)
        .map_err(|e| format!("generated WASI module failed Wasm validation: {e}"))?;

    Ok(WasiWrapResult {
        bytes: out,
        export_name: target.name.clone(),
    })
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

fn custom_section_name(payload: &[u8]) -> Option<String> {
    let mut r = ByteReader::new(payload);
    r.name().ok()
}

fn check_no_function_imports(payload: &[u8]) -> Result<(), String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    for _ in 0..count {
        let module = r.name()?;
        let field = r.name()?;
        let kind = r.byte()?;
        match kind {
            0x00 => {
                let _ = r.u32_leb()?;
                return Err(format!(
                    "cannot build standalone WASI module: module imports host function `{module}.{field}`"
                ));
            }
            0x01 => {
                let _ = r.byte()?;
                skip_limits(&mut r)?;
            }
            0x02 => skip_limits(&mut r)?,
            0x03 => {
                let _ = r.byte()?;
                let _ = r.byte()?;
            }
            0x04 => {
                let _ = r.byte()?;
                let _ = r.u32_leb()?;
            }
            _ => return Err(format!("unknown import kind 0x{kind:02x}")),
        }
    }
    Ok(())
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

fn split_vec_section(payload: &[u8]) -> Result<(u32, Vec<u8>), String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    Ok((count, payload[r.offset..].to_vec()))
}

fn encode_vec_section(count: u32, body: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(body.len() + 5);
    encode_u32_leb(&mut out, count);
    out.extend_from_slice(body);
    out
}

fn rewrite_global_section(payload: &[u8]) -> Result<Vec<u8>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    let mut out = Vec::with_capacity(payload.len());
    encode_u32_leb(&mut out, count);
    for _ in 0..count {
        let valtype = r.byte()?;
        let mutability = r.byte()?;
        out.push(valtype);
        out.push(mutability);
        rewrite_expr(&mut r, &mut out)?;
    }
    Ok(out)
}

fn rewrite_element_section(payload: &[u8]) -> Result<Vec<u8>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    let mut out = Vec::with_capacity(payload.len() + 16);
    encode_u32_leb(&mut out, count);
    for _ in 0..count {
        let flags = r.u32_leb()?;
        encode_u32_leb(&mut out, flags);
        match flags {
            0 => {
                rewrite_expr(&mut r, &mut out)?;
                rewrite_func_index_vec(&mut r, &mut out)?;
            }
            1 => {
                let elemkind = r.byte()?;
                out.push(elemkind);
                rewrite_func_index_vec(&mut r, &mut out)?;
            }
            2 => {
                let table_idx = r.u32_leb()?;
                encode_u32_leb(&mut out, table_idx);
                rewrite_expr(&mut r, &mut out)?;
                let elemkind = r.byte()?;
                out.push(elemkind);
                rewrite_func_index_vec(&mut r, &mut out)?;
            }
            3 => {
                let elemkind = r.byte()?;
                out.push(elemkind);
                rewrite_func_index_vec(&mut r, &mut out)?;
            }
            4 => {
                rewrite_expr(&mut r, &mut out)?;
                let expr_count = r.u32_leb()?;
                encode_u32_leb(&mut out, expr_count);
                for _ in 0..expr_count {
                    rewrite_expr(&mut r, &mut out)?;
                }
            }
            5 => {
                let reftype = r.byte()?;
                out.push(reftype);
                let expr_count = r.u32_leb()?;
                encode_u32_leb(&mut out, expr_count);
                for _ in 0..expr_count {
                    rewrite_expr(&mut r, &mut out)?;
                }
            }
            6 => {
                let table_idx = r.u32_leb()?;
                encode_u32_leb(&mut out, table_idx);
                rewrite_expr(&mut r, &mut out)?;
                let reftype = r.byte()?;
                out.push(reftype);
                let expr_count = r.u32_leb()?;
                encode_u32_leb(&mut out, expr_count);
                for _ in 0..expr_count {
                    rewrite_expr(&mut r, &mut out)?;
                }
            }
            7 => {
                let reftype = r.byte()?;
                out.push(reftype);
                let expr_count = r.u32_leb()?;
                encode_u32_leb(&mut out, expr_count);
                for _ in 0..expr_count {
                    rewrite_expr(&mut r, &mut out)?;
                }
            }
            other => return Err(format!("unsupported element segment flags {other}")),
        }
    }
    Ok(out)
}

fn rewrite_func_index_vec(r: &mut ByteReader<'_>, out: &mut Vec<u8>) -> Result<(), String> {
    let count = r.u32_leb()?;
    encode_u32_leb(out, count);
    for _ in 0..count {
        let idx = r.u32_leb()?;
        encode_u32_leb(out, idx + FUNC_SHIFT);
    }
    Ok(())
}

fn rewrite_data_section(payload: &[u8]) -> Result<Vec<u8>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    let mut out = Vec::with_capacity(payload.len());
    encode_u32_leb(&mut out, count);
    for _ in 0..count {
        let flags = r.u32_leb()?;
        encode_u32_leb(&mut out, flags);
        match flags {
            0 => {
                rewrite_expr(&mut r, &mut out)?;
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
                rewrite_expr(&mut r, &mut out)?;
                let len = r.u32_leb()?;
                encode_u32_leb(&mut out, len);
                out.extend_from_slice(r.take(len as usize)?);
            }
            other => return Err(format!("unsupported data segment flags {other}")),
        }
    }
    Ok(out)
}

fn rewrite_code_section(payload: &[u8], start_body: &[u8]) -> Result<Vec<u8>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()?;
    let mut out = Vec::with_capacity(payload.len() + start_body.len() + 64);
    encode_u32_leb(&mut out, count + 1);

    for _ in 0..count {
        let body_len = r.u32_leb()? as usize;
        let body_bytes = r.take(body_len)?;
        let rewritten = rewrite_function_body(body_bytes)?;
        encode_u32_leb(&mut out, rewritten.len() as u32);
        out.extend_from_slice(&rewritten);
    }

    encode_u32_leb(&mut out, start_body.len() as u32);
    out.extend_from_slice(start_body);
    Ok(out)
}

fn rewrite_function_body(body: &[u8]) -> Result<Vec<u8>, String> {
    let mut r = ByteReader::new(body);
    let mut out = Vec::with_capacity(body.len() + 16);

    // Copy locals declaration verbatim.
    let local_groups = r.u32_leb()?;
    encode_u32_leb(&mut out, local_groups);
    for _ in 0..local_groups {
        let n = r.u32_leb()?;
        let valtype = r.byte()?;
        encode_u32_leb(&mut out, n);
        out.push(valtype);
    }

    rewrite_expr(&mut r, &mut out)?;
    if r.remaining() != 0 {
        return Err(format!(
            "unexpected {} trailing bytes in Wasm function body",
            r.remaining()
        ));
    }
    Ok(out)
}

fn rewrite_expr(r: &mut ByteReader<'_>, out: &mut Vec<u8>) -> Result<(), String> {
    let mut depth: u32 = 1;
    while depth > 0 {
        let op = r.byte()?;
        out.push(op);
        match op {
            0x00 | 0x01 | 0x05 | 0x0A | 0x0F | 0x19 | 0x1A | 0x1B | 0xD1 | 0xD3 | 0xD4 => {}
            0x0B => {
                depth -= 1;
            }
            0x02 | 0x03 | 0x04 | 0x06 => {
                depth += 1;
                copy_blocktype(r, out)?;
            }
            0x1F => {
                // try_table
                depth += 1;
                copy_blocktype(r, out)?;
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
            0x07 | 0x08 | 0x09 | 0x0C | 0x0D | 0x14 | 0x15 | 0x18 | 0x20..=0x26 | 0x3F | 0x40
            | 0xD5 | 0xD6 => {
                copy_u32_leb(r, out)?;
            }
            0x0E => {
                // br_table
                let n = copy_u32_leb(r, out)?;
                for _ in 0..=n {
                    copy_u32_leb(r, out)?;
                }
            }
            0x10 | 0x12 | 0xD2 => {
                // call, return_call, ref.func -> shift function index by +2
                let idx = r.u32_leb()?;
                encode_u32_leb(out, idx + FUNC_SHIFT);
            }
            0x11 | 0x13 => {
                // call_indirect, return_call_indirect
                copy_u32_leb(r, out)?;
                copy_u32_leb(r, out)?;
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
    }
    Ok(())
}

fn copy_blocktype(r: &mut ByteReader<'_>, out: &mut Vec<u8>) -> Result<(), String> {
    let first = r.peek()?;
    if first == 0x40 || matches!(first, 0x7F | 0x7E | 0x7D | 0x7C | 0x7B | 0x70 | 0x6F) {
        out.push(r.byte()?);
        Ok(())
    } else {
        copy_sleb(r, out, 33)
    }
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
    let mut val: u64 = 0;
    let mut shift = 0u32;
    for _ in 0..10 {
        let b = r.byte()?;
        val |= u64::from(b & 0x7F) << shift;
        if (b & 0x80) == 0 {
            out.extend_from_slice(&r.bytes[start..r.offset]);
            return Ok(val);
        }
        shift += 7;
    }
    Err("invalid u64 LEB128".to_string())
}

fn copy_sleb(r: &mut ByteReader<'_>, out: &mut Vec<u8>, bits: u32) -> Result<(), String> {
    let start = r.offset;
    let max_bytes = bits.div_ceil(7);
    for _ in 0..max_bytes {
        let b = r.byte()?;
        if (b & 0x80) == 0 {
            out.extend_from_slice(&r.bytes[start..r.offset]);
            return Ok(());
        }
    }
    Err(format!("invalid s{bits} LEB128"))
}

fn skip_limits(r: &mut ByteReader<'_>) -> Result<(), String> {
    let flags = r.byte()?;
    let _ = r.u32_leb()?;
    if (flags & 0x01) != 0 {
        let _ = r.u32_leb()?;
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

fn parse_type_result_counts(payload: &[u8]) -> Result<Vec<usize>, String> {
    let mut r = ByteReader::new(payload);
    let count = r.u32_leb()? as usize;
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        let form = r.byte()?;
        if form != 0x60 {
            return Err(format!("unsupported Wasm type form 0x{form:02x}"));
        }
        let params = r.u32_leb()? as usize;
        let _ = r.take(params)?;
        let results = r.u32_leb()? as usize;
        let _ = r.take(results)?;
        out.push(results);
    }
    Ok(out)
}

struct StartBuildParams {
    target_fn: u32,
    alloc_fn: Option<u32>,
    reset_fn: Option<(u32, usize)>,
    finish_fn: Option<(u32, usize)>,
    input_kind: WasiInputKind,
    output_kind: WasiOutputKind,
}

// Local indices in generated `_start()`:
// Fixed scratch lives at page-0 [800..1024) (224 bytes, unused gap between trap_site_offset 772..776
// and owner_table 1024..2048), so it never relocates when squid:allocate grows the transport bank.
const SCRATCH_BASE: i32 = 800;
const L_SCRATCH: u32 = 0; // i32: scratch base (0..8 iov, 8..12 nio, 16..224 fmt/utf8 buf)
const L_RAW: u32 = 1; // i32: raw input buffer / packet ptr
const L_CAP: u32 = 2; // i32: capacity in bytes
const L_LEN: u32 = 3; // i32: length in bytes
const L_NEW: u32 = 4; // i32: new buffer on grow / temp ptr
const L_PKT: u32 = 5; // i32: output packet ptr / arg ptr
const L_IDX: u32 = 6; // i32: loop index
const L_OUT: u32 = 7; // i32: output counter / pos / write cursor
const L_TMP: u32 = 8; // i32: byte / codepoint / rem len
const L_TMP2: u32 = 9; // i32: secondary temp / is_neg
const L_RES32: u32 = 10; // i32: 32-bit call result
const L_USED: u32 = 11; // i32: total bytes allocated in transport bank (for relocation tracking)
const L_RAW_OFF: u32 = 12; // i32: byte offset of L_RAW within transport bank
const L_RES64: u32 = 13; // i64: 64-bit call result / u64 formatting value

const FD_READ: u32 = 0;
const FD_WRITE: u32 = 1;

fn build_wasi_start_body(p: StartBuildParams) -> Vec<u8> {
    let mut code = Vec::new();
    // Locals: 13 i32 locals (0..=12) + 1 i64 local (13).
    code.push(2); // 2 local groups
    encode_u32_leb(&mut code, 13);
    code.push(VAL_I32);
    encode_u32_leb(&mut code, 1);
    code.push(VAL_I64);

    // 1. Fixed page-0 scratch [800..1024) never moves across transport reallocations.
    emit_i32_const(&mut code, SCRATCH_BASE);
    emit_local_set(&mut code, L_SCRATCH);
    emit_i32_const(&mut code, 0);
    emit_local_set(&mut code, L_USED);
    emit_i32_const(&mut code, 0);
    emit_local_set(&mut code, L_RAW_OFF);

    // 2. Read stdin and prepare the target function's argument.
    match p.input_kind {
        WasiInputKind::Unit => {
            emit_i32_const(&mut code, 0);
            emit_local_set(&mut code, L_PKT);
        }
        WasiInputKind::ArrayU8 => {
            let alloc_fn = p.alloc_fn.expect("ArrayU8 requires squid:allocate");
            emit_read_stdin_bytes(&mut code, alloc_fn, true);
            // Store length header at L_RAW + 0; L_RAW is already the packet!
            emit_local_get(&mut code, L_RAW);
            emit_local_get(&mut code, L_LEN);
            emit_i32_store(&mut code, 0);
            emit_local_get(&mut code, L_RAW);
            emit_local_set(&mut code, L_PKT);
        }
        WasiInputKind::ArrayU32 => {
            let alloc_fn = p.alloc_fn.expect("ArrayU32 requires squid:allocate");
            emit_read_stdin_bytes(&mut code, alloc_fn, false);
            emit_utf8_to_u32_packet(&mut code, alloc_fn);
        }
    }

    // 3. Call the target Squid export.
    emit_local_get(&mut code, L_PKT);
    emit_call(&mut code, p.target_fn);
    match p.output_kind {
        WasiOutputKind::U64 | WasiOutputKind::I64 => emit_local_set(&mut code, L_RES64),
        _ => emit_local_set(&mut code, L_RES32),
    }

    // 4. Write the result to stdout (fd 1).
    match p.output_kind {
        WasiOutputKind::Unit => {}
        WasiOutputKind::Bool => emit_write_bool(&mut code),
        WasiOutputKind::U8 => {
            emit_local_get(&mut code, L_RES32);
            emit_i32_const(&mut code, 0xFF);
            code.push(0x71); // i32.and
            code.push(0xAD); // i64.extend_i32_u
            emit_local_set(&mut code, L_RES64);
            emit_i32_const(&mut code, 0);
            emit_local_set(&mut code, L_TMP2);
            emit_write_u64_with_sign(&mut code);
        }
        WasiOutputKind::U32 => {
            emit_local_get(&mut code, L_RES32);
            code.push(0xAD); // i64.extend_i32_u
            emit_local_set(&mut code, L_RES64);
            emit_i32_const(&mut code, 0);
            emit_local_set(&mut code, L_TMP2);
            emit_write_u64_with_sign(&mut code);
        }
        WasiOutputKind::I32 => {
            emit_local_get(&mut code, L_RES32);
            code.push(0xAC); // i64.extend_i32_s
            emit_local_set(&mut code, L_RES64);
            emit_prepare_signed_i64(&mut code);
            emit_write_u64_with_sign(&mut code);
        }
        WasiOutputKind::U64 => {
            emit_i32_const(&mut code, 0);
            emit_local_set(&mut code, L_TMP2);
            emit_write_u64_with_sign(&mut code);
        }
        WasiOutputKind::I64 => {
            emit_prepare_signed_i64(&mut code);
            emit_write_u64_with_sign(&mut code);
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
            emit_write_slice(&mut code, L_OUT, L_TMP);
        }
        WasiOutputKind::ArrayU32 => emit_write_u32_text(&mut code),
    }

    // 5. Clean up Squid invocation state if exported.
    if let Some((finish_fn, results)) = p.finish_fn {
        emit_call(&mut code, finish_fn);
        for _ in 0..results {
            code.push(0x1A); // drop
        }
    }
    if let Some((reset_fn, results)) = p.reset_fn {
        emit_i32_const(&mut code, 0);
        emit_call(&mut code, reset_fn);
        for _ in 0..results {
            code.push(0x1A); // drop
        }
    }

    code.push(0x0B); // end function
    code
}

/// Reads all bytes from fd 0 into `L_RAW` (length stored in `L_LEN`).
/// If `with_header` is true, reserves 4 bytes at `L_RAW + 0` and writes payload starting at `L_RAW + 4`.
fn emit_read_stdin_bytes(code: &mut Vec<u8>, alloc_fn: u32, with_header: bool) {
    let hdr = if with_header { 4 } else { 0 };
    emit_i32_const(code, 16384);
    emit_local_set(code, L_CAP);
    emit_i32_const(code, 0);
    emit_local_set(code, L_LEN);
    emit_i32_const(code, 0);
    emit_local_set(code, L_RAW_OFF);
    emit_i32_const(code, 16384 + hdr);
    emit_call(code, alloc_fn);
    emit_local_set(code, L_RAW);
    emit_i32_const(code, 16384 + hdr);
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

    // iov.buf = L_RAW + hdr + L_LEN
    emit_local_get(code, L_SCRATCH);
    emit_local_get(code, L_RAW);
    emit_local_get(code, L_LEN);
    code.push(0x6A);
    if hdr != 0 {
        emit_i32_const(code, hdr);
        code.push(0x6A);
    }
    emit_i32_store(code, 0);

    // iov.len = L_CAP - L_LEN
    emit_local_get(code, L_SCRATCH);
    emit_local_get(code, L_CAP);
    emit_local_get(code, L_LEN);
    code.push(0x6B); // i32.sub
    emit_i32_store(code, 4);

    // fd_read(0, L_SCRATCH, 1, L_SCRATCH + 8)
    emit_i32_const(code, 0);
    emit_local_get(code, L_SCRATCH);
    emit_i32_const(code, 1);
    emit_local_get(code, L_SCRATCH);
    emit_i32_const(code, 8);
    code.push(0x6A);
    emit_call(code, FD_READ);
    code.extend_from_slice(&[0x0D, 1]); // br_if $done (if errno != 0)

    // nread = i32.load(L_SCRATCH + 8)
    emit_local_get(code, L_SCRATCH);
    emit_i32_load(code, 8);
    emit_local_tee(code, L_TMP);
    code.push(0x45); // i32.eqz
    code.extend_from_slice(&[0x0D, 1]); // br_if $done (EOF)

    emit_local_get(code, L_LEN);
    emit_local_get(code, L_TMP);
    code.push(0x6A);
    emit_local_set(code, L_LEN);

    code.extend_from_slice(&[0x0C, 0]); // br $read
    code.push(0x0B); // end loop
    code.push(0x0B); // end block
}

/// Decodes UTF-8 bytes in `L_RAW[0..L_LEN]` into a Squid `#[U32]` packet stored in `L_PKT`.
fn emit_utf8_to_u32_packet(code: &mut Vec<u8>, alloc_fn: u32) {
    // Allocate worst-case 4 + L_LEN * 4 bytes (always 4-byte aligned).
    emit_local_get(code, L_LEN);
    emit_i32_const(code, 2);
    code.push(0x74); // i32.shl
    emit_i32_const(code, 4);
    code.push(0x6A); // i32.add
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

    // Store codepoint at L_PKT + 4 + L_OUT * 4
    emit_local_get(code, L_PKT);
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 2);
    code.push(0x74);
    code.push(0x6A);
    emit_local_get(code, L_TMP);
    emit_i32_store(code, 4);

    emit_local_get(code, L_OUT);
    emit_i32_const(code, 1);
    code.push(0x6A);
    emit_local_set(code, L_OUT);

    code.extend_from_slice(&[0x0C, 0]); // br $dec
    code.push(0x0B); // end loop
    code.push(0x0B); // end block

    // Write codepoint count header at L_PKT + 0.
    emit_local_get(code, L_PKT);
    emit_local_get(code, L_OUT);
    emit_i32_store(code, 0);
}

fn emit_prepare_signed_i64(code: &mut Vec<u8>) {
    emit_local_get(code, L_RES64);
    emit_i64_const(code, 0);
    code.push(0x53); // i64.lt_s
    code.extend_from_slice(&[0x04, 0x40]); // if negative
    emit_i32_const(code, 1);
    emit_local_set(code, L_TMP2);
    emit_i64_const(code, 0);
    emit_local_get(code, L_RES64);
    code.push(0x7D); // i64.sub (wrapping negate works for i64::MIN too!)
    emit_local_set(code, L_RES64);
    code.push(0x05);
    emit_i32_const(code, 0);
    emit_local_set(code, L_TMP2);
    code.push(0x0B);
}

/// Formats `L_RES64` (unsigned) with optional '-' if `L_TMP2 != 0` followed by '\n' to stdout.
fn emit_write_u64_with_sign(code: &mut Vec<u8>) {
    // Buffer end at L_SCRATCH + 64
    emit_local_get(code, L_SCRATCH);
    emit_i32_const(code, 63);
    code.push(0x6A);
    emit_local_tee(code, L_OUT);
    emit_i32_const(code, 10); // '\n'
    emit_i32_store8(code, 0);

    code.extend_from_slice(&[0x03, 0x40]); // loop $digits
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 1);
    code.push(0x6B); // i32.sub
    emit_local_tee(code, L_OUT);

    emit_local_get(code, L_RES64);
    emit_i64_const(code, 10);
    code.push(0x82); // i64.rem_u
    code.push(0xA7); // i32.wrap_i64
    emit_i32_const(code, 48);
    code.push(0x6A);
    emit_i32_store8(code, 0);

    emit_local_get(code, L_RES64);
    emit_i64_const(code, 10);
    code.push(0x80); // i64.div_u
    emit_local_tee(code, L_RES64);
    emit_i64_const(code, 0);
    code.push(0x52); // i64.ne
    code.extend_from_slice(&[0x0D, 0]); // br_if $digits
    code.push(0x0B); // end loop

    // Prepend '-' if L_TMP2 != 0
    emit_local_get(code, L_TMP2);
    code.extend_from_slice(&[0x04, 0x40]);
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 1);
    code.push(0x6B);
    emit_local_tee(code, L_OUT);
    emit_i32_const(code, 45); // '-'
    emit_i32_store8(code, 0);
    code.push(0x0B);

    // L_TMP = (L_SCRATCH + 64) - L_OUT
    emit_local_get(code, L_SCRATCH);
    emit_i32_const(code, 64);
    code.push(0x6A);
    emit_local_get(code, L_OUT);
    code.push(0x6B);
    emit_local_set(code, L_TMP);

    emit_write_slice(code, L_OUT, L_TMP);
}

fn emit_write_bool(code: &mut Vec<u8>) {
    emit_local_get(code, L_SCRATCH);
    emit_i32_const(code, 16);
    code.push(0x6A);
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

    emit_write_slice(code, L_OUT, L_TMP);
}

/// Encodes `ArrayU32` (`Text`) at `L_RES32` to UTF-8 and writes it + '\n' to stdout in chunks.
fn emit_write_u32_text(code: &mut Vec<u8>) {
    // L_LEN = codepoint count; L_IDX = 0; L_OUT = chunk_len (stored at L_SCRATCH + 16)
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
    emit_local_get(code, L_SCRATCH);
    emit_i32_const(code, 16);
    code.push(0x6A);
    emit_local_set(code, L_NEW);
    emit_write_slice(code, L_NEW, L_OUT);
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

    // L_NEW = dest ptr = L_SCRATCH + 16 + L_OUT
    emit_local_get(code, L_SCRATCH);
    emit_local_get(code, L_OUT);
    code.push(0x6A);
    emit_i32_const(code, 16);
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
    emit_local_get(code, L_SCRATCH);
    emit_local_get(code, L_OUT);
    code.push(0x6A);
    emit_i32_const(code, 10);
    emit_i32_store8(code, 16);
    emit_local_get(code, L_OUT);
    emit_i32_const(code, 1);
    code.push(0x6A);
    emit_local_set(code, L_OUT);

    emit_local_get(code, L_SCRATCH);
    emit_i32_const(code, 16);
    code.push(0x6A);
    emit_local_set(code, L_NEW);
    emit_write_slice(code, L_NEW, L_OUT);
}

/// Writes `len_local` bytes starting at `ptr_local` to fd 1, looping on short writes.
/// Clobbers `ptr_local`, `len_local`, and `L_TMP2`.
fn emit_write_slice(code: &mut Vec<u8>, ptr_local: u32, len_local: u32) {
    code.extend_from_slice(&[0x02, 0x40]); // block $done
    code.extend_from_slice(&[0x03, 0x40]); // loop $wr

    emit_local_get(code, len_local);
    code.push(0x45); // i32.eqz
    code.extend_from_slice(&[0x0D, 1]); // br_if $done

    emit_local_get(code, L_SCRATCH);
    emit_local_get(code, ptr_local);
    emit_i32_store(code, 0);

    emit_local_get(code, L_SCRATCH);
    emit_local_get(code, len_local);
    emit_i32_store(code, 4);

    // fd_write(1, L_SCRATCH, 1, L_SCRATCH + 8)
    emit_i32_const(code, 1);
    emit_local_get(code, L_SCRATCH);
    emit_i32_const(code, 1);
    emit_local_get(code, L_SCRATCH);
    emit_i32_const(code, 8);
    code.push(0x6A);
    emit_call(code, FD_WRITE);
    code.extend_from_slice(&[0x0D, 1]); // br_if $done on error

    emit_local_get(code, L_SCRATCH);
    emit_i32_load(code, 8);
    emit_local_tee(code, L_TMP2);
    code.push(0x45);
    code.extend_from_slice(&[0x0D, 1]); // br_if $done if 0 written

    emit_local_get(code, ptr_local);
    emit_local_get(code, L_TMP2);
    code.push(0x6A);
    emit_local_set(code, ptr_local);

    emit_local_get(code, len_local);
    emit_local_get(code, L_TMP2);
    code.push(0x6B);
    emit_local_set(code, len_local);

    code.extend_from_slice(&[0x0C, 0]); // br $wr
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

    fn build_scalar_squid_module(export_name: &str, return_val: i64) -> Vec<u8> {
        let mut wasm = WASM_MAGIC.to_vec();
        // Type section: (i32) -> (i64)
        let mut ty = Vec::new();
        encode_u32_leb(&mut ty, 1);
        ty.extend_from_slice(&[0x60, 1, VAL_I32, 1, VAL_I64]);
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
        // Code section: i64.const return_val; end
        let mut body = vec![0]; // 0 locals
        emit_i64_const(&mut body, return_val);
        body.push(0x0B);
        let mut code = Vec::new();
        encode_u32_leb(&mut code, 1);
        encode_u32_leb(&mut code, body.len() as u32);
        code.extend_from_slice(&body);
        write_section(&mut wasm, SEC_CODE, &code);
        // Custom section: squid:abi v8, 1 func (Unit -> U64), 0 consts
        let mut abi = Vec::new();
        encode_name(&mut abi, "squid:abi");
        abi.push(8); // version 8
        abi.push(1); // 1 func
        encode_name(&mut abi, export_name);
        abi.push(0); // Unit
        abi.push(16); // U64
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
        assert!(exports.iter().any(|e| e.name == "_start" && e.kind == 0x00));
        assert!(exports.iter().any(|e| e.name == "memory" && e.kind == 0x02));
        assert!(exports.iter().any(|e| e.name == "solve" && e.kind == 0x00 && e.index == 2));
    }

    #[test]
    fn rejects_unknown_requested_export() {
        let raw = build_scalar_squid_module("solve", 42);
        let err = wrap_module_as_wasi(&raw, Some("missing")).err().expect("should fail");
        assert!(err.contains("missing"));
    }
}
