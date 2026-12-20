//! Goose wtime process protocol for validation, generators, run and test.
use super::*;
use std::io::{self, Read, Write};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::time::Duration;

pub struct Execution {
    path: PathBuf,
    profile: String,
    fuel: Option<u64>,
    mode: &'static str,
}

pub struct CliGuest<'a> {
    engine: &'a Execution,
    wasm: &'a [u8],
    abi: Option<AbiManifest>,
    traps: Vec<TrapMetadataEntry>,
    // Workers share a compilation across calls but never share guest state.
    idle: Mutex<Vec<GooseWorker>>,
}

fn host_path() -> Result<PathBuf, String> {
    let name = format!("squid-host-goose{}", std::env::consts::EXE_SUFFIX);
    let path = if let Some(path) = std::env::var_os("SQUID_GOOSE_HOST") {
        PathBuf::from(path)
    } else {
        let exe = std::env::current_exe().map_err(|e| e.to_string())?;
        let installed = exe.with_file_name(&name);
        if installed.is_file() {
            return Ok(installed);
        }
        // Only a checkout binary may use the development host. Never search the guest project.
        let root = crate::test_harness::repo_root();
        if !exe.starts_with(root.join("tools/squid-cli/target")) {
            return Err(format!(
                "Missing {}. Set SQUID_GOOSE_HOST",
                installed.display()
            ));
        }
        root.join("build").join(name)
    };
    if !path.is_file() {
        return Err(format!(
            "Goose host not found at {}. Run `just build-goose-host` or set SQUID_GOOSE_HOST",
            path.display()
        ));
    }
    Ok(path)
}

pub fn validate(wasm: &[u8]) -> Result<(), String> {
    Execution::new(None, None)?.validate(wasm)
}

pub fn inspect(wasm: &[u8]) -> Result<Option<AbiManifest>, String> {
    validate(wasm)?;
    parse_trap_metadata(wasm)?;
    has_invocation_finish(wasm)?;
    parse_abi_manifest(wasm)
}

impl Execution {
    pub fn new(profile: Option<&str>, fuel: Option<u64>) -> Result<Self, String> {
        let profile = profile.unwrap_or("all-phase3-core");
        if !matches!(
            profile,
            "mvp" | "stable-core" | "all-phase3-core" | "untrusted-worker"
        ) {
            return Err(format!("unknown wtime profile `{profile}`"));
        }
        Ok(Self {
            path: host_path()?,
            profile: profile.into(),
            fuel,
            mode: "squid-v2",
        })
    }

    pub fn validate(&self, wasm: &[u8]) -> Result<(), String> {
        let mut worker = GooseWorker::start(self, "check", wasm).map_err(|e| e.to_string())?;
        let (status, data) =
            read_reply(worker.0.stdout.as_mut().unwrap()).map_err(|e| e.to_string())?;
        if status != 0 {
            return Err(format!(
                "wtime validation/compile error: {}",
                String::from_utf8_lossy(&data)
            ));
        }
        Ok(())
    }

    pub fn generator() -> Result<Self, String> {
        Ok(Self {
            mode: "generator",
            ..Self::new(None, Some(50_000_000))?
        })
    }

    pub fn load<'a>(&'a self, wasm: &'a [u8]) -> Result<CliGuest<'a>, String> {
        has_invocation_finish(wasm)?;
        Ok(CliGuest {
            engine: self,
            wasm,
            abi: parse_abi_manifest(wasm)?,
            traps: parse_trap_metadata(wasm)?,
            idle: Mutex::new(Vec::new()),
        })
    }
}

impl CliGuest<'_> {
    pub fn abi(&self) -> Option<&AbiManifest> {
        self.abi.as_ref()
    }

    pub fn read_constant(&self, name: &str, ty: ScalarType) -> Result<GuestValue, GuestError> {
        self.invoke(
            name,
            &GuestValue::Unit,
            ResultType::Value(ValueType::Scalar(ty)),
            None,
        )
    }

    pub fn invoke(
        &self,
        name: &str,
        arg: &GuestValue,
        ResultType::Value(result): ResultType,
        deadline: Option<Duration>,
    ) -> Result<GuestValue, GuestError> {
        let payload = match scalar_bits(arg) {
            Some(bits) => bits.to_le_bytes().to_vec(),
            None => encode_guest_array_bytes(arg)?.1,
        };
        let idle = self.idle.lock().unwrap().pop();
        let mut worker = match idle {
            Some(worker) => worker,
            None => {
                GooseWorker::start(self.engine, self.engine.mode, self.wasm).map_err(runtime)?
            }
        };
        let (status, reply) = worker.call(name, &payload, deadline).map_err(runtime)?;
        match status {
            0 => (),
            1 => {
                return Err(runtime(format!(
                    "Goose host: {}",
                    String::from_utf8_lossy(&reply)
                )));
            }
            3 if reply.len() >= 8 => (),
            _ => return Err(runtime("invalid Goose host reply")),
        }
        // A guest trap is a complete reply. Host errors and timeouts above
        // discard the process, so a later case gets a clean connection.
        self.idle.lock().unwrap().push(worker);
        if status == 3 {
            let msg = String::from_utf8_lossy(&reply[8..]);
            let id = u32::from_le_bytes(reply[..4].try_into().unwrap());
            let trap = id
                .checked_sub(1)
                .and_then(|i| self.traps.get(i as usize))
                .cloned();
            let message = if let Some(t) = &trap {
                format!("{} ({msg})", t.formatted())
            } else if reply[4..8] != [0; 4] {
                format!("arena out of memory ({msg})")
            } else {
                msg.into_owned()
            };
            return Err(GuestError::Trap { message, trap });
        }
        match result {
            ValueType::Scalar(ty) => {
                let bits = u64::from_le_bytes(
                    reply
                        .try_into()
                        .map_err(|_| runtime("invalid Goose scalar result"))?,
                );
                Ok(scalar_value(ty, bits))
            }
            ValueType::Array(ty) | ValueType::View(ty) => decode_array(ty, reply),
        }
    }
}

