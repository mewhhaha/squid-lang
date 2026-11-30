//! Linux benchmark adapter for the compiled Squid URL path normalizer.

use hyper::StatusCode;
use std::cell::RefCell;
#[cfg(not(feature = "experimental"))]
use std::ffi::OsStr;
use std::ffi::{CString, c_char, c_int, c_void};
use std::os::unix::ffi::OsStrExt;
#[cfg(not(feature = "experimental"))]
use std::path::{Path, PathBuf};
use std::ptr::null_mut;
use std::sync::OnceLock;

#[link(name = "dl")]
unsafe extern "C" {
    fn dlopen(path: *const c_char, flags: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

struct Module {
    new: unsafe extern "C" fn(*mut c_void, *const c_void, u64, *mut u8) -> *mut c_void,
    drop: unsafe extern "C" fn(*mut c_void),
    call: unsafe extern "C" fn(*mut c_void, *const u8, usize, u64, *mut u64, *mut u8) -> i32,
    memory: unsafe extern "C" fn(*mut c_void, *mut *mut u8, *mut usize),
}

impl Module {
    fn load() -> Result<Self, &'static str> {
        let path = std::env::var_os("SQUID_HTTP_MODULE").ok_or("missing SQUID_HTTP_MODULE")?;
        let path = CString::new(path.as_bytes()).map_err(|_| "invalid module path")?;
        // RTLD_NOW resolves all symbols at load. Keep the library loaded for
        // the process lifetime because worker-local guests hold its pointers.
        let library = unsafe { dlopen(path.as_ptr(), 2) };
        if library.is_null() {
            return Err("cannot load the Squid AOT module");
        }
        macro_rules! symbol {
            ($name:expr) => {{
                let pointer = unsafe { dlsym(library, $name.as_ptr()) };
                if pointer.is_null() {
                    return Err("missing AOT ABI symbol");
                }
                // Each symbol has the wtime 0.1.17 C ABI declared in Module.
                unsafe { std::mem::transmute(pointer) }
            }};
        }
        Ok(Self {
            new: symbol!(c"blot_aot_new"),
            drop: symbol!(c"blot_aot_drop"),
            call: symbol!(c"blot_aot_call_export"),
            memory: symbol!(c"blot_aot_mem_data"),
        })
    }
}

static MODULE: OnceLock<Result<Module, &'static str>> = OnceLock::new();
thread_local! {
    static GUEST: RefCell<Option<Guest>> = const { RefCell::new(None) };
}

struct Guest {
    instance: *mut c_void,
    module: &'static Module,
}

impl Guest {
    fn new() -> Result<Self, &'static str> {
        let module = MODULE.get_or_init(Module::load).as_ref().map_err(|e| *e)?;
        let mut trap = 0;
        let instance = unsafe { (module.new)(null_mut(), std::ptr::null(), 0, &mut trap) };
        if instance.is_null() {
            return Err("cannot instantiate the Squid AOT module");
        }
        Ok(Self { instance, module })
    }

    fn call(&mut self, name: &[u8], arg: u64) -> Result<usize, &'static str> {
        let mut result = 0;
        let mut trap = 0;
        let rc = unsafe {
            (self.module.call)(
                self.instance,
                name.as_ptr(),
                name.len(),
                arg,
                &mut result,
                &mut trap,
            )
        };
        if rc != 0 {
            return Err("AOT guest call failed");
        }
        usize::try_from(result).map_err(|_| "AOT result is out of range")
    }

    fn memory(&mut self) -> Result<&mut [u8], &'static str> {
        let mut ptr = null_mut();
        let mut len = 0;
        unsafe { (self.module.memory)(self.instance, &mut ptr, &mut len) };
        if ptr.is_null() || len > isize::MAX as usize {
            return Err("invalid AOT linear memory");
        }
        // Calls can grow memory. The mutable borrow prevents a call until the
        // caller has finished using this view.
        Ok(unsafe { std::slice::from_raw_parts_mut(ptr, len) })
    }

    fn with_packet<T>(
        &mut self,
        tail: &[u8],
        invoke: impl FnOnce(&mut Self, u64) -> Result<T, &'static str>,
    ) -> Result<T, &'static str> {
        let len = u32::try_from(tail.len()).map_err(|_| "request path too long")?;
        let wire_size = (u64::from(len) + 4).next_multiple_of(4);
        let input = self.call(b"squid:allocate", wire_size)?;
        let packet = self
            .memory()?
            .get_mut(input..)
            .ok_or("invalid input pointer")?;
        let packet = packet
            .get_mut(..4 + tail.len())
            .ok_or("truncated input packet")?;
        packet[..4].copy_from_slice(&len.to_le_bytes());
        packet[4..].copy_from_slice(tail);

        let result = invoke(self, input as u64);
        let finished = self.call(b"squid:finish_invocation", 0);
        let reset = self.call(b"squid:reset", 0);
        finished?;
        reset?;
        result
    }

    #[cfg(not(feature = "experimental"))]
    fn normalize(&mut self, base: &Path, tail: &[u8]) -> Result<PathBuf, &'static str> {
        self.with_packet(tail, |guest, input| {
            let output = guest.call(b"normalize", input)?;
            let packet = guest
                .memory()?
                .get(output..)
                .ok_or("invalid output pointer")?;
            let size = packet.first_chunk::<4>().ok_or("truncated output packet")?;
            let size = u32::from_le_bytes(*size) as usize;
            if size > tail.len() {
                return Err("output is longer than the input path");
            }
            let path = packet.get(4..4 + size).ok_or("truncated output path")?;
            if path.is_empty() {
                return Ok(base.to_path_buf());
            }
            Ok(base.join(OsStr::from_bytes(path)))
        })
    }
}

