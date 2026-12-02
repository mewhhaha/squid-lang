use anyhow::{Context, Result, ensure};
use libloading::Library;
use std::ffi::c_void;
use std::path::Path;
use std::ptr::null_mut;

pub(super) type Handle = *mut c_void;
type HostCallback = unsafe extern "C" fn(Handle, Handle, u32, u64, u64, *mut u64) -> i32;
type New = unsafe extern "C" fn(Handle, Option<HostCallback>, u64, *mut u8) -> Handle;
type DropInstance = unsafe extern "C" fn(Handle);
pub(super) type Memory = unsafe extern "C" fn(Handle, *mut *mut u8, *mut usize);
type Call = unsafe extern "C" fn(Handle, *const u8, usize, u64, *mut u64, *mut u8) -> i32;

pub(super) fn checked_memory(
    memory: Memory,
    handle: Handle,
    offset: usize,
    length: usize,
) -> Result<*mut u8> {
    let (mut base, mut size) = (null_mut(), 0);
    unsafe { memory(handle, &mut base, &mut size) };
    ensure!(
        !base.is_null() && offset <= size && length <= size - offset,
        "invalid guest range"
    );
    Ok(unsafe { base.add(offset) })
}

pub struct Guest {
    handle: Handle,
    drop_instance: DropInstance,
    memory: Memory,
    call: Call,
    _library: Option<Library>,
}

pub struct FixedBytePackets<'a> {
    guest: &'a mut Guest,
    capacity: usize,
    available: Option<u64>,
}

impl FixedBytePackets<'_> {
    pub fn call<const OUTPUT: usize>(
        &mut self,
        export: &str,
        input: &[u8],
    ) -> Result<[u8; OUTPUT]> {
        ensure!(
            input.len() <= self.capacity,
            "fixed packet input exceeds capacity"
        );
        let pointer = match self.available.take() {
            Some(pointer) => pointer,
            None => self.guest.input(0, self.capacity)?.0,
        };
        let result = (|| {
            let count = u32::try_from(input.len())?;
            let packet = self.guest.range(pointer as usize, input.len() + 4)?;
            packet[..4].copy_from_slice(&count.to_le_bytes());
            packet[4..].copy_from_slice(input);

            let output = self.guest.call(export, pointer)?;
            let packet = self.guest.range(output as usize, OUTPUT + 4)?;
            let (length, bytes) = packet.split_at(4);
            let length = u32::from_le_bytes(length.try_into().unwrap()) as usize;
            ensure!(length == OUTPUT, "unexpected fixed packet output length");
            let bytes = bytes.try_into().unwrap();
            // Publishing a result can move or shorten transport storage.
            // Only reuse an input slot that the result republished at full size.
            let reusable = output == pointer && OUTPUT.next_multiple_of(4) >= self.capacity;
            Ok((bytes, reusable))
        })();
        let (bytes, reusable) = self.guest.finish(result)?;
        self.available = reusable.then_some(pointer);
        Ok(bytes)
    }
}

impl Guest {
    pub fn load(path: &Path) -> Result<Self> {
        // Only load the case study's locally built wtime shared objects.
        Self::from_library(path, unsafe { Library::new(path)? }, None)
    }

    pub(super) fn from_library(
        path: &Path,
        library: Library,
        host: Option<(Handle, HostCallback)>,
    ) -> Result<Self> {
        unsafe {
            let new: New = *library.get(b"blot_aot_new")?;
            let drop_instance = *library.get(b"blot_aot_drop")?;
            let memory = *library.get(b"blot_aot_mem_data")?;
            let call = *library.get(b"blot_aot_call_export")?;
            Self::instantiate(path, Some(library), new, drop_instance, memory, call, host)
        }
    }

    #[cfg(linked_pack)]
    pub fn linked_pack() -> Result<Self> {
        unsafe extern "C" {
            fn blot_aot_new(
                user: Handle,
                host: Option<HostCallback>,
                budget: u64,
                trap: *mut u8,
            ) -> Handle;
            fn blot_aot_drop(handle: Handle);
            fn blot_aot_mem_data(handle: Handle, data: *mut *mut u8, size: *mut usize);
            fn blot_aot_call_export(
                handle: Handle,
                name: *const u8,
                name_size: usize,
                arg: u64,
                value: *mut u64,
                trap: *mut u8,
            ) -> i32;
        }
        Self::instantiate(
            Path::new("linked pack guest"),
            None,
            blot_aot_new,
            blot_aot_drop,
            blot_aot_mem_data,
            blot_aot_call_export,
            None,
        )
    }

    fn instantiate(
        name: &Path,
        library: Option<Library>,
        new: New,
        drop_instance: DropInstance,
        memory: Memory,
        call: Call,
        host: Option<(Handle, HostCallback)>,
    ) -> Result<Self> {
        let mut trap = 0;
        let (user, callback) = host.map_or((null_mut(), None), |(user, hook)| (user, Some(hook)));
        let handle = unsafe { new(user, callback, 0, &mut trap) };
        ensure!(
            !handle.is_null(),
            "cannot instantiate {} (trap {trap})",
            name.display()
        );
        Ok(Self {
            handle,
            drop_instance,
            memory,
            call,
            _library: library,
        })
    }

