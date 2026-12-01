use anyhow::{Context, Result, ensure};
use libloading::Library;
use std::ffi::c_void;
use std::fs::File;
use std::io::{ErrorKind, Read};
use std::path::Path;
use std::ptr::null_mut;

type Handle = *mut c_void;
type HostCallback = unsafe extern "C" fn(Handle, Handle, u32, u64, u64, *mut u64) -> i32;
type New = unsafe extern "C" fn(Handle, Option<HostCallback>, u64, *mut u8) -> Handle;
type DropInstance = unsafe extern "C" fn(Handle);
type Memory = unsafe extern "C" fn(Handle, *mut *mut u8, *mut usize);
type Call = unsafe extern "C" fn(Handle, *const u8, usize, u64, *mut u64, *mut u8) -> i32;
type ActiveAllocate = unsafe extern "C" fn(Handle, i32, *mut i32, *mut u8) -> i32;

fn checked_memory(memory: Memory, handle: Handle, offset: usize, length: usize) -> Result<*mut u8> {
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
    _library: Library,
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
        Self::load_with(path, |_| Ok((null_mut(), None)))
    }

    fn load_with(
        path: &Path,
        bind: impl FnOnce(&Library) -> Result<(Handle, Option<HostCallback>)>,
    ) -> Result<Self> {
        // Only load the case study's locally built wtime shared objects.
        unsafe {
            let library = Library::new(path)?;
            let new: New = *library.get(b"blot_aot_new")?;
            let drop_instance = *library.get(b"blot_aot_drop")?;
            let memory = *library.get(b"blot_aot_mem_data")?;
            let call = *library.get(b"blot_aot_call_export")?;
            let mut trap = 0;
            let (context, host) = bind(&library)?;
            let handle = new(context, host, 0, &mut trap);
            ensure!(
                !handle.is_null(),
                "cannot instantiate {} (trap {trap})",
                path.display()
            );
            Ok(Self {
                handle,
                drop_instance,
                memory,
                call,
                _library: library,
            })
        }
    }

    fn call(&mut self, export: &str, arg: u64) -> Result<u64> {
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

    fn range(&mut self, offset: usize, length: usize) -> Result<&mut [u8]> {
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
        ensure!(item_bytes != 0, "input lane size must be positive");
        let length = count
            .checked_mul(item_bytes)
            .context("input size overflow")?;
        let (pointer, packet) = self.input(count.try_into()?, length)?;
        let filled = fill(packet);
        let result = (|| {
            filled?;
            let result = self.call(export, pointer)? as usize;
            let count = u32::from_le_bytes(self.range(result, 4)?.try_into().unwrap()) as usize;
            let length = count
                .checked_mul(item_bytes)
                .context("output size overflow")?;
            consume(self.range(result + 4, length)?)
        })();
        // An array export can occupy the response transport bank. Read it
        // before clearing the invocation so the next call can reuse that bank.
        self.finish(result)
    }
}

// Transport length followed by a one-byte EOF flag and the input window.
const STREAM_PREFIX: usize = 5;

struct ByteStream {
    file: File,
    memory: Memory,
    allocate: ActiveAllocate,
    offset: Option<u32>,
    capacity: usize,
    length: usize,
    error: Option<anyhow::Error>,
}

impl ByteStream {
    fn allocate_packet(&self, active: Handle, capacity: usize) -> Result<u32> {
        let request = capacity
            .checked_add(STREAM_PREFIX)
            .and_then(|bytes| bytes.checked_next_multiple_of(4))
            .context("stream window size overflow")?
            .try_into()?;
        let (mut offset, mut trap) = (0, 0);
        let status = unsafe { (self.allocate)(active, request, &mut offset, &mut trap) };
        ensure!(
            status == 0,
            "stream allocation failed (status {status}, trap {trap})"
        );
        Ok(offset as u32)
    }

