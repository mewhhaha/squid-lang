//! Opt-in, capability-scoped native host implementation of Squid's `SSYS1`
//! binary packet protocol (`std/sys_wire.sq`) over ABI-8 `#[U32] -> #[U32]`.
//!
//! By default [`SysHost::deny_all`] grants zero ambient authority: every
//! operation fails with [`ERR_PERMISSION_DENIED`] unless the embedding
//! explicitly attaches the corresponding capability (`with_stdio`,
//! `with_fs_root`, `with_real_clock`, `with_env`, `with_os_entropy`,
//! `with_tcp_allowlist`, `with_http_handler`).

use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::{self, Read, Write};
use std::net::TcpStream;
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::test_harness::AbiValue;
use crate::wasm_abi::GuestError;

pub const MAGIC: u32 = 0x5353_5953;
pub const VERSION: u32 = 1;

// Batch dispatch opcode
pub const OP_BATCH: u32 = 0x0001;
const MAX_BATCH_ITEMS: usize = 256;

// Stdio opcodes
pub const OP_STDIO_READ_STDIN: u32 = 0x0101;
pub const OP_STDIO_WRITE_STDOUT: u32 = 0x0102;
pub const OP_STDIO_WRITE_STDERR: u32 = 0x0103;
pub const OP_STDIO_FLUSH_STDOUT: u32 = 0x0104;

// Filesystem opcodes
pub const OP_FS_READ_FILE: u32 = 0x0201;
pub const OP_FS_WRITE_FILE: u32 = 0x0202;
pub const OP_FS_APPEND_FILE: u32 = 0x0203;
pub const OP_FS_EXISTS: u32 = 0x0204;
pub const OP_FS_IS_FILE: u32 = 0x0205;
pub const OP_FS_IS_DIR: u32 = 0x0206;
pub const OP_FS_LIST_DIR: u32 = 0x0207;
pub const OP_FS_MKDIR: u32 = 0x0208;
pub const OP_FS_REMOVE_FILE: u32 = 0x0209;
pub const OP_FS_REMOVE_DIR: u32 = 0x020a;
pub const OP_FS_METADATA: u32 = 0x020b;
pub const OP_FS_RENAME: u32 = 0x020c;

// Clock opcodes
pub const OP_CLOCK_NOW_UNIX_NANOS: u32 = 0x0301;
pub const OP_CLOCK_MONOTONIC_NANOS: u32 = 0x0302;
pub const OP_CLOCK_SLEEP_NANOS: u32 = 0x0303;

// Env opcodes
pub const OP_ENV_ARGS: u32 = 0x0401;
pub const OP_ENV_GET_VAR: u32 = 0x0402;
pub const OP_ENV_SET_VAR: u32 = 0x0403;
pub const OP_ENV_REMOVE_VAR: u32 = 0x0404;
pub const OP_ENV_VARS: u32 = 0x0405;
pub const OP_ENV_CURRENT_DIR: u32 = 0x0406;
pub const OP_ENV_SET_EXIT_CODE: u32 = 0x0407;

// Net opcodes
pub const OP_NET_TCP_CONNECT: u32 = 0x0501;
pub const OP_NET_TCP_READ: u32 = 0x0502;
pub const OP_NET_TCP_WRITE: u32 = 0x0503;
pub const OP_NET_TCP_CLOSE: u32 = 0x0504;
pub const OP_NET_HTTP_REQUEST: u32 = 0x0505;

// Entropy opcodes
pub const OP_ENTROPY_U64: u32 = 0x0601;
pub const OP_ENTROPY_BYTES: u32 = 0x0602;

// Crypto opcodes
pub const OP_CRYPTO_SHA256: u32 = 0x0701;
pub const OP_CRYPTO_HMAC_SHA256: u32 = 0x0702;
pub const OP_CRYPTO_BLAKE3: u32 = 0x0703;
pub const OP_CRYPTO_HKDF_SHA256: u32 = 0x0704;
pub const OP_CRYPTO_CT_EQ: u32 = 0x0705;
pub const OP_CRYPTO_RANDOM_BYTES: u32 = 0x0706;

// Status codes
pub const STATUS_OK: u32 = 0;
pub const ERR_NOT_FOUND: u32 = 1;
pub const ERR_ALREADY_EXISTS: u32 = 2;
pub const ERR_PERMISSION_DENIED: u32 = 3;
pub const ERR_INVALID_INPUT: u32 = 4;
pub const ERR_UNEXPECTED_EOF: u32 = 5;
pub const ERR_BROKEN_PIPE: u32 = 6;
pub const ERR_NOT_A_DIR: u32 = 7;
pub const ERR_IS_A_DIR: u32 = 8;
pub const ERR_INVALID_PATH: u32 = 9;
pub const ERR_CONNECTION_REFUSED: u32 = 10;
pub const ERR_TIMED_OUT: u32 = 11;
pub const ERR_ADDR_IN_USE: u32 = 12;
pub const ERR_INVALID_ADDR: u32 = 13;
pub const ERR_CLOSED: u32 = 14;
pub const ERR_DNS_FAILED: u32 = 15;
pub const ERR_UNSUPPORTED: u32 = 16;
pub const ERR_OTHER: u32 = 17;

/// Decoded inbound HTTP request from a guest.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostHttpRequest {
    pub method_code: u32,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

/// Outbound HTTP response returned to a guest.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostHttpResponse {
    pub status: u32,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

type HttpCallback =
    Arc<dyn Fn(HostHttpRequest) -> Result<HostHttpResponse, (u32, String)> + Send + Sync>;

struct StdioState {
    stdin: Vec<u8>,
    stdin_pos: usize,
    stdout: Vec<u8>,
    stderr: Vec<u8>,
}

struct EnvState {
    args: Vec<String>,
    vars: BTreeMap<String, String>,
    cwd: String,
    exit_code: i32,
}

struct NetState {
    allowed_hosts: Vec<String>,
    next_handle: u32,
    conns: BTreeMap<u32, Arc<Mutex<TcpStream>>>,
}

struct SysState {
    stdio: Option<StdioState>,
    fs_root: Option<PathBuf>,
    clock_start: Option<Instant>,
    env: Option<EnvState>,
    os_entropy: bool,
    crypto: bool,
    net: Option<NetState>,
    http_handler: Option<HttpCallback>,
}

/// Capability-scoped native `SSYS1` host dispatcher.
pub struct SysHost {
    state: Mutex<SysState>,
}

