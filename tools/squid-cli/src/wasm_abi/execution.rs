//! Execution engines shared by the two CLI commands. Only the embedded
//! engine constructs a Rust wtime module or store.
use super::*;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::time::{Duration, Instant};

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
        let len = u32::try_from(self.wasm.len()).map_err(runtime)?;
        let mut child = Command::new(self.path)
            .args(["squid-v1", self.profile, name])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            // Stream traces even if the guest loops or hits its deadline.
            .stderr(Stdio::inherit())
            .spawn()
            .map_err(|e| runtime(format!("could not launch {}: {e}", self.path.display())))?;
        // The helper consumes the whole request before writing its reply.
        let sent = (|| -> io::Result<()> {
            let mut input = child.stdin.take().unwrap();
            input.write_all(&len.to_le_bytes())?;
            input.write_all(&u32::from(self.fuel.is_some()).to_le_bytes())?;
            input.write_all(&self.fuel.unwrap_or_default().to_le_bytes())?;
            input.write_all(self.wasm)?;
            input.write_all(&payload)
        })();
        let reply = wait_for_host(child, deadline).map_err(runtime)?;
        let trapped = reply.status.code() == Some(3) && reply.stdout.len() >= 8;
        if !reply.status.success() && !trapped {
            let msg = String::from_utf8_lossy(&reply.stdout);
            return Err(runtime(format!(
                "Goose host ({}): {}",
                reply.status,
                msg.trim_end()
            )));
        }
        sent.map_err(runtime)?;
        if trapped {
            let msg = String::from_utf8_lossy(&reply.stdout[8..]);
            let id = u32::from_le_bytes(reply.stdout[..4].try_into().unwrap());
            let trap = id
                .checked_sub(1)
                .and_then(|i| self.traps.get(i as usize))
                .cloned();
            let message = if let Some(t) = &trap {
                format!("{} ({msg})", t.formatted())
            } else if reply.stdout[4..8] != [0; 4] {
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
                        .stdout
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
            ValueType::Array(ty) | ValueType::View(ty) => decode_array(ty, reply.stdout),
        }
    }
}

fn drain(mut pipe: impl Read) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    pipe.read_to_end(&mut bytes)?;
    Ok(bytes)
}

// With a deadline, drain stdout while the owner can still terminate
// and reap the child. Even a large test failure report must not block it.
fn wait_for_host(mut child: Child, deadline: Option<Duration>) -> io::Result<Output> {
    let Some(limit) = deadline else {
        return child.wait_with_output();
    };
    let start = Instant::now();
    std::thread::scope(|scope| {
        let out = child.stdout.take().unwrap();
        let stdout = scope.spawn(move || drain(out));
        let status = loop {
            if let Some(status) = child.try_wait()? {
                break status;
            }
            let left = limit.saturating_sub(start.elapsed());
            if left.is_zero() {
                let _ = child.kill();
                child.wait()?;
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    format!("Timeout after {}s", limit.as_secs_f64()),
                ));
            }
            std::thread::sleep(left.min(Duration::from_millis(2)));
        };
        Ok(Output {
            status,
            stdout: stdout.join().unwrap()?,
            stderr: Vec::new(),
        })
    })
}