struct GooseWorker(Child);

impl GooseWorker {
    fn start(guest: &Execution, mode: &str, wasm: &[u8]) -> io::Result<Self> {
        let len = u32::try_from(wasm.len()).map_err(io::Error::other)?;
        let mut worker = Self(
            Command::new(&guest.path)
                .args([mode, &guest.profile])
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::inherit())
                .spawn()
                .map_err(|e| {
                    io::Error::other(format!("could not launch {}: {e}", guest.path.display()))
                })?,
        );
        let input = worker.0.stdin.as_mut().unwrap();
        input.write_all(&len.to_le_bytes())?;
        input.write_all(&u32::from(guest.fuel.is_some()).to_le_bytes())?;
        input.write_all(&guest.fuel.unwrap_or_default().to_le_bytes())?;
        input.write_all(wasm)?;
        Ok(worker)
    }

    fn call(
        &mut self,
        name: &str,
        payload: &[u8],
        deadline: Option<Duration>,
    ) -> io::Result<(u32, Vec<u8>)> {
        let name_len = u32::try_from(name.len()).map_err(io::Error::other)?;
        let data_len = u32::try_from(payload.len()).map_err(io::Error::other)?;
        let input = self.0.stdin.as_mut().unwrap();
        input.write_all(&name_len.to_le_bytes())?;
        input.write_all(&data_len.to_le_bytes())?;
        input.write_all(name.as_bytes())?;
        input.write_all(payload)?;

        let Some(limit) = deadline else {
            return read_reply(self.0.stdout.as_mut().unwrap());
        };
        // A worker stays alive after replying. Time the entire frame read,
        // including large reports, and unblock it by terminating on timeout.
        let mut output = self.0.stdout.take().unwrap();
        let (done, wait) = std::sync::mpsc::channel();
        let result = std::thread::scope(|scope| {
            let child = &mut self.0;
            let timer = scope.spawn(move || {
                let elapsed =
                    wait.recv_timeout(limit) == Err(std::sync::mpsc::RecvTimeoutError::Timeout);
                if elapsed {
                    let _ = child.kill();
                }
                elapsed
            });
            let reply = read_reply(&mut output);
            let _ = done.send(());
            if timer.join().expect("deadline timer") {
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    format!("Timeout after {}s", limit.as_secs_f64()),
                ));
            }
            reply
        });
        self.0.stdout = Some(output);
        result
    }
}

impl Drop for GooseWorker {
    fn drop(&mut self) {
        // Closing the pipes ends the worker's request loop, even if an
        // earlier call failed before writing the complete request.
        drop(self.0.stdin.take());
        drop(self.0.stdout.take());
        let _ = self.0.wait();
    }
}

fn read_reply(output: &mut impl Read) -> io::Result<(u32, Vec<u8>)> {
    let mut header = [0; 12];
    output.read_exact(&mut header)?;
    let status = u32::from_le_bytes(header[..4].try_into().unwrap());
    let len = u64::from_le_bytes(header[4..].try_into().unwrap());
    let mut data = Vec::new();
    output.take(len).read_to_end(&mut data)?;
    if data.len() as u64 != len {
        return Err(io::Error::new(
            io::ErrorKind::UnexpectedEof,
            "truncated Goose host reply",
        ));
    }
    Ok((status, data))
}

fn scalar_bits(value: &GuestValue) -> Option<u64> {
    use GuestValue::*;
    Some(match value {
        Unit => 0,
        Bool(v) => u64::from(*v),
        U8(v) => u64::from(*v),
        I8(v) => *v as u32 as u64,
        U16(v) => u64::from(*v),
        I16(v) => *v as u32 as u64,
        U32(v) => u64::from(*v),
        I32(v) => *v as u32 as u64,
        U64(v) => *v,
        I64(v) => *v as u64,
        F32(v) => u64::from(v.to_bits()),
        F64(v) => v.to_bits(),
        _ => return None,
    })
}

fn scalar_value(ty: ScalarType, bits: u64) -> GuestValue {
    use GuestValue::*;
    match ty {
        ScalarType::Unit => Unit,
        ScalarType::Bool => Bool(bits as u32 != 0),
        ScalarType::U8 => U8(bits as u8),
        ScalarType::I8 => I8(bits as i8),
        ScalarType::U16 => U16(bits as u16),
        ScalarType::I16 => I16(bits as i16),
        ScalarType::U32 => U32(bits as u32),
        ScalarType::I32 => I32(bits as i32),
        ScalarType::U64 => U64(bits),
        ScalarType::I64 => I64(bits as i64),
        ScalarType::F32 => F32(f32::from_bits(bits as u32)),
        ScalarType::F64 => F64(f64::from_bits(bits)),
    }
}