impl SysHost {
    /// Construct a locked-down host with zero capabilities enabled.
    pub fn deny_all() -> Self {
        Self {
            state: Mutex::new(SysState {
                stdio: None,
                fs_root: None,
                clock_start: None,
                env: None,
                os_entropy: false,
                crypto: false,
                net: None,
                http_handler: None,
            }),
        }
    }

    /// Enable captured in-memory stdio backed by `stdin_bytes`.
    pub fn with_stdio(self, stdin_bytes: Vec<u8>) -> Self {
        self.state.lock().unwrap().stdio = Some(StdioState {
            stdin: stdin_bytes,
            stdin_pos: 0,
            stdout: Vec::new(),
            stderr: Vec::new(),
        });
        self
    }

    /// Enable sandboxed filesystem access strictly confined beneath `root`.
    pub fn with_fs_root(self, root: PathBuf) -> Self {
        let canonical = fs::canonicalize(&root).unwrap_or(root);
        self.state.lock().unwrap().fs_root = Some(canonical);
        self
    }

    /// Enable real wall-clock (`SystemTime`), monotonic timer (`Instant`), and sleep.
    pub fn with_real_clock(self) -> Self {
        self.state.lock().unwrap().clock_start = Some(Instant::now());
        self
    }

    /// Enable explicit process environment capability with controlled `args`, `vars`, and `cwd`.
    pub fn with_env(
        self,
        args: Vec<String>,
        vars: BTreeMap<String, String>,
        cwd: String,
    ) -> Self {
        self.state.lock().unwrap().env = Some(EnvState {
            args,
            vars,
            cwd,
            exit_code: 0,
        });
        self
    }

    /// Enable OS cryptographic entropy capability (`/dev/urandom` on Unix).
    pub fn with_os_entropy(self) -> Self {
        self.state.lock().unwrap().os_entropy = true;
        self
    }

    /// Enable host-delegated cryptographic capability (SHA-256, HMAC-SHA256,
    /// BLAKE3, HKDF-SHA256, black-box constant-time equality, and OS CSPRNG).
    pub fn with_crypto(self) -> Self {
        self.state.lock().unwrap().crypto = true;
        self
    }

    /// Enable outbound TCP connections strictly to hosts listed in `allowed_hosts`.
    pub fn with_tcp_allowlist(self, allowed_hosts: Vec<String>) -> Self {
        self.state.lock().unwrap().net = Some(NetState {
            allowed_hosts,
            next_handle: 1,
            conns: BTreeMap::new(),
        });
        self
    }

    /// Enable HTTP requests answered by `handler`.
    pub fn with_http_handler(
        self,
        handler: impl Fn(HostHttpRequest) -> Result<HostHttpResponse, (u32, String)>
        + Send
        + Sync
        + 'static,
    ) -> Self {
        self.state.lock().unwrap().http_handler = Some(Arc::new(handler));
        self
    }

    /// Inspect captured stdout bytes (empty if stdio capability was not enabled).
    pub fn stdout_bytes(&self) -> Vec<u8> {
        self.state
            .lock()
            .unwrap()
            .stdio
            .as_ref()
            .map(|s| s.stdout.clone())
            .unwrap_or_default()
    }

    /// Inspect captured stderr bytes (empty if stdio capability was not enabled).
    pub fn stderr_bytes(&self) -> Vec<u8> {
        self.state
            .lock()
            .unwrap()
            .stdio
            .as_ref()
            .map(|s| s.stderr.clone())
            .unwrap_or_default()
    }

    /// Inspect the exit code set by the guest via `Env.set_exit_code`.
    pub fn exit_code(&self) -> i32 {
        self.state
            .lock()
            .unwrap()
            .env
            .as_ref()
            .map(|e| e.exit_code)
            .unwrap_or(0)
    }

    /// Inspect the final environment variable map.
    pub fn env_vars(&self) -> BTreeMap<String, String> {
        self.state
            .lock()
            .unwrap()
            .env
            .as_ref()
            .map(|e| e.vars.clone())
            .unwrap_or_default()
    }