    fn packet(&mut self, active: Handle, offset: u32, length: usize) -> Result<&mut [u8]> {
        let address = checked_memory(self.memory, active, offset as usize, length)?;
        Ok(unsafe { std::slice::from_raw_parts_mut(address, length) })
    }

    fn fill(&mut self, active: Handle, consumed: usize) -> Result<u32> {
        let length = self.length;
        ensure!(consumed <= length, "stream consumed beyond the window");
        let tail = length - consumed;
        let offset = match self.offset {
            Some(offset) if tail == self.capacity => {
                // A record fills the window. Save its prefix before growing the bank.
                let saved =
                    self.packet(active, offset, STREAM_PREFIX + tail)?[STREAM_PREFIX..].to_vec();
                let capacity = self
                    .capacity
                    .checked_mul(2)
                    .context("stream window size overflow")?;
                let offset = self.allocate_packet(active, capacity)?;
                self.packet(active, offset, STREAM_PREFIX + tail)?[STREAM_PREFIX..]
                    .copy_from_slice(&saved);
                self.capacity = capacity;
                offset
            }
            Some(offset) => {
                if tail != 0 {
                    self.packet(active, offset, STREAM_PREFIX + length)?
                        .copy_within(STREAM_PREFIX + consumed.., STREAM_PREFIX);
                }
                offset
            }
            None => self.allocate_packet(active, self.capacity)?,
        };
        self.offset = Some(offset);

        // The guest copies each reply before returning control to this callback.
        let bytes = STREAM_PREFIX + self.capacity;
        let address = checked_memory(self.memory, active, offset as usize, bytes)?;
        let packet = unsafe { std::slice::from_raw_parts_mut(address, bytes) };
        let mut length = tail;
        while length < self.capacity {
            match self.file.read(&mut packet[STREAM_PREFIX + length..]) {
                Ok(0) => break,
                Ok(read) => length += read,
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                Err(error) => return Err(error.into()),
            }
        }
        packet[..4].copy_from_slice(&u32::try_from(length + 1)?.to_le_bytes());
        packet[4] = u8::from(length < self.capacity);
        self.length = length;
        Ok(offset)
    }
}

unsafe extern "C" fn read_file(
    context: Handle,
    active: Handle,
    import: u32,
    token: u64,
    argument: u64,
    result: *mut u64,
) -> i32 {
    if import != 0 || token != 1 || context.is_null() || result.is_null() {
        return 1;
    }
    let stream = unsafe { &mut *context.cast::<ByteStream>() };
    match stream.fill(active, argument as usize) {
        Ok(offset) => {
            unsafe { *result = u64::from(offset) };
            0
        }
        Err(error) => {
            stream.error = Some(error);
            1
        }
    }
}

pub fn with_byte_stream<T>(
    path: &Path,
    export: &str,
    file: File,
    consume: impl FnOnce(&[u8]) -> Result<T>,
) -> Result<T> {
    let mut stream = None;
    let mut guest = Guest::load_with(path, |library| {
        let context = stream.insert(ByteStream {
            file,
            memory: unsafe { *library.get(b"blot_aot_active_mem_data")? },
            allocate: unsafe { *library.get(b"blot_aot_active_allocate")? },
            offset: None,
            capacity: 4096,
            length: 0,
            error: None,
        });
        Ok(((context as *mut ByteStream).cast(), Some(read_file)))
    })?;
    let result = (|| {
        let offset = guest.call(export, 1)? as usize;
        let length = u32::from_le_bytes(guest.range(offset, 4)?.try_into().unwrap()) as usize;
        consume(guest.range(offset + 4, length)?)
    })();
    let finished = guest.call("blot:finish_invocation", 0);
    drop(guest);
    if let Some(error) = stream.and_then(|stream| stream.error) {
        return Err(error);
    }
    finished?;
    result
}

impl Drop for Guest {
    fn drop(&mut self) {
        unsafe { (self.drop_instance)(self.handle) };
    }
}