    pub(super) fn call(&mut self, export: &str, arg: u64) -> Result<u64> {
        let (mut value, mut trap) = (0, 0);
        let status = unsafe {
            (self.call)(
                self.handle,
                export.as_ptr(),
                export.len(),
                arg,
                &mut value,
                &mut trap,
            )
        };
        ensure!(
            status == 0,
            "{export} failed (status {status}, trap {trap})"
        );
        Ok(value)
    }

    pub(super) fn range(&mut self, offset: usize, length: usize) -> Result<&mut [u8]> {
        let address = checked_memory(self.memory, self.handle, offset, length)?;
        // No other call can mutate or grow guest memory while this borrow lives.
        Ok(unsafe { std::slice::from_raw_parts_mut(address, length) })
    }

    fn input(&mut self, words: u32, length: usize) -> Result<(u64, &mut [u8])> {
        let packet_size = length
            .checked_add(4)
            .and_then(|length| length.checked_next_multiple_of(4))
            .context("input size overflow")?;
        // A variable-size result can advance the transport arena. Start each
        // independent call with a fresh arena after consuming the previous output.
        self.call("squid:reset", 0)?;
        let offset = self.call("squid:allocate", packet_size as u64)?;
        let packet = self.range(offset as usize, packet_size)?;
        packet[..4].copy_from_slice(&words.to_le_bytes());
        Ok((offset, &mut packet[4..4 + length]))
    }

    fn finish<T>(&mut self, result: Result<T>) -> Result<T> {
        let finished = self.call("squid:finish_invocation", 0);
        finished?;
        result
    }

    pub fn fixed_byte_packets(&mut self, capacity: usize) -> FixedBytePackets<'_> {
        FixedBytePackets {
            guest: self,
            capacity,
            available: None,
        }
    }

    pub fn array(&mut self, export: &str, item_bytes: usize, parts: &[&[u8]]) -> Result<Vec<u8>> {
        self.with_array(export, item_bytes, parts, |bytes| Ok(bytes.to_vec()))
    }

    pub fn with_array<T>(
        &mut self,
        export: &str,
        item_bytes: usize,
        parts: &[&[u8]],
        consume: impl FnOnce(&[u8]) -> Result<T>,
    ) -> Result<T> {
        let input_size = parts
            .iter()
            .try_fold(0usize, |total, part| total.checked_add(part.len()))
            .context("input size overflow")?;
        ensure!(
            item_bytes != 0 && input_size.is_multiple_of(item_bytes),
            "input has a partial lane"
        );
        self.with_array_input(
            export,
            item_bytes,
            input_size / item_bytes,
            |packet| {
                let mut at = 0;
                for part in parts {
                    packet[at..at + part.len()].copy_from_slice(part);
                    at += part.len();
                }
                Ok(())
            },
            consume,
        )
    }

    // Let a producer fill the packet's payload before the guest runs.
    pub fn with_array_input<T>(
        &mut self,
        export: &str,
        item_bytes: usize,
        count: usize,
        fill: impl FnOnce(&mut [u8]) -> Result<()>,
        consume: impl FnOnce(&[u8]) -> Result<T>,
    ) -> Result<T> {
        self.with_array_state_input(
            export,
            item_bytes,
            count,
            &mut (),
            |_, packet| fill(packet),
            |_, bytes| consume(bytes),
        )
    }

    // Share state across packet fill and result consumption without overlapping borrows.
    pub fn with_array_state_input<T, S>(
        &mut self,
        export: &str,
        item_bytes: usize,
        count: usize,
        state: &mut S,
        fill: impl FnOnce(&mut S, &mut [u8]) -> Result<()>,
        consume: impl FnOnce(&mut S, &[u8]) -> Result<T>,
    ) -> Result<T> {
        self.with_array_lanes_state_input(
            export,
            (item_bytes, item_bytes),
            count,
            state,
            fill,
            consume,
        )
    }

    pub fn with_array_lanes_state_input<T, S>(
        &mut self,
        export: &str,
        lanes: (usize, usize),
        count: usize,
        state: &mut S,
        fill: impl FnOnce(&mut S, &mut [u8]) -> Result<()>,
        consume: impl FnOnce(&mut S, &[u8]) -> Result<T>,
    ) -> Result<T> {
        let (in_bytes, out_bytes) = lanes;
        ensure!(
            in_bytes != 0 && out_bytes != 0,
            "lane size must be positive"
        );
        let length = count.checked_mul(in_bytes).context("input size overflow")?;
        let (pointer, packet) = self.input(count.try_into()?, length)?;
        let filled = fill(state, packet);
        let result = (|| {
            filled?;
            let result = self.call(export, pointer)? as usize;
            let count = u32::from_le_bytes(self.range(result, 4)?.try_into().unwrap()) as usize;
            let length = count
                .checked_mul(out_bytes)
                .context("output size overflow")?;
            consume(state, self.range(result + 4, length)?)
        })();
        // An array export can occupy the response transport bank. Read it
        // before clearing the invocation so the next call can reuse that bank.
        self.finish(result)
    }
}

impl Drop for Guest {
    fn drop(&mut self) {
        unsafe { (self.drop_instance)(self.handle) };
    }
}