    /// Build a callback closure compatible with [`crate::test_harness::GuestInstance::call_with_callback`].
    pub fn callback(
        self: &Arc<Self>,
    ) -> impl Fn(AbiValue) -> Result<AbiValue, GuestError> + Send + Sync + 'static {
        let host = Arc::clone(self);
        move |value: AbiValue| {
            let AbiValue::Array(items) = value else {
                return Err(GuestError::Runtime(
                    "SSYS1 host expected Array U32 packet".into(),
                ));
            };
            let mut words = Vec::with_capacity(items.len());
            for item in items {
                let AbiValue::U32(w) = item else {
                    return Err(GuestError::Runtime("SSYS1 packet word must be U32".into()));
                };
                words.push(w);
            }
            let reply = host.handle_packet(&words);
            Ok(AbiValue::Array(
                reply.into_iter().map(AbiValue::U32).collect(),
            ))
        }
    }

    /// Dispatch one `SSYS1` request packet `[magic, version, op, byte_len, words...]`.
    pub fn handle_packet(&self, req: &[u32]) -> Vec<u32> {
        if req.len() < 4 || req[0] != MAGIC || req[1] != VERSION {
            return pack_error(ERR_INVALID_INPUT, "invalid SSYS1 header");
        }
        let op = req[2];
        let byte_len = req[3] as usize;
        let Some(payload) = unpack_bytes(&req[4..], byte_len) else {
            return pack_error(ERR_INVALID_INPUT, "truncated SSYS1 payload");
        };
        match self.dispatch(op, &payload) {
            Ok(body) => pack_ok(&body),
            Err((code, msg)) => pack_error(code, &msg),
        }
    }

    fn dispatch(&self, op: u32, payload: &[u8]) -> Result<Vec<u8>, (u32, String)> {
        if op == OP_BATCH {
            let mut r = WireReader::new(payload);
            let count = r.read_u32()? as usize;
            if count > MAX_BATCH_ITEMS {
                return Err((
                    ERR_INVALID_INPUT,
                    format!("SSYS1 batch count {count} exceeds limit {MAX_BATCH_ITEMS}"),
                ));
            }
            let mut items: Vec<(u32, Vec<u8>)> = Vec::with_capacity(count);
            for _ in 0..count {
                let sub_op = r.read_u32()?;
                if sub_op == OP_BATCH {
                    return Err((ERR_INVALID_INPUT, "nested SSYS1 OP_BATCH is not allowed".into()));
                }
                let sub_payload = r.read_bytes()?.to_vec();
                items.push((sub_op, sub_payload));
            }
            let results: Vec<Result<Vec<u8>, (u32, String)>> = if count <= 1 {
                items
                    .iter()
                    .map(|(sub_op, sub_payload)| self.dispatch(*sub_op, sub_payload))
                    .collect()
            } else {
                std::thread::scope(|scope| {
                    let handles: Vec<_> = items
                        .iter()
                        .map(|(sub_op, sub_payload)| {
                            let sub_op = *sub_op;
                            scope.spawn(move || self.dispatch(sub_op, sub_payload))
                        })
                        .collect();
                    handles
                        .into_iter()
                        .map(|h| {
                            h.join()
                                .unwrap_or_else(|_| Err((ERR_OTHER, "batch worker panicked".into())))
                        })
                        .collect()
                })
            };
            let mut out = Vec::new();
            put_u32(&mut out, results.len() as u32);
            for res in results {
                match res {
                    Ok(body) => {
                        put_u32(&mut out, STATUS_OK);
                        put_bytes(&mut out, &body);
                    }
                    Err((code, msg)) => {
                        put_u32(&mut out, code);
                        put_bytes(&mut out, msg.as_bytes());
                    }
                }
            }
            return Ok(out);
        }
        let mut st = self.state.lock().unwrap();
        let mut r = WireReader::new(payload);
        match op {
            // --- Stdio ---
            OP_STDIO_READ_STDIN => {
                let Some(stdio) = st.stdio.as_mut() else {
                    return Err((ERR_PERMISSION_DENIED, "stdio capability not granted".into()));
                };
                let max_n = r.read_u32()? as usize;
                let avail = stdio.stdin.len().saturating_sub(stdio.stdin_pos);
                let take = avail.min(max_n);
                let slice = &stdio.stdin[stdio.stdin_pos..stdio.stdin_pos + take];
                stdio.stdin_pos += take;
                let mut out = Vec::new();
                put_bytes(&mut out, slice);
                Ok(out)
            }
            OP_STDIO_WRITE_STDOUT => {
                let Some(stdio) = st.stdio.as_mut() else {
                    return Err((ERR_PERMISSION_DENIED, "stdio capability not granted".into()));
                };
                let data = r.read_bytes()?;
                stdio.stdout.extend_from_slice(data);
                let mut out = Vec::new();
                put_u32(&mut out, data.len() as u32);
                Ok(out)
            }
            OP_STDIO_WRITE_STDERR => {
                let Some(stdio) = st.stdio.as_mut() else {
                    return Err((ERR_PERMISSION_DENIED, "stdio capability not granted".into()));
                };
                let data = r.read_bytes()?;
                stdio.stderr.extend_from_slice(data);
                let mut out = Vec::new();
                put_u32(&mut out, data.len() as u32);
                Ok(out)
            }
            OP_STDIO_FLUSH_STDOUT => {
                if st.stdio.is_none() {
                    return Err((ERR_PERMISSION_DENIED, "stdio capability not granted".into()));
                }
                Ok(Vec::new())
            }

            // --- Fs (strictly confined to fs_root) ---
            OP_FS_READ_FILE => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let full = resolve_sandboxed(&root, &rel)?;
                if full.is_dir() {
                    return Err((ERR_IS_A_DIR, "path is a directory".into()));
                }
                let data = fs::read(&full).map_err(map_io_err)?;
                let mut out = Vec::new();
                put_bytes(&mut out, &data);
                Ok(out)
            }
            OP_FS_WRITE_FILE => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let data = r.read_bytes()?;
                let full = resolve_sandboxed(&root, &rel)?;
                if full.is_dir() {
                    return Err((ERR_IS_A_DIR, "path is a directory".into()));
                }
                fs::write(&full, data).map_err(map_io_err)?;
                Ok(Vec::new())
            }
            OP_FS_APPEND_FILE => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let data = r.read_bytes()?;
                let full = resolve_sandboxed(&root, &rel)?;
                if full.is_dir() {
                    return Err((ERR_IS_A_DIR, "path is a directory".into()));
                }
                let mut f = OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(&full)
                    .map_err(map_io_err)?;
                f.write_all(data).map_err(map_io_err)?;
                Ok(Vec::new())
            }
            OP_FS_EXISTS => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let exists = resolve_sandboxed(&root, &rel)
                    .map(|p| p.exists())
                    .unwrap_or(false);
                let mut out = Vec::new();
                put_u32(&mut out, u32::from(exists));
                Ok(out)
            }
            OP_FS_IS_FILE => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let is_f = resolve_sandboxed(&root, &rel)
                    .map(|p| p.is_file())
                    .unwrap_or(false);
                let mut out = Vec::new();
                put_u32(&mut out, u32::from(is_f));
                Ok(out)
            }
            OP_FS_IS_DIR => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let is_d = resolve_sandboxed(&root, &rel)
                    .map(|p| p.is_dir())
                    .unwrap_or(false);
                let mut out = Vec::new();
                put_u32(&mut out, u32::from(is_d));
                Ok(out)
            }
            OP_FS_LIST_DIR => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let full = resolve_sandboxed(&root, &rel)?;
                if full.is_file() {
                    return Err((ERR_NOT_A_DIR, "not a directory".into()));
                }
                let rd = fs::read_dir(&full).map_err(map_io_err)?;
                let mut entries: Vec<(String, String, u32)> = Vec::new();
                for entry in rd {
                    let entry = entry.map_err(map_io_err)?;
                    let name = entry.file_name().to_string_lossy().into_owned();
                    let kind = if entry.file_type().map_err(map_io_err)?.is_dir() {
                        1u32
                    } else {
                        0u32
                    };
                    let rel_prefix = rel.trim_end_matches('/');
                    let epath = if rel_prefix.is_empty() {
                        format!("/{name}")
                    } else {
                        format!("{rel_prefix}/{name}")
                    };
                    entries.push((name, epath, kind));
                }
                entries.sort_by(|a, b| a.0.cmp(&b.0));
                let mut out = Vec::new();
                put_u32(&mut out, entries.len() as u32);
                for (name, epath, kind) in entries {
                    put_string(&mut out, &name);
                    put_string(&mut out, &epath);
                    put_u32(&mut out, kind);
                }
                Ok(out)
            }
            OP_FS_MKDIR => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let full = resolve_sandboxed(&root, &rel)?;
                fs::create_dir(&full).map_err(map_io_err)?;
                Ok(Vec::new())
            }
            OP_FS_REMOVE_FILE => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let full = resolve_sandboxed(&root, &rel)?;
                if full.is_dir() {
                    return Err((ERR_IS_A_DIR, "path is a directory".into()));
                }
                fs::remove_file(&full).map_err(map_io_err)?;
                Ok(Vec::new())
            }
            OP_FS_REMOVE_DIR => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let full = resolve_sandboxed(&root, &rel)?;
                if full == root {
                    return Err((ERR_INVALID_PATH, "cannot remove sandbox root".into()));
                }
                if full.is_file() {
                    return Err((ERR_NOT_A_DIR, "not a directory".into()));
                }
                fs::remove_dir(&full).map_err(map_io_err)?;
                Ok(Vec::new())
            }
            OP_FS_METADATA => {
                let root = require_fs_root(&st)?;
                drop(st);
                let rel = r.read_string()?;
                let full = resolve_sandboxed(&root, &rel)?;
                let meta = fs::metadata(&full).map_err(map_io_err)?;
                let kind = if meta.is_dir() { 1u32 } else { 0u32 };
                let size = meta.len();
                let mtime = meta
                    .modified()
                    .ok()
                    .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                    .map(|d| d.as_secs() as i64)
                    .unwrap_or(0);
                let mut out = Vec::new();
                put_u32(&mut out, kind);
                put_u64(&mut out, size);
                put_i64(&mut out, mtime);
                Ok(out)
            }
            OP_FS_RENAME => {
                let root = require_fs_root(&st)?;
                drop(st);
                let src = r.read_string()?;
                let dst = r.read_string()?;
                let full_src = resolve_sandboxed(&root, &src)?;
                let full_dst = resolve_sandboxed(&root, &dst)?;
                fs::rename(&full_src, &full_dst).map_err(map_io_err)?;
                Ok(Vec::new())
            }

            // --- Clock ---
            OP_CLOCK_NOW_UNIX_NANOS => {
                if st.clock_start.is_none() {
                    return Err((ERR_PERMISSION_DENIED, "clock capability not granted".into()));
                }
                let nanos = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map(|d| d.as_nanos() as i64)
                    .unwrap_or(0);
                let mut out = Vec::new();
                put_i64(&mut out, nanos);
                Ok(out)
            }
            OP_CLOCK_MONOTONIC_NANOS => {
                let Some(start) = st.clock_start else {
                    return Err((ERR_PERMISSION_DENIED, "clock capability not granted".into()));
                };
                let nanos = start.elapsed().as_nanos() as u64;
                let mut out = Vec::new();
                put_u64(&mut out, nanos);
                Ok(out)
            }
            OP_CLOCK_SLEEP_NANOS => {
                if st.clock_start.is_none() {
                    return Err((ERR_PERMISSION_DENIED, "clock capability not granted".into()));
                }
                let ns = r.read_u64()?;
                drop(st);
                std::thread::sleep(Duration::from_nanos(ns));
                Ok(Vec::new())
            }

            // --- Env ---
            OP_ENV_ARGS => {
                let Some(env) = st.env.as_ref() else {
                    return Err((ERR_PERMISSION_DENIED, "env capability not granted".into()));
                };
                let mut out = Vec::new();
                put_u32(&mut out, env.args.len() as u32);
                for a in &env.args {
                    put_string(&mut out, a);
                }
                Ok(out)
            }
            OP_ENV_GET_VAR => {
                let Some(env) = st.env.as_ref() else {
                    return Err((ERR_PERMISSION_DENIED, "env capability not granted".into()));
                };
                let key = r.read_string()?;
                let mut out = Vec::new();
                if let Some(val) = env.vars.get(&key) {
                    put_u32(&mut out, 1);
                    put_string(&mut out, val);
                } else {
                    put_u32(&mut out, 0);
                }
                Ok(out)
            }
            OP_ENV_SET_VAR => {
                let Some(env) = st.env.as_mut() else {
                    return Err((ERR_PERMISSION_DENIED, "env capability not granted".into()));
                };
                let key = r.read_string()?;
                let val = r.read_string()?;
                env.vars.insert(key, val);
                Ok(Vec::new())
            }
            OP_ENV_REMOVE_VAR => {
                let Some(env) = st.env.as_mut() else {
                    return Err((ERR_PERMISSION_DENIED, "env capability not granted".into()));
                };
                let key = r.read_string()?;
                env.vars.remove(&key);
                Ok(Vec::new())
            }
            OP_ENV_VARS => {
                let Some(env) = st.env.as_ref() else {
                    return Err((ERR_PERMISSION_DENIED, "env capability not granted".into()));
                };
                let mut out = Vec::new();
                put_u32(&mut out, env.vars.len() as u32);
                for (k, v) in &env.vars {
                    put_string(&mut out, k);
                    put_string(&mut out, v);
                }
                Ok(out)
            }
            OP_ENV_CURRENT_DIR => {
                let Some(env) = st.env.as_ref() else {
                    return Err((ERR_PERMISSION_DENIED, "env capability not granted".into()));
                };
                let mut out = Vec::new();
                put_string(&mut out, &env.cwd);
                Ok(out)
            }
            OP_ENV_SET_EXIT_CODE => {
                let Some(env) = st.env.as_mut() else {
                    return Err((ERR_PERMISSION_DENIED, "env capability not granted".into()));
                };
                env.exit_code = r.read_i32()?;
                Ok(Vec::new())
            }

            // --- Net ---
            OP_NET_TCP_CONNECT => {
                let Some(net) = st.net.as_ref() else {
                    return Err((ERR_PERMISSION_DENIED, "net capability not granted".into()));
                };
                let host = r.read_string()?;
                let port = r.read_u32()?;
                if !net.allowed_hosts.iter().any(|h| h == &host) {
                    return Err((
                        ERR_CONNECTION_REFUSED,
                        format!("host `{host}` not in TCP allowlist"),
                    ));
                }
                drop(st);
                let addr = format!("{host}:{port}");
                let stream = TcpStream::connect(&addr).map_err(map_net_err)?;
                let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
                let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));
                let mut st = self.state.lock().unwrap();
                let Some(net) = st.net.as_mut() else {
                    return Err((ERR_PERMISSION_DENIED, "net capability not granted".into()));
                };
                let hid = net.next_handle;
                net.next_handle = net.next_handle.wrapping_add(1).max(1);
                net.conns.insert(hid, Arc::new(Mutex::new(stream)));
                let mut out = Vec::new();
                put_u32(&mut out, hid);
                Ok(out)
            }
            OP_NET_TCP_READ => {
                let Some(net) = st.net.as_ref() else {
                    return Err((ERR_PERMISSION_DENIED, "net capability not granted".into()));
                };
                let hid = r.read_u32()?;
                let max_bytes = (r.read_u32()? as usize).min(1024 * 1024);
                let Some(stream) = net.conns.get(&hid).cloned() else {
                    return Err((ERR_CLOSED, "unknown or closed TCP handle".into()));
                };
                drop(st);
                let mut buf = vec![0u8; max_bytes];
                let n = stream.lock().unwrap().read(&mut buf).map_err(map_net_err)?;
                buf.truncate(n);
                let mut out = Vec::new();
                put_bytes(&mut out, &buf);
                Ok(out)
            }
            OP_NET_TCP_WRITE => {
                let Some(net) = st.net.as_ref() else {
                    return Err((ERR_PERMISSION_DENIED, "net capability not granted".into()));
                };
                let hid = r.read_u32()?;
                let data = r.read_bytes()?.to_vec();
                let Some(stream) = net.conns.get(&hid).cloned() else {
                    return Err((ERR_CLOSED, "unknown or closed TCP handle".into()));
                };
                drop(st);
                let n = stream.lock().unwrap().write(&data).map_err(map_net_err)?;
                let mut out = Vec::new();
                put_u32(&mut out, n as u32);
                Ok(out)
            }
            OP_NET_TCP_CLOSE => {
                let Some(net) = st.net.as_mut() else {
                    return Err((ERR_PERMISSION_DENIED, "net capability not granted".into()));
                };
                let hid = r.read_u32()?;
                if net.conns.remove(&hid).is_none() {
                    return Err((ERR_CLOSED, "unknown or closed TCP handle".into()));
                }
                Ok(Vec::new())
            }
            OP_NET_HTTP_REQUEST => {
                let Some(handler) = st.http_handler.clone() else {
                    return Err((ERR_PERMISSION_DENIED, "http capability not granted".into()));
                };
                let method_code = r.read_u32()?;
                let url = r.read_string()?;
                let hcount = r.read_u32()? as usize;
                let mut headers = Vec::with_capacity(hcount);
                for _ in 0..hcount {
                    let k = r.read_string()?;
                    let v = r.read_string()?;
                    headers.push((k, v));
                }
                let body = r.read_bytes()?.to_vec();
                drop(st);
                let resp = handler(HostHttpRequest {
                    method_code,
                    url,
                    headers,
                    body,
                })?;
                let mut out = Vec::new();
                put_u32(&mut out, resp.status);
                put_u32(&mut out, resp.headers.len() as u32);
                for (k, v) in &resp.headers {
                    put_string(&mut out, k);
                    put_string(&mut out, v);
                }
                put_bytes(&mut out, &resp.body);
                Ok(out)
            }

            // --- Entropy ---
            OP_ENTROPY_U64 => {
                if !st.os_entropy {
                    return Err((
                        ERR_PERMISSION_DENIED,
                        "entropy capability not granted".into(),
                    ));
                }
                drop(st);
                let mut buf = [0u8; 8];
                fill_os_random(&mut buf)?;
                let mut out = Vec::new();
                put_u64(&mut out, u64::from_le_bytes(buf));
                Ok(out)
            }
            OP_ENTROPY_BYTES => {
                if !st.os_entropy {
                    return Err((
                        ERR_PERMISSION_DENIED,
                        "entropy capability not granted".into(),
                    ));
                }
                drop(st);
                let count = (r.read_u32()? as usize).min(1024 * 1024);
                let mut buf = vec![0u8; count];
                fill_os_random(&mut buf)?;
                let mut out = Vec::new();
                put_bytes(&mut out, &buf);
                Ok(out)
            }

            // --- Crypto ---
            OP_CRYPTO_SHA256 => {
                if !st.crypto {
                    return Err((ERR_PERMISSION_DENIED, "crypto capability not granted".into()));
                }
                drop(st);
                let input = r.read_bytes()?;
                let digest = host_sha256(input);
                let mut out = Vec::new();
                put_bytes(&mut out, &digest);
                Ok(out)
            }
            OP_CRYPTO_HMAC_SHA256 => {
                if !st.crypto {
                    return Err((ERR_PERMISSION_DENIED, "crypto capability not granted".into()));
                }
                drop(st);
                let key = r.read_bytes()?;
                let msg = r.read_bytes()?;
                let tag = host_hmac_sha256(key, msg);
                let mut out = Vec::new();
                put_bytes(&mut out, &tag);
                Ok(out)
            }
            OP_CRYPTO_BLAKE3 => {
                if !st.crypto {
                    return Err((ERR_PERMISSION_DENIED, "crypto capability not granted".into()));
                }
                drop(st);
                let input = r.read_bytes()?;
                let digest = host_blake3(input);
                let mut out = Vec::new();
                put_bytes(&mut out, &digest);
                Ok(out)
            }
            OP_CRYPTO_HKDF_SHA256 => {
                if !st.crypto {
                    return Err((ERR_PERMISSION_DENIED, "crypto capability not granted".into()));
                }
                drop(st);
                let salt = r.read_bytes()?;
                let ikm = r.read_bytes()?;
                let info = r.read_bytes()?;
                let len = r.read_u32()? as usize;
                let Some(okm) = host_hkdf_sha256(salt, ikm, info, len) else {
                    return Err((ERR_INVALID_INPUT, "hkdf output length exceeds 8160".into()));
                };
                let mut out = Vec::new();
                put_bytes(&mut out, &okm);
                Ok(out)
            }
            OP_CRYPTO_CT_EQ => {
                if !st.crypto {
                    return Err((ERR_PERMISSION_DENIED, "crypto capability not granted".into()));
                }
                drop(st);
                let a = r.read_bytes()?;
                let b = r.read_bytes()?;
                let eq = host_ct_eq(a, b);
                let mut out = Vec::new();
                put_u32(&mut out, u32::from(eq));
                Ok(out)
            }
            OP_CRYPTO_RANDOM_BYTES => {
                if !st.crypto {
                    return Err((ERR_PERMISSION_DENIED, "crypto capability not granted".into()));
                }
                drop(st);
                let count = (r.read_u32()? as usize).min(1024 * 1024);
                let mut buf = vec![0u8; count];
                fill_os_random(&mut buf)?;
                let mut out = Vec::new();
                put_bytes(&mut out, &buf);
                zeroize_bytes(&mut buf);
                Ok(out)
            }

            _ => Err((ERR_UNSUPPORTED, format!("unknown SSYS1 opcode 0x{op:04x}"))),
        }
    }
}

