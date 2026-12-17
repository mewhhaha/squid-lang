//! Execution engines shared by the two CLI commands. Only the embedded
//! engine constructs a Rust wtime module or store.
use super::*;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::Duration;

pub enum Execution {
    Embedded(Config),
    Goose {
        path: PathBuf,
        profile: String,
        fuel: Option<u64>,
    },
}

pub enum CliGuest<'a> {
    Embedded(WtimeGuest),
    Goose(GooseGuest<'a>),
}

pub struct GooseGuest<'a> {
    path: &'a Path,
    profile: &'a str,
    fuel: Option<u64>,
    wasm: &'a [u8],
    abi: Option<AbiManifest>,
    traps: Vec<TrapMetadataEntry>,
    // Scoped to this compiled test module. Concurrent cases check out
    // separate workers so --jobs never serializes on the pipe.
    idle: Mutex<Vec<GooseWorker>>,
}

impl Execution {
    pub fn load<'a>(&'a self, wasm: &'a [u8]) -> Result<CliGuest<'a>, String> {
        match self {
            Self::Embedded(cfg) => WtimeGuest::compile(wasm, cfg.clone()).map(CliGuest::Embedded),
            Self::Goose {
                path,
                profile,
                fuel,
            } => Ok(CliGuest::Goose(GooseGuest {
                path,
                profile,
                fuel: *fuel,
                wasm,
                abi: parse_abi_manifest(wasm)?,
                traps: parse_trap_metadata(wasm)?,
                idle: Mutex::new(Vec::new()),
            })),
        }
    }
}

impl CliGuest<'_> {
    pub fn abi(&self) -> Option<&AbiManifest> {
        match self {
            Self::Embedded(g) => g.abi.as_ref(),
            Self::Goose(g) => g.abi.as_ref(),
        }
    }

    pub fn read_constant(&self, name: &str, ty: ScalarType) -> Result<GuestValue, GuestError> {
        match self {
            Self::Embedded(g) => g.read_constant(name, ty),
            Self::Goose(g) => g.call(name, &GuestValue::Unit, ValueType::Scalar(ty), None),
        }
    }

    pub fn invoke(
        &self,
        name: &str,
        arg: &GuestValue,
        ResultType::Value(result): ResultType,
        deadline: Option<Duration>,
    ) -> Result<GuestValue, GuestError> {
        match self {
            Self::Embedded(g) => invoke_embedded(g, name, arg, deadline),
            Self::Goose(g) => g.call(name, arg, result, deadline),
        }
    }
}

fn invoke_embedded(
    guest: &WtimeGuest,
    name: &str,
    arg: &GuestValue,
    deadline: Option<Duration>,
) -> Result<GuestValue, GuestError> {
    let Some(deadline) = deadline else {
        return guest.invoke_abi(name, arg);
    };
    let (done, wait) = std::sync::mpsc::channel();
    std::thread::scope(|scope| {
        let mut timer = None;
        let result = guest
            .instantiate_with(&HostImports::default(), |store, _| {
                let token = store.cancellation_token();
                timer = Some(scope.spawn(move || {
                    let elapsed = wait.recv_timeout(deadline)
                        == Err(std::sync::mpsc::RecvTimeoutError::Timeout);
                    if elapsed {
                        token.cancel();
                    }
                    elapsed
                }));
                Ok(())
            })
            .and_then(|mut instance| instance.invoke_abi(guest, name, arg));
        let _ = done.send(());
        if timer.is_some_and(|timer| timer.join().expect("deadline timer")) {
            Err(GuestError::Runtime(format!(
                "Timeout after {}s",
                deadline.as_secs_f64()
            )))
        } else {
            result
        }
    })
}

impl GooseGuest<'_> {
    fn call(
        &self,
        name: &str,
        arg: &GuestValue,
        result: ValueType,
        deadline: Option<Duration>,
    ) -> Result<GuestValue, GuestError> {
        let payload = match encode_scalar(arg) {
            Some(val) => {
                let bits = match val {
                    Value::I32(n) => n as u32 as u64,
                    Value::I64(n) => n as u64,
                    Value::F32(bits) => bits as u64,
                    Value::F64(bits) => bits,
                    _ => return Err(runtime("unsupported scalar argument")),
                };
                bits.to_le_bytes().to_vec()
            }
            None => encode_guest_array_bytes(arg)?.1,
        };
        let idle = self.idle.lock().unwrap().pop();
        let mut worker = match idle {
            Some(worker) => worker,
            None => GooseWorker::start(self).map_err(runtime)?,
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
                let value = match machine_type(result) {
                    ValType::I32 => Value::I32(bits as i32),
                    ValType::I64 => Value::I64(bits as i64),
                    ValType::F32 => Value::F32(bits as u32),
                    ValType::F64 => Value::F64(bits),
                    _ => return Err(runtime("unsupported scalar result")),
                };
                unmarshal_scalar(ty, value)
            }
            ValueType::Array(ty) | ValueType::View(ty) => decode_array(ty, reply),
        }
    }
}

struct GooseWorker(Child);

impl GooseWorker {
    fn start(guest: &GooseGuest<'_>) -> io::Result<Self> {
        let len = u32::try_from(guest.wasm.len()).map_err(io::Error::other)?;
        let mut worker = Self(
            Command::new(guest.path)
                .args(["squid-v2", guest.profile])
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
        input.write_all(guest.wasm)?;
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
