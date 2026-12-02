//! Native adapter for the catalog's one synchronous byte-packet callback.

use crate::aot::{Guest, Handle, Memory, checked_memory};
use anyhow::{Context, Result, ensure};
use libloading::Library;
use std::cell::{RefCell, RefMut};
use std::io::Write;
use std::path::Path;

type Allocate = unsafe extern "C" fn(Handle, i32, *mut i32, *mut u8) -> i32;
type Exchange<T> = for<'a> fn(&'a mut T, &[u8]) -> Result<&'a [u8]>;

pub struct CallbackGuest<T> {
    guest: Guest,
    state: Box<RefCell<CallbackState<T>>>,
}

struct CallbackState<T> {
    value: T,
    exchange: Exchange<T>,
    memory: Memory,
    allocate: Allocate,
}

impl<T> CallbackGuest<T> {
    pub fn load(path: &Path, value: T, exchange: Exchange<T>) -> Result<Self> {
        // The guest is dropped before its boxed callback state. The box keeps
        // the address stable when the guest is moved into a server worker.
        unsafe {
            let library = Library::new(path)?;
            let state = Box::new(RefCell::new(CallbackState {
                value,
                exchange,
                memory: *library.get(b"blot_aot_active_mem_data")?,
                allocate: *library.get(b"blot_aot_active_allocate")?,
            }));
            let user = std::ptr::from_ref(state.as_ref()).cast_mut().cast();
            let guest = Guest::from_library(path, library, Some((user, exchange_bytes::<T>)))?;
            Ok(Self { guest, state })
        }
    }

    pub fn state_mut(&mut self) -> RefMut<'_, T> {
        RefMut::map(self.state.borrow_mut(), |state| &mut state.value)
    }

    pub fn with_result<R>(
        &mut self,
        export: &str,
        consume: impl FnOnce(&[u8]) -> Result<R>,
    ) -> Result<R> {
        self.guest.call("blot:reset", 0)?;
        let result = (|| {
            let offset = usize::try_from(self.guest.call(export, 1)?)?;
            let count = u32::from_le_bytes(self.guest.range(offset, 4)?.try_into()?);
            consume(self.guest.range(
                offset.checked_add(4).context("result offset overflow")?,
                count as usize,
            )?)
        })();
        self.guest.call("blot:finish_invocation", 0)?;
        result
    }
}

unsafe extern "C" fn exchange_bytes<T>(
    user: Handle,
    active: Handle,
    import: u32,
    token: u64,
    argument: u64,
    result: *mut u64,
) -> i32 {
    if import != 0 || token != 1 {
        return 1;
    }
    // Wtime calls this synchronously with the boxed state for this guest.
    let state = unsafe { &*user.cast::<RefCell<CallbackState<T>>>() };
    let offset = argument as u32 as usize;
    let exchanged = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<()> {
        let mut state = state.try_borrow_mut().context("reentrant guest callback")?;
        let CallbackState {
            value,
            exchange,
            memory,
            allocate,
        } = &mut *state;
        let header = checked_memory(*memory, active, offset, 4)?;
        let count = u32::from_le_bytes(unsafe { header.cast::<[u8; 4]>().read() }) as usize;
        let data = checked_memory(
            *memory,
            active,
            offset.checked_add(4).context("argument offset overflow")?,
            count,
        )?;
        let reply = exchange(value, unsafe { std::slice::from_raw_parts(data, count) })?;

        // Allocation can move guest memory. The reply borrows only the host
        // state, and the input pointer is no longer used.
        let bytes = reply
            .len()
            .checked_add(4)
            .and_then(|n| n.checked_next_multiple_of(4))
            .context("callback packet size overflow")?;
        let (mut destination, mut trap) = (0, 0);
        let status =
            unsafe { allocate(active, i32::try_from(bytes)?, &mut destination, &mut trap) };
        ensure!(status == 0, "cannot allocate callback reply (trap {trap})");
        let destination = destination as u32;
        let packet = checked_memory(*memory, active, destination as usize, bytes)?;
        let packet = unsafe { std::slice::from_raw_parts_mut(packet, bytes) };
        packet[..4].copy_from_slice(&u32::try_from(reply.len())?.to_le_bytes());
        packet[4..4 + reply.len()].copy_from_slice(reply);
        unsafe { *result = u64::from(destination) };
        Ok(())
    }));
    match exchanged {
        Ok(Ok(())) => 0,
        Ok(Err(error)) => {
            let _ = writeln!(std::io::stderr(), "guest callback: {error:#}");
            1
        }
        Err(_) => 1,
    }
}