fn require_fs_root(st: &SysState) -> Result<PathBuf, (u32, String)> {
    st.fs_root
        .clone()
        .ok_or_else(|| (ERR_PERMISSION_DENIED, "fs capability not granted".into()))
}

/// Resolve a guest path strictly inside `root`, rejecting any `..` traversal
/// escaping the sandbox or symlink pointing outside `root`.
fn resolve_sandboxed(root: &Path, guest_path: &str) -> Result<PathBuf, (u32, String)> {
    if guest_path.is_empty() || guest_path.contains('\0') {
        return Err((ERR_INVALID_PATH, "invalid empty or NUL path".into()));
    }
    let mut parts: Vec<String> = Vec::new();
    for comp in Path::new(guest_path).components() {
        match comp {
            Component::RootDir | Component::CurDir => {}
            Component::Prefix(_) => {
                return Err((ERR_PERMISSION_DENIED, "path prefix denied".into()));
            }
            Component::ParentDir => {
                if parts.pop().is_none() {
                    return Err((ERR_PERMISSION_DENIED, "path escapes sandbox root".into()));
                }
            }
            Component::Normal(seg) => {
                parts.push(seg.to_string_lossy().into_owned());
            }
        }
    }
    let mut resolved = root.to_path_buf();
    for part in parts {
        resolved.push(part);
    }
    // Check existing ancestor canonicalization to block symlink escape.
    let mut check = resolved.as_path();
    while !check.exists() {
        let Some(parent) = check.parent() else {
            break;
        };
        check = parent;
    }
    if check.exists() {
        let canon = fs::canonicalize(check).map_err(map_io_err)?;
        if !canon.starts_with(root) {
            return Err((ERR_PERMISSION_DENIED, "symlink escapes sandbox root".into()));
        }
    }
    Ok(resolved)
}