impl Drop for Guest {
    fn drop(&mut self) {
        unsafe { (self.module.drop)(self.instance) }
    }
}

fn with_guest<T>(
    invoke: impl FnOnce(&mut Guest) -> Result<T, &'static str>,
) -> Result<T, StatusCode> {
    GUEST.with(|cell| {
        let mut slot = cell.borrow_mut();
        let result = (|| {
            if slot.is_none() {
                *slot = Some(Guest::new()?);
            }
            invoke(slot.as_mut().unwrap())
        })();
        result.map_err(|message| {
            *slot = None;
            tracing::error!(%message, "Squid URL path normalization failed");
            StatusCode::INTERNAL_SERVER_ERROR
        })
    })
}

#[cfg(not(feature = "experimental"))]
pub(super) fn sanitize_path(base: &Path, tail: &str) -> Result<PathBuf, StatusCode> {
    with_guest(|guest| guest.normalize(base, tail.as_bytes()))
}

#[cfg(feature = "experimental")]
pub(super) fn catalog_index(tail: &str) -> Result<Option<usize>, StatusCode> {
    with_guest(|guest| {
        guest.with_packet(tail.as_bytes(), |guest, input| {
            guest.call(b"find_asset", input)
        })
    })
    .map(|asset| asset.checked_sub(1))
}

#[cfg(all(test, not(feature = "experimental")))]
#[test]
fn normalize_matches_upstream_on_unix_paths() {
    let base = Path::new("public");
    let mut guest = Guest::new().unwrap();
    let atoms = [
        "", "/", "a", "..", ".", "%", "%0", "%2f", "%2E", "%FF", "%20", "%00", "q?", "\\", "🌊",
    ];
    let mut state = 37_u64;
    for sample in 0..4096 {
        let mut path = String::new();
        for _ in 0..sample % 24 {
            state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
            path.push_str(atoms[(state >> 32) as usize % atoms.len()]);
        }
        let squid = guest.normalize(base, path.as_bytes()).unwrap();
        let rust = super::path::sanitize_path_rust(base, &path).unwrap();
        assert_eq!(squid.as_os_str(), rust.as_os_str(), "{path:?}");
    }
}