fn fill_os_random(dst: &mut [u8]) -> Result<(), (u32, String)> {
    if dst.is_empty() {
        return Ok(());
    }
    #[cfg(unix)]
    {
        let mut f = fs::File::open("/dev/urandom").map_err(map_io_err)?;
        f.read_exact(dst).map_err(map_io_err)?;
        Ok(())
    }
    #[cfg(not(unix))]
    {
        use std::collections::hash_map::RandomState;
        use std::hash::{BuildHasher, Hasher};
        let mut i = 0;
        while i < dst.len() {
            let mut h = RandomState::new().build_hasher();
            h.write_usize(i);
            let bytes = h.finish().to_le_bytes();
            let take = (dst.len() - i).min(8);
            dst[i..i + take].copy_from_slice(&bytes[..take]);
            i += take;
        }
        Ok(())
    }
}

fn map_io_err(e: io::Error) -> (u32, String) {
    let code = match e.kind() {
        io::ErrorKind::NotFound => ERR_NOT_FOUND,
        io::ErrorKind::AlreadyExists => ERR_ALREADY_EXISTS,
        io::ErrorKind::PermissionDenied => ERR_PERMISSION_DENIED,
        io::ErrorKind::InvalidInput => ERR_INVALID_INPUT,
        io::ErrorKind::UnexpectedEof => ERR_UNEXPECTED_EOF,
        io::ErrorKind::BrokenPipe => ERR_BROKEN_PIPE,
        io::ErrorKind::NotADirectory => ERR_NOT_A_DIR,
        io::ErrorKind::IsADirectory => ERR_IS_A_DIR,
        _ => ERR_OTHER,
    };
    (code, e.to_string())
}

fn map_net_err(e: io::Error) -> (u32, String) {
    let code = match e.kind() {
        io::ErrorKind::ConnectionRefused => ERR_CONNECTION_REFUSED,
        io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock => ERR_TIMED_OUT,
        io::ErrorKind::AddrInUse => ERR_ADDR_IN_USE,
        io::ErrorKind::InvalidInput | io::ErrorKind::AddrNotAvailable => ERR_INVALID_ADDR,
        io::ErrorKind::BrokenPipe
        | io::ErrorKind::ConnectionReset
        | io::ErrorKind::ConnectionAborted
        | io::ErrorKind::NotConnected => ERR_CLOSED,
        _ => ERR_OTHER,
    };
    (code, e.to_string())
}

fn pack_ok(payload: &[u8]) -> Vec<u32> {
    pack_response(STATUS_OK, payload)
}

fn pack_error(status: u32, msg: &str) -> Vec<u32> {
    pack_response(status, msg.as_bytes())
}

fn pack_response(status: u32, payload: &[u8]) -> Vec<u32> {
    let word_count = payload.len().div_ceil(4);
    let mut out = Vec::with_capacity(3 + word_count);
    out.push(MAGIC);
    out.push(status);
    out.push(payload.len() as u32);
    for chunk in payload.chunks(4) {
        let mut b = [0u8; 4];
        b[..chunk.len()].copy_from_slice(chunk);
        out.push(u32::from_le_bytes(b));
    }
    out
}

fn unpack_bytes(words: &[u32], byte_len: usize) -> Option<Vec<u8>> {
    let needed = byte_len.div_ceil(4);
    if words.len() < needed {
        return None;
    }
    let mut out = Vec::with_capacity(byte_len);
    for (idx, &w) in words.iter().take(needed).enumerate() {
        let bytes = w.to_le_bytes();
        let rem = byte_len - idx * 4;
        out.extend_from_slice(&bytes[..rem.min(4)]);
    }
    Some(out)
}

fn put_u32(dst: &mut Vec<u8>, v: u32) {
    dst.extend_from_slice(&v.to_le_bytes());
}
fn put_u64(dst: &mut Vec<u8>, v: u64) {
    dst.extend_from_slice(&v.to_le_bytes());
}
fn put_i64(dst: &mut Vec<u8>, v: i64) {
    dst.extend_from_slice(&v.to_le_bytes());
}
fn put_bytes(dst: &mut Vec<u8>, bytes: &[u8]) {
    put_u32(dst, bytes.len() as u32);
    dst.extend_from_slice(bytes);
}
fn put_string(dst: &mut Vec<u8>, s: &str) {
    put_bytes(dst, s.as_bytes());
}

struct WireReader<'a> {
    buf: &'a [u8],
    pos: usize,
}

impl<'a> WireReader<'a> {
    fn new(buf: &'a [u8]) -> Self {
        Self { buf, pos: 0 }
    }
    fn read_u32(&mut self) -> Result<u32, (u32, String)> {
        if self.buf.len().saturating_sub(self.pos) < 4 {
            return Err((ERR_INVALID_INPUT, "truncated u32".into()));
        }
        let v = u32::from_le_bytes(self.buf[self.pos..self.pos + 4].try_into().unwrap());
        self.pos += 4;
        Ok(v)
    }
    fn read_i32(&mut self) -> Result<i32, (u32, String)> {
        Ok(self.read_u32()? as i32)
    }
    fn read_u64(&mut self) -> Result<u64, (u32, String)> {
        if self.buf.len().saturating_sub(self.pos) < 8 {
            return Err((ERR_INVALID_INPUT, "truncated u64".into()));
        }
        let v = u64::from_le_bytes(self.buf[self.pos..self.pos + 8].try_into().unwrap());
        self.pos += 8;
        Ok(v)
    }
    fn read_bytes(&mut self) -> Result<&'a [u8], (u32, String)> {
        let len = self.read_u32()? as usize;
        if self.buf.len().saturating_sub(self.pos) < len {
            return Err((ERR_INVALID_INPUT, "truncated byte slice".into()));
        }
        let slice = &self.buf[self.pos..self.pos + len];
        self.pos += len;
        Ok(slice)
    }
    fn read_string(&mut self) -> Result<String, (u32, String)> {
        let raw = self.read_bytes()?;
        String::from_utf8(raw.to_vec())
            .map_err(|_| (ERR_INVALID_INPUT, "invalid UTF-8 string".into()))
    }
}

// ---------------------------------------------------------------------------
// Native host cryptographic primitives (#![forbid(unsafe_code)], zero deps)
// ---------------------------------------------------------------------------

fn zeroize_bytes(buf: &mut [u8]) {
    for b in buf.iter_mut() {
        *b = std::hint::black_box(0u8);
    }
    std::sync::atomic::compiler_fence(std::sync::atomic::Ordering::SeqCst);
    std::hint::black_box(buf);
}

fn zeroize_u32s(buf: &mut [u32]) {
    for w in buf.iter_mut() {
        *w = std::hint::black_box(0u32);
    }
    std::sync::atomic::compiler_fence(std::sync::atomic::Ordering::SeqCst);
    std::hint::black_box(buf);
}

fn host_ct_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff: u8 = 0;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff = std::hint::black_box(diff | (std::hint::black_box(x) ^ std::hint::black_box(y)));
    }
    std::hint::black_box(diff) == 0
}

const SHA256_K: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

fn sha256_compress(h: &mut [u32; 8], block: &[u8]) {
    let mut w = [0u32; 64];
    for i in 0..16 {
        let o = i * 4;
        w[i] = u32::from_be_bytes([block[o], block[o + 1], block[o + 2], block[o + 3]]);
    }
    for i in 16..64 {
        let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
        let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16]
            .wrapping_add(s0)
            .wrapping_add(w[i - 7])
            .wrapping_add(s1);
    }
    let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = *h;
    for i in 0..64 {
        let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
        let ch = (e & f) ^ ((!e) & g);
        let t1 = hh
            .wrapping_add(s1)
            .wrapping_add(ch)
            .wrapping_add(SHA256_K[i])
            .wrapping_add(w[i]);
        let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
        let maj = (a & b) ^ (a & c) ^ (b & c);
        let t2 = s0.wrapping_add(maj);
        hh = g;
        g = f;
        f = e;
        e = d.wrapping_add(t1);
        d = c;
        c = b;
        b = a;
        a = t1.wrapping_add(t2);
    }
    zeroize_u32s(&mut w);
    h[0] = h[0].wrapping_add(a);
    h[1] = h[1].wrapping_add(b);
    h[2] = h[2].wrapping_add(c);
    h[3] = h[3].wrapping_add(d);
    h[4] = h[4].wrapping_add(e);
    h[5] = h[5].wrapping_add(f);
    h[6] = h[6].wrapping_add(g);
    h[7] = h[7].wrapping_add(hh);
}

fn host_sha256(input: &[u8]) -> [u8; 32] {
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
        0x5be0cd19,
    ];
    let full = input.len() / 64;
    for blk in 0..full {
        sha256_compress(&mut h, &input[blk * 64..(blk + 1) * 64]);
    }
    let rem = &input[full * 64..];
    let mut tail = [0u8; 128];
    tail[..rem.len()].copy_from_slice(rem);
    tail[rem.len()] = 0x80;
    let total_tail = if rem.len() < 56 { 64 } else { 128 };
    let bit_len = (input.len() as u64).wrapping_mul(8);
    tail[total_tail - 8..total_tail].copy_from_slice(&bit_len.to_be_bytes());
    sha256_compress(&mut h, &tail[..64]);
    if total_tail == 128 {
        sha256_compress(&mut h, &tail[64..128]);
    }
    zeroize_bytes(&mut tail);
    let mut out = [0u8; 32];
    for (i, &w) in h.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&w.to_be_bytes());
    }
    zeroize_u32s(&mut h);
    out
}

fn host_hmac_sha256(key: &[u8], msg: &[u8]) -> [u8; 32] {
    let mut k_block = [0u8; 64];
    if key.len() > 64 {
        let mut hashed = host_sha256(key);
        k_block[..32].copy_from_slice(&hashed);
        zeroize_bytes(&mut hashed);
    } else {
        k_block[..key.len()].copy_from_slice(key);
    }
    let mut inner = Vec::with_capacity(64 + msg.len());
    for &b in &k_block {
        inner.push(b ^ 0x36);
    }
    inner.extend_from_slice(msg);
    let mut inner_hash = host_sha256(&inner);
    zeroize_bytes(&mut inner);
    let mut outer = [0u8; 96];
    for i in 0..64 {
        outer[i] = k_block[i] ^ 0x5c;
    }
    zeroize_bytes(&mut k_block);
    outer[64..96].copy_from_slice(&inner_hash);
    zeroize_bytes(&mut inner_hash);
    let tag = host_sha256(&outer);
    zeroize_bytes(&mut outer);
    tag
}

fn host_hkdf_sha256(salt: &[u8], ikm: &[u8], info: &[u8], len: usize) -> Option<Vec<u8>> {
    if len > 255 * 32 {
        return None;
    }
    if len == 0 {
        return Some(Vec::new());
    }
    let mut prk = if salt.is_empty() {
        host_hmac_sha256(&[0u8; 32], ikm)
    } else {
        host_hmac_sha256(salt, ikm)
    };
    let n_blocks = len.div_ceil(32);
    let mut okm = Vec::with_capacity(len);
    let mut prev: Vec<u8> = Vec::new();
    for counter in 1..=n_blocks {
        let mut msg = Vec::with_capacity(prev.len() + info.len() + 1);
        msg.extend_from_slice(&prev);
        msg.extend_from_slice(info);
        msg.push(counter as u8);
        let t = host_hmac_sha256(&prk, &msg);
        zeroize_bytes(&mut msg);
        let take = (len - okm.len()).min(32);
        okm.extend_from_slice(&t[..take]);
        zeroize_bytes(&mut prev);
        prev = t.to_vec();
    }
    zeroize_bytes(&mut prev);
    zeroize_bytes(&mut prk);
    Some(okm)
}

const B3_IV: [u32; 8] = [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
];
const B3_PERM: [usize; 16] = [2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8];

fn b3_g(s: &mut [u32; 16], a: usize, b: usize, c: usize, d: usize, mx: u32, my: u32) {
    s[a] = s[a].wrapping_add(s[b]).wrapping_add(mx);
    s[d] = (s[d] ^ s[a]).rotate_right(16);
    s[c] = s[c].wrapping_add(s[d]);
    s[b] = (s[b] ^ s[c]).rotate_right(12);
    s[a] = s[a].wrapping_add(s[b]).wrapping_add(my);
    s[d] = (s[d] ^ s[a]).rotate_right(8);
    s[c] = s[c].wrapping_add(s[d]);
    s[b] = (s[b] ^ s[c]).rotate_right(7);
}

fn b3_compress(cv: &[u32; 8], m_in: &[u32; 16], counter: u64, block_len: u32, flags: u32) -> [u32; 8] {
    let mut s = [
        cv[0], cv[1], cv[2], cv[3], cv[4], cv[5], cv[6], cv[7], B3_IV[0], B3_IV[1], B3_IV[2],
        B3_IV[3], counter as u32, (counter >> 32) as u32, block_len, flags,
    ];
    let mut m = *m_in;
    for r in 0..7 {
        b3_g(&mut s, 0, 4, 8, 12, m[0], m[1]);
        b3_g(&mut s, 1, 5, 9, 13, m[2], m[3]);
        b3_g(&mut s, 2, 6, 10, 14, m[4], m[5]);
        b3_g(&mut s, 3, 7, 11, 15, m[6], m[7]);
        b3_g(&mut s, 0, 5, 10, 15, m[8], m[9]);
        b3_g(&mut s, 1, 6, 11, 12, m[10], m[11]);
        b3_g(&mut s, 2, 7, 8, 13, m[12], m[13]);
        b3_g(&mut s, 3, 4, 9, 14, m[14], m[15]);
        if r < 6 {
            let mut next = [0u32; 16];
            for i in 0..16 {
                next[i] = m[B3_PERM[i]];
            }
            m = next;
        }
    }
    zeroize_u32s(&mut m);
    let mut out = [0u32; 8];
    for i in 0..8 {
        out[i] = s[i] ^ s[i + 8];
    }
    zeroize_u32s(&mut s);
    out
}

fn b3_chunk_cv(chunk: &[u8], chunk_idx: u64, is_root: bool) -> [u32; 8] {
    let mut cv = B3_IV;
    if chunk.is_empty() {
        let flags = 1 | 2 | if is_root { 8 } else { 0 };
        return b3_compress(&cv, &[0u32; 16], chunk_idx, 0, flags);
    }
    let blocks = chunk.len().div_ceil(64);
    for b in 0..blocks {
        let start = b * 64;
        let slice = &chunk[start..(start + 64).min(chunk.len())];
        let mut buf = [0u8; 64];
        buf[..slice.len()].copy_from_slice(slice);
        let mut m = [0u32; 16];
        for i in 0..16 {
            m[i] = u32::from_le_bytes(buf[i * 4..i * 4 + 4].try_into().unwrap());
        }
        zeroize_bytes(&mut buf);
        let flags = (if b == 0 { 1 } else { 0 })
            | (if b + 1 == blocks { 2 } else { 0 })
            | (if is_root && b + 1 == blocks { 8 } else { 0 });
        cv = b3_compress(&cv, &m, chunk_idx, slice.len() as u32, flags);
        zeroize_u32s(&mut m);
    }
    cv
}

fn host_blake3(input: &[u8]) -> [u8; 32] {
    let mut root_cv = if input.len() <= 1024 {
        b3_chunk_cv(input, 0, true)
    } else {
        let mut stack: Vec<[u32; 8]> = Vec::new();
        let total_chunks = input.len().div_ceil(1024);
        let mut final_cv = [0u32; 8];
        for c in 0..total_chunks {
            let start = c * 1024;
            let chunk = &input[start..(start + 1024).min(input.len())];
            let mut cur = b3_chunk_cv(chunk, c as u64, false);
            if c + 1 < total_chunks {
                let mut total = c + 1;
                while (total & 1) == 0 && !stack.is_empty() {
                    let left = stack.pop().unwrap();
                    let mut m = [0u32; 16];
                    m[..8].copy_from_slice(&left);
                    m[8..16].copy_from_slice(&cur);
                    cur = b3_compress(&B3_IV, &m, 0, 64, 4);
                    zeroize_u32s(&mut m);
                    total >>= 1;
                }
                stack.push(cur);
            } else {
                while let Some(left) = stack.pop() {
                    let mut m = [0u32; 16];
                    m[..8].copy_from_slice(&left);
                    m[8..16].copy_from_slice(&cur);
                    let flags = 4 | if stack.is_empty() { 8 } else { 0 };
                    cur = b3_compress(&B3_IV, &m, 0, 64, flags);
                    zeroize_u32s(&mut m);
                }
                final_cv = cur;
            }
        }
        final_cv
    };
    let mut out = [0u8; 32];
    for (i, &w) in root_cv.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&w.to_le_bytes());
    }
    zeroize_u32s(&mut root_cv);
    out
}
