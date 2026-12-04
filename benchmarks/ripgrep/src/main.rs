//! Linux host for the literal-search case study. The engines share traversal,
//! input window rules, and output.

#[cfg(target_os = "linux")]
mod directory;

#[cfg(not(target_os = "linux"))]
use ignore::{DirEntry, ParallelVisitor, ParallelVisitorBuilder, WalkBuilder, WalkState};
#[cfg(not(linked_scanner))]
use libloading::Library;
use memchr::{memchr, memmem::Finder};
use memmap2::MmapOptions;
use std::cell::RefCell;
use std::ffi::c_void;
use std::fs::File;
use std::io::{self, Read, Write};
use std::ops::Range;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};

const BLOCK: usize = 128 * 1024;
const MAPPED_BLOCK: usize = 512 * 1024;
const FIRST_BLOCK: usize = 4 * 1024;
const FIRST_SLOT: usize = FIRST_BLOCK + 4;
const FIRST_BATCH: usize = 8;
const FIRST_READ_LIMIT: usize = 32 * 1024;
type Handle = *mut c_void;
type HostCallback = unsafe extern "C" fn(Handle, Handle, u32, u64, u64, *mut u64) -> i32;

#[cfg(target_os = "linux")]
fn host_page_size() -> Option<usize> {
    static PAGE_SIZE: OnceLock<Option<usize>> = OnceLock::new();
    *PAGE_SIZE.get_or_init(|| {
        usize::try_from(unsafe { libc::sysconf(libc::_SC_PAGESIZE) })
            .ok()
            .filter(|&size| size != 0)
    })
}

fn count_mapped(
    file: &File,
    length: usize,
    needle_len: usize,
    block: usize,
    mut scan: impl FnMut(&[u8], usize, bool) -> io::Result<(u64, bool)>,
) -> io::Result<u64> {
    // The benchmark inputs are immutable for the duration of a search.
    let bytes = unsafe { MmapOptions::new().len(length).map(file)? };
    let lookahead = needle_len - 1;
    #[cfg(target_os = "linux")]
    let page_size = host_page_size();
    #[cfg(not(target_os = "linux"))]
    let page_size: Option<usize> = None;
    let retained = page_size
        .filter(|&size| lookahead != 0 && lookahead < size && block.is_multiple_of(size))
        .unwrap_or(0);
    // At a page-aligned boundary, postpone the starts that still need
    // lookahead. Reading into the next page could fault in its neighbors.
    let lag = if retained == 0 { 0 } else { lookahead };
    let forward = lookahead - lag;
    let mut count = 0;
    let mut line_hit = false;
    let mut retired = 0;
    for offset in (0..length).step_by(block) {
        let start = offset.saturating_sub(lag);
        let end = offset + (length - offset).min(block);
        let last = end == length;
        let limit = if last { end } else { end - lag };
        let visible_end = end + forward.min(length - end);
        let (matches, pending) = scan(&bytes[start..visible_end], limit - start, line_hit)?;
        count += matches;
        line_hit = pending;
        if !last && end - retained > retired {
            // The scan's view has ended. Keep the final page if it contains
            // starts that will be scanned on the next iteration.
            let next_retired = end - retained;
            unsafe {
                bytes.unchecked_advise_range(
                    memmap2::UncheckedAdvice::DontNeed,
                    retired,
                    next_retired - retired,
                )?;
            }
            retired = next_retired;
        }
    }
    Ok(count + u64::from(line_hit))
}

fn blocks(length: usize, needle_len: usize) -> impl Iterator<Item = (usize, usize, usize)> {
    (0..length).step_by(BLOCK).map(move |offset| {
        let remaining = length - offset;
        let starts = remaining.min(BLOCK);
        let overlap = (remaining - starts).min(needle_len - 1);
        (offset, starts, overlap)
    })
}

#[derive(Clone, Copy)]
enum FirstGrowth {
    Eightfold,
    Twofold,
}

impl FirstGrowth {
    fn next(self, capacity: usize) -> usize {
        let growth = match self {
            Self::Eightfold => 8,
            Self::Twofold => 2,
        };
        (capacity * growth).min(FIRST_READ_LIMIT)
    }

    fn from_heads(lengths: &[usize; FIRST_BATCH], hits: u64) -> Self {
        // Sample full first reads so short files have no effect on the policy
        // for longer files. A match-rich batch benefits from smaller refills.
        let mut full = 0u64;
        for (index, &length) in lengths.iter().enumerate() {
            if length == FIRST_BLOCK {
                full |= 1 << index;
            }
        }
        let eligible = full.count_ones();
        if eligible >= 4 && (hits & full).count_ones() * 4 >= eligible {
            Self::Twofold
        } else {
            Self::Eightfold
        }
    }
}

// Bound the buffer for searches that can stop as soon as they find a match.
// Carry just enough bytes to finish a split literal.
struct FirstWindows {
    overlap: [u8; 254],
    length: usize,
    capacity: usize,
    growth: FirstGrowth,
}

impl FirstWindows {
    fn new() -> Self {
        Self::with_growth(FirstGrowth::Eightfold)
    }

    fn with_growth(growth: FirstGrowth) -> Self {
        Self {
            overlap: [0; 254],
            length: 0,
            capacity: FIRST_BLOCK,
            growth,
        }
    }

    fn read(
        &mut self,
        file: &File,
        needle_tail: usize,
        window: &mut [u8],
    ) -> io::Result<Option<usize>> {
        window[..self.length].copy_from_slice(&self.overlap[..self.length]);
        let count = read_retry(file, &mut window[self.length..])?;
        if count == 0 {
            return Ok(None);
        }
        let total = self.length + count;
        self.remember(&window[..total], needle_tail);
        Ok(Some(total))
    }

    fn remember(&mut self, data: &[u8], needle_tail: usize) {
        self.length = needle_tail.min(data.len());
        self.overlap[..self.length].copy_from_slice(&data[data.len() - self.length..]);
        if data.len() == self.capacity {
            self.capacity = self.growth.next(self.capacity);
        }
    }
}

fn read_retry(mut file: &File, data: &mut [u8]) -> io::Result<usize> {
    loop {
        match file.read(data) {
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            result => return result,
        }
    }
}

struct CountWindows<'a> {
    file: &'a File,
    overlap: usize,
    eof: bool,
}

impl<'a> CountWindows<'a> {
    fn new(file: &'a File) -> Self {
        Self {
            file,
            overlap: 0,
            eof: false,
        }
    }

    fn read(&mut self, window: &mut [u8]) -> io::Result<Option<(usize, usize)>> {
        if self.eof {
            return Ok(None);
        }
        // The last window used these bytes only as lookahead. Own their
        // candidate starts now and refill the same buffer after them.
        if self.overlap != 0 {
            window.copy_within(BLOCK..BLOCK + self.overlap, 0);
        }
        let mut length = self.overlap;
        while length < window.len() {
            let count = match self.file.read(&mut window[length..]) {
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                result => result?,
            };
            if count == 0 {
                self.eof = true;
                return Ok((length != 0).then_some((length, 0)));
            }
            length += count;
        }
        self.overlap = length - BLOCK;
        Ok(Some((BLOCK, self.overlap)))
    }
}

#[derive(Clone, Copy)]
struct ReadOnlyMemory {
    bind: unsafe extern "C" fn(Handle, u32, *const u8, usize) -> i32,
    unbind: unsafe extern "C" fn(Handle, u32) -> i32,
}

struct Module {
    new: unsafe extern "C" fn(Handle, Option<HostCallback>, u64, *mut u8) -> Handle,
    drop: unsafe extern "C" fn(Handle),
    memory: unsafe extern "C" fn(Handle, *mut *mut u8, *mut usize),
    call: unsafe extern "C" fn(Handle, *const u8, usize, u64, *mut u64, *mut u8) -> i32,
    read_only_memory: Option<ReadOnlyMemory>,
    #[cfg(not(linked_scanner))]
    _library: Library,
}

impl Module {
    #[cfg(linked_scanner)]
    fn load(path: &Path, borrowed: bool) -> io::Result<Self> {
        unsafe extern "C" {
            #[cfg_attr(linked_x64_scanner, link_name = "squid_search_wtime_aot_new")]
            fn wtime_aot_new(
                user: Handle,
                host: Option<HostCallback>,
                budget: u64,
                trap: *mut u8,
            ) -> Handle;
            #[cfg_attr(linked_x64_scanner, link_name = "squid_search_wtime_aot_drop")]
            fn wtime_aot_drop(handle: Handle);
            #[cfg_attr(linked_x64_scanner, link_name = "squid_search_wtime_aot_mem_data")]
            fn wtime_aot_mem_data(handle: Handle, data: *mut *mut u8, size: *mut usize);
            #[cfg_attr(linked_x64_scanner, link_name = "squid_search_wtime_aot_call_export")]
            fn wtime_aot_call_export(
                handle: Handle,
                name: *const u8,
                length: usize,
                arg: u64,
                value: *mut u64,
                trap: *mut u8,
            ) -> i32;
            #[cfg_attr(
                linked_x64_scanner,
                link_name = "squid_search_wtime_aot_bind_ro_memory"
            )]
            fn wtime_aot_bind_ro_memory(
                handle: Handle,
                index: u32,
                data: *const u8,
                length: usize,
            ) -> i32;
            #[cfg_attr(
                linked_x64_scanner,
                link_name = "squid_search_wtime_aot_unbind_ro_memory"
            )]
            fn wtime_aot_unbind_ro_memory(handle: Handle, index: u32) -> i32;
        }

        let linked_borrowed = !cfg!(linked_x64_scanner);
        if borrowed != linked_borrowed || path != Path::new("-") {
            return Err(io::Error::other(if linked_borrowed {
                "linked borrowed runner requires squid-borrowed mode and module '-'"
            } else {
                "linked x64 runner requires squid-copy or squid-direct mode and module '-'"
            }));
        }
        Ok(Self {
            new: wtime_aot_new,
            drop: wtime_aot_drop,
            memory: wtime_aot_mem_data,
            call: wtime_aot_call_export,
            read_only_memory: borrowed.then_some(ReadOnlyMemory {
                bind: wtime_aot_bind_ro_memory,
                unbind: wtime_aot_unbind_ro_memory,
            }),
        })
    }

    #[cfg(not(linked_scanner))]
    fn load(path: &Path, borrowed: bool) -> io::Result<Self> {
        unsafe fn symbol<T: Copy>(
            library: &Library,
            current: &[u8],
            archived: &[u8],
        ) -> io::Result<T> {
            unsafe {
                library
                    .get(current)
                    .or_else(|_| library.get(archived))
                    .map(|symbol| *symbol)
                    .map_err(io::Error::other)
            }
        }

        // The caller supplies the locally built wtime module. Keep it loaded
        // for the lifetime of every instance created from these symbols.
        unsafe {
            let library = Library::new(path).map_err(io::Error::other)?;
            let read_only_memory = if borrowed {
                Some(ReadOnlyMemory {
                    bind: symbol(
                        &library,
                        b"wtime_aot_bind_ro_memory",
                        b"blot_aot_bind_ro_memory",
                    )?,
                    unbind: symbol(
                        &library,
                        b"wtime_aot_unbind_ro_memory",
                        b"blot_aot_unbind_ro_memory",
                    )?,
                })
            } else {
                None
            };
            Ok(Self {
                new: symbol(&library, b"wtime_aot_new", b"blot_aot_new")?,
                drop: symbol(&library, b"wtime_aot_drop", b"blot_aot_drop")?,
                memory: symbol(&library, b"wtime_aot_mem_data", b"blot_aot_mem_data")?,
                call: symbol(&library, b"wtime_aot_call_export", b"blot_aot_call_export")?,
                read_only_memory,
                _library: library,
            })
        }
    }
}

struct Guest<'a> {
    module: &'a Module,
    handle: Handle,
    transport: Option<TransportPacket>,
}

#[derive(Clone, Copy)]
struct TransportPacket {
    pointer: u64,
    capacity: usize,
}

static MODULE: OnceLock<Module> = OnceLock::new();
thread_local! {
    static GUEST: RefCell<Option<Guest<'static>>> = const { RefCell::new(None) };
}

fn with_guest<T>(call: impl FnOnce(&mut Guest<'static>) -> io::Result<T>) -> io::Result<T> {
    GUEST.with_borrow_mut(|slot| {
        if slot.is_none() {
            *slot = Some(Guest::new(
                MODULE.get().expect("Squid mode loaded its module"),
            )?);
        }
        let result = call(slot.as_mut().unwrap());
        if result.is_err() {
            *slot = None;
        }
        result
    })
}

impl<'a> Guest<'a> {
    fn new(module: &'a Module) -> io::Result<Self> {
        let mut trap = 0;
        let handle = unsafe { (module.new)(null_mut(), None, 0, &mut trap) };
        if handle.is_null() {
            return Err(io::Error::other(format!(
                "cannot instantiate guest: trap {trap}"
            )));
        }
        Ok(Self {
            module,
            handle,
            transport: None,
        })
    }

    fn call(&mut self, export: &[u8], arg: u64) -> io::Result<u64> {
        let (mut result, mut trap) = (0, 0);
        let status = unsafe {
            (self.module.call)(
                self.handle,
                export.as_ptr(),
                export.len(),
                arg,
                &mut result,
                &mut trap,
            )
        };
        if status != 0 {
            return Err(io::Error::other(format!(
                "{} returned {status}, trap {trap}",
                String::from_utf8_lossy(export)
            )));
        }
        Ok(result)
    }

    fn packet(&mut self, offset: usize, length: usize) -> io::Result<&mut [u8]> {
        let (mut memory, mut capacity) = (null_mut(), 0);
        unsafe { (self.module.memory)(self.handle, &mut memory, &mut capacity) };
        if memory.is_null() || offset > capacity || length > capacity - offset {
            return Err(io::Error::other("invalid guest transport packet"));
        }
        // Each instance belongs to this worker. The borrow expires before the
        // next guest call, which may grow the memory.
        Ok(unsafe { std::slice::from_raw_parts_mut(memory.add(offset), length) })
    }

    fn reset_transport(&mut self) -> io::Result<()> {
        self.transport = None;
        self.call(b"squid:reset", 0)?;
        Ok(())
    }

    fn reserve_packet(&mut self, length: usize) -> io::Result<u64> {
        let capacity = length.next_multiple_of(4);
        if let Some(packet) = self.transport {
            if packet.capacity >= capacity {
                return Ok(packet.pointer);
            }
            self.reset_transport()?;
        }
        let pointer = self.call(b"squid:allocate", capacity as u64)?;
        self.transport = Some(TransportPacket { pointer, capacity });
        Ok(pointer)
    }

    fn scan_packet(&mut self, pointer: u64) -> io::Result<u64> {
        let result = self.call(b"scan", pointer);
        self.finish_scan(result)
    }

    fn finish_scan(&mut self, result: io::Result<u64>) -> io::Result<u64> {
        // The scalar result leaves the packet alone. ABI 8 finishes
        // invocation-local ownership separately from the transport bank.
        let cleanup = self.call(b"squid:finish_invocation", 0);
        match (result, cleanup) {
            (Ok(result), Ok(_)) => Ok(result),
            (Err(error), _) | (_, Err(error)) => {
                let _ = self.reset_transport();
                Err(error)
            }
        }
    }

    fn scan_borrowed(
        &mut self,
        needle: &[u8],
        input: &[u8],
        starts: usize,
        line_hit: bool,
        first_only: bool,
    ) -> io::Result<u64> {
        let memory = self
            .module
            .read_only_memory
            .ok_or_else(|| io::Error::other("missing read-only memory binding"))?;
        let header = 8 + needle.len().max(16);
        let pointer = self.reserve_packet(header)?;
        let offset = u32::try_from(pointer).map_err(io::Error::other)?;
        let length = u32::try_from(input.len()).map_err(io::Error::other)?;
        let overlap = u8::try_from(input.len() - starts).map_err(io::Error::other)?;
        let packet = self.packet(offset as usize, header)?;
        packet[..4].copy_from_slice(&((header - 4) as u32).to_le_bytes());
        packet[4..8].copy_from_slice(&[
            needle.len() as u8,
            line_hit.into(),
            overlap,
            first_only.into(),
        ]);
        packet[8..8 + needle.len()].copy_from_slice(needle);
        if unsafe { (memory.bind)(self.handle, 1, input.as_ptr(), input.len()) } != 0 {
            self.close();
            return Err(io::Error::other("cannot bind read-only input"));
        }
        let result = self.call(
            b"scan_borrowed",
            (u64::from(length) << 32) | u64::from(offset),
        );
        if unsafe { (memory.unbind)(self.handle, 1) } != 0 {
            // Destroy the instance before its host slice can expire.
            self.close();
            return Err(io::Error::other("cannot unbind read-only input"));
        }
        self.finish_scan(result)
    }

    fn close(&mut self) {
        if !self.handle.is_null() {
            unsafe { (self.module.drop)(self.handle) };
            self.handle = null_mut();
        }
    }

    fn scan_first_window(&mut self, file: &File, needle: &[u8]) -> io::Result<u64> {
        self.scan_first_from(file, needle, FirstWindows::new())
    }

    fn scan_first_from(
        &mut self,
        file: &File,
        needle: &[u8],
        mut windows: FirstWindows,
    ) -> io::Result<u64> {
        let header = 8 + needle.len();
        let pointer = self.reserve_packet(header + FIRST_READ_LIMIT)?;
        loop {
            let capacity = header + windows.capacity;
            let packet = self.packet(pointer as usize, capacity)?;
            let Some(length) = windows.read(file, needle.len() - 1, &mut packet[header..])? else {
                return Ok(0);
            };
            packet[..4].copy_from_slice(&((header + length - 4) as u32).to_le_bytes());
            packet[4..8].copy_from_slice(&[needle.len() as u8, 0, 0, 1]);
            packet[8..header].copy_from_slice(needle);
            if self.scan_packet(pointer)? != 0 {
                return Ok(1);
            }
        }
    }

    fn scan_first_batch(&mut self, jobs: &[FirstJob], needle: &[u8]) -> io::Result<u64> {
        let header = 8 + needle.len();
        let capacity = header + jobs.len() * FIRST_SLOT;
        // A whole batch includes slot headers, in addition to the refill capacity.
        let pointer = self.reserve_packet(capacity.max(header + FIRST_READ_LIMIT))?;
        let packet = self.packet(pointer as usize, capacity)?;
        packet[..4].copy_from_slice(&((capacity - 4) as u32).to_le_bytes());
        packet[4..8].copy_from_slice(&[needle.len() as u8, jobs.len() as u8, 0, 0]);
        packet[8..header].copy_from_slice(needle);
        let mut lengths = [0; FIRST_BATCH];
        let (slots, _) = packet[header..].as_chunks_mut::<FIRST_SLOT>();
        for ((job, slot), length) in jobs.iter().zip(slots).zip(&mut lengths) {
            *length = read_retry(&job.file, &mut slot[4..])?;
            slot[..2].copy_from_slice(&(*length as u16).to_le_bytes());
        }
        let result = self.call(b"scan_first_batch", pointer);
        let mut hits = self.finish_scan(result)?;
        let growth = FirstGrowth::from_heads(&lengths, hits);
        // Save suffixes only for files that need another read. Continuing
        // those searches reuses the same guest transport packet.
        let packet = self.packet(pointer as usize, capacity)?;
        let mut more = [const { None }; FIRST_BATCH];
        let (slots, _) = packet[header..].as_chunks::<FIRST_SLOT>();
        for (index, (slot, length)) in slots.iter().zip(lengths).enumerate() {
            if length == 0 || hits & (1 << index) != 0 {
                continue;
            }
            let mut windows = FirstWindows::with_growth(growth);
            windows.remember(&slot[4..4 + length], needle.len() - 1);
            more[index] = Some(windows);
        }
        for (index, (job, windows)) in jobs.iter().zip(more).enumerate() {
            if let Some(windows) = windows
                && self.scan_first_from(&job.file, needle, windows)? != 0
            {
                hits |= 1 << index;
            }
        }
        Ok(hits)
    }

    fn scan_windows(
        &mut self,
        needle: &[u8],
        first_only: bool,
        mut window: impl FnMut(&mut [u8]) -> io::Result<Option<(usize, usize)>>,
    ) -> io::Result<u64> {
        let (mut matches, mut line_hit) = (0, 0);
        // Reuse one packet. Short count scans add fifteen zero bytes so a
        // SIMD confirmation at the end of the data stays inside the packet.
        let header = 8 + needle.len();
        let padding = if !first_only && needle.len() <= 16 {
            15
        } else {
            0
        };
        let capacity = header + BLOCK + needle.len() - 1;
        let allocation = capacity + padding;
        let pointer = self.reserve_packet(allocation)?;
        loop {
            let packet = self.packet(pointer as usize, allocation)?;
            let Some((starts, overlap)) = window(&mut packet[header..capacity])? else {
                break;
            };
            let data_end = header + starts + overlap;
            packet[data_end..data_end + padding].fill(0);
            let length = data_end + padding - 4;
            packet[..4].copy_from_slice(&(length as u32).to_le_bytes());
            packet[4..8].copy_from_slice(&[
                needle.len() as u8,
                line_hit,
                overlap as u8,
                if padding == 0 {
                    u8::from(first_only)
                } else {
                    2
                },
            ]);
            packet[8..header].copy_from_slice(needle);
            let result = self.scan_packet(pointer)?;
            if first_only && result != 0 {
                return Ok(1);
            }
            matches += result >> 1;
            line_hit = (result & 1) as u8;
        }
        Ok(matches + u64::from(line_hit))
    }
}

impl Drop for Guest<'_> {
    fn drop(&mut self) {
        self.close();
    }
}

fn count_rust(mut bytes: &[u8], finder: &Finder<'_>, needle_len: usize, first_only: bool) -> u64 {
    let mut count = 0;
    while let Some(i) = finder.find(bytes) {
        count += 1;
        if first_only {
            break;
        }
        let after_match = &bytes[i + needle_len..];
        let Some(end) = memchr(b'\n', after_match) else {
            break;
        };
        bytes = &after_match[end + 1..];
    }
    count
}

fn count_rust_window(
    bytes: &[u8],
    starts: usize,
    finder: &Finder<'_>,
    mut matched: bool,
) -> (u64, bool) {
    let mut count = 0;
    let mut cursor = 0;
    while cursor < starts {
        if matched {
            let Some(end) = memchr(b'\n', &bytes[cursor..starts]) else {
                break;
            };
            cursor += end + 1;
            count += 1;
            matched = false;
        } else {
            let Some(hit) = finder.find(&bytes[cursor..]) else {
                break;
            };
            if cursor + hit >= starts {
                break;
            }
            cursor += hit + 1;
            matched = true;
        }
    }
    (count, matched)
}

#[derive(Clone, Copy)]
enum Mode {
    Rust,
    RustDirect,
    RustWindow,
    SquidCopy,
    SquidDirect,
    SquidBorrowed,
}

struct Search<'a> {
    mode: Mode,
    finder: Option<&'a Finder<'a>>,
    needle: &'a [u8],
    first_only: bool,
    mapped_block: usize,
    prefer_mapping: bool,
    buffer: Vec<u8>,
}

impl Search<'_> {
    fn scan_file(&mut self, file: &File) -> io::Result<u64> {
        if self.first_only {
            match self.mode {
                Mode::SquidDirect => {
                    return with_guest(|guest| guest.scan_first_window(file, self.needle));
                }
                Mode::RustDirect | Mode::RustWindow => return self.rust_first_window(file),
                Mode::SquidBorrowed => return self.borrowed_first_window(file),
                _ => {}
            }
        }
        if matches!(self.mode, Mode::RustDirect) {
            return self.rust_direct(file);
        }
        if matches!(self.mode, Mode::SquidDirect) {
            let mut windows = CountWindows::new(file);
            return with_guest(|guest| {
                guest.scan_windows(self.needle, false, |out| windows.read(out))
            });
        }
        if matches!(self.mode, Mode::SquidBorrowed) {
            return self.borrowed_count(file);
        }
        let length = usize::try_from(file.metadata()?.len()).map_err(io::Error::other)?;
        if length == 0 {
            return Ok(0);
        }
        if matches!(self.mode, Mode::RustWindow) {
            if length < MAPPED_BLOCK {
                return self.rust_direct(file);
            }
            let finder = self.finder.expect("Rust mode initializes its matcher");
            return count_mapped(
                file,
                length,
                self.needle.len(),
                self.mapped_block,
                |bytes, starts, pending| Ok(count_rust_window(bytes, starts, finder, pending)),
            );
        }
        // The benchmark inputs are immutable for the duration of a search.
        let bytes = unsafe { MmapOptions::new().len(length).map(file)? };
        if matches!(self.mode, Mode::SquidCopy) {
            let mut windows = blocks(bytes.len(), self.needle.len());
            return with_guest(|guest| {
                guest.scan_windows(self.needle, self.first_only, |out| {
                    let Some((offset, starts, overlap)) = windows.next() else {
                        return Ok(None);
                    };
                    let length = starts + overlap;
                    out[..length].copy_from_slice(&bytes[offset..offset + length]);
                    Ok(Some((starts, overlap)))
                })
            });
        }
        Ok(count_rust(
            &bytes,
            self.finder.expect("Rust mode initializes its matcher"),
            self.needle.len(),
            self.first_only,
        ))
    }

    fn rust_first_window(&mut self, file: &File) -> io::Result<u64> {
        let finder = self.finder.expect("Rust mode initializes its matcher");
        let mut windows = FirstWindows::new();
        loop {
            self.buffer.resize(windows.capacity, 0);
            let Some(length) = windows.read(file, self.needle.len() - 1, &mut self.buffer)? else {
                return Ok(0);
            };
            if finder.find(&self.buffer[..length]).is_some() {
                return Ok(1);
            }
        }
    }

    fn borrowed_first_window(&mut self, file: &File) -> io::Result<u64> {
        with_guest(|guest| {
            let needle = self.needle;
            let mut windows = FirstWindows::new();
            loop {
                self.buffer.resize(windows.capacity, 0);
                let Some(length) = windows.read(file, needle.len() - 1, &mut self.buffer)? else {
                    return Ok(0);
                };
                let bytes = &self.buffer[..length];
                if guest.scan_borrowed(needle, bytes, length, false, true)? != 0 {
                    return Ok(1);
                }
            }
        })
    }

    fn mapped_borrowed(&mut self, file: &File, length: usize) -> io::Result<u64> {
        with_guest(|guest| {
            count_mapped(
                file,
                length,
                self.needle.len(),
                self.mapped_block,
                |bytes, starts, pending| {
                    let result = guest.scan_borrowed(self.needle, bytes, starts, pending, false)?;
                    Ok((result >> 1, result & 1 != 0))
                },
            )
        })
    }

    fn borrowed_count(&mut self, file: &File) -> io::Result<u64> {
        let had_size = self.prefer_mapping;
        if had_size {
            let length = usize::try_from(file.metadata()?.len()).map_err(io::Error::other)?;
            if length >= MAPPED_BLOCK {
                return self.mapped_borrowed(file, length);
            }
            self.prefer_mapping = false;
        }

        let needle = self.needle;
        self.buffer.resize(BLOCK + needle.len() - 1, 0);
        let mut windows = CountWindows::new(file);
        let Some(first) = windows.read(&mut self.buffer)? else {
            return Ok(0);
        };
        // Most small regular files end in the first read. Ask for the file
        // size only when we have a reason to consider mapping the input.
        if !had_size && !windows.eof {
            let length = usize::try_from(file.metadata()?.len()).map_err(io::Error::other)?;
            if length >= MAPPED_BLOCK {
                self.prefer_mapping = true;
                self.buffer = Vec::new();
                return self.mapped_borrowed(file, length);
            }
        }

        with_guest(|guest| {
            let mut next = Some(first);
            let mut count = 0;
            let mut line_hit = false;
            while let Some((starts, overlap)) = next {
                let bytes = &self.buffer[..starts + overlap];
                let result = guest.scan_borrowed(needle, bytes, starts, line_hit, false)?;
                count += result >> 1;
                line_hit = result & 1 != 0;
                next = windows.read(&mut self.buffer)?;
            }
            Ok(count + u64::from(line_hit))
        })
    }

    fn rust_direct(&mut self, file: &File) -> io::Result<u64> {
        let finder = self.finder.expect("Rust mode initializes its matcher");
        let (mut count, mut matched) = (0, false);
        if self.buffer.is_empty() {
            self.buffer.resize(BLOCK + self.needle.len() - 1, 0);
        }
        let mut windows = CountWindows::new(file);
        while let Some((starts, overlap)) = windows.read(&mut self.buffer)? {
            let bytes = &self.buffer[..starts + overlap];
            let (matches, pending) = count_rust_window(bytes, starts, finder, matched);
            count += matches;
            matched = pending;
        }
        Ok(count + u64::from(matched))
    }

    #[cfg(not(target_os = "linux"))]
    fn visit(
        &mut self,
        entry: Result<DirEntry, ignore::Error>,
        found: &AtomicBool,
        output: &Mutex<io::BufWriter<io::Stdout>>,
    ) -> io::Result<()> {
        let entry = entry.map_err(io::Error::other)?;
        if !entry.file_type().is_some_and(|kind| kind.is_file()) {
            return Ok(());
        }
        let count = self.scan_file(&File::open(entry.path())?)?;
        if count != 0 {
            let mut out = output
                .lock()
                .map_err(|_| io::Error::other("output lock poisoned"))?;
            out.write_all(entry.path().as_os_str().as_bytes())?;
            out.write_all(b"\0")?;
            if !self.first_only {
                writeln!(out, "{count}")?;
            }
            found.store(true, Ordering::Relaxed);
        }
        Ok(())
    }
}

struct FirstJob {
    path: Range<usize>,
    file: File,
}

struct SearchBatch<'a> {
    search: Search<'a>,
    jobs: Vec<FirstJob>,
    // Retain every queued filename until the batch has emitted its matches.
    paths: Vec<u8>,
    found: &'a AtomicBool,
    output: &'a Mutex<io::BufWriter<io::Stdout>>,
}

impl SearchBatch<'_> {
    fn flush(&mut self) -> io::Result<()> {
        if self.jobs.is_empty() {
            return Ok(());
        }
        let needle = self.search.needle;
        let matches = if matches!(self.search.mode, Mode::SquidDirect) {
            with_guest(|guest| guest.scan_first_batch(&self.jobs, needle))?
        } else {
            let mut matches = 0;
            for (slot, job) in self.jobs.iter().enumerate() {
                if self.search.rust_first_window(&job.file)? != 0 {
                    matches |= 1 << slot;
                }
            }
            matches
        };
        if matches != 0 {
            let mut out = self
                .output
                .lock()
                .map_err(|_| io::Error::other("output lock poisoned"))?;
            for (slot, job) in self.jobs.iter().enumerate() {
                if matches & (1 << slot) != 0 {
                    out.write_all(&self.paths[job.path.clone()])?;
                    out.write_all(b"\0")?;
                }
            }
            self.found.store(true, Ordering::Relaxed);
        }
        self.jobs.clear();
        self.paths.clear();
        Ok(())
    }

    fn add_file(
        &mut self,
        file: File,
        write_path: impl FnOnce(&mut Vec<u8>) -> io::Result<()>,
    ) -> io::Result<()> {
        let start = self.paths.len();
        write_path(&mut self.paths)?;
        self.jobs.push(FirstJob {
            path: start..self.paths.len(),
            file,
        });
        if self.jobs.len() == FIRST_BATCH {
            self.flush()?;
        }
        Ok(())
    }
}

#[cfg(target_os = "linux")]
struct DirectoryVisitor<'a> {
    batch: SearchBatch<'a>,
    use_batch: bool,
}

#[cfg(target_os = "linux")]
impl directory::Visitor for DirectoryVisitor<'_> {
    fn file(&mut self, name: directory::Name<'_>, file: File) -> io::Result<()> {
        if self.use_batch {
            return self.batch.add_file(file, |paths| name.write_to(paths));
        }
        let count = self.batch.search.scan_file(&file)?;
        if count == 0 {
            return Ok(());
        }
        let mut output = self
            .batch
            .output
            .lock()
            .map_err(|_| io::Error::other("output lock poisoned"))?;
        name.write_to(&mut *output)?;
        output.write_all(b"\0")?;
        if !self.batch.search.first_only {
            writeln!(output, "{count}")?;
        }
        self.batch.found.store(true, Ordering::Relaxed);
        Ok(())
    }

    fn finish(&mut self) -> io::Result<()> {
        self.batch.flush()
    }
}

#[cfg(not(target_os = "linux"))]
struct BatchVisitor<'a> {
    batch: SearchBatch<'a>,
    failed: &'a AtomicBool,
}

#[cfg(not(target_os = "linux"))]
impl BatchVisitor<'_> {
    fn add(&mut self, entry: Result<DirEntry, ignore::Error>) -> io::Result<()> {
        let entry = entry.map_err(io::Error::other)?;
        if entry.file_type().is_some_and(|kind| kind.is_file()) {
            let file = File::open(entry.path())?;
            self.batch.add_file(file, |paths| {
                paths.write_all(entry.path().as_os_str().as_bytes())
            })?;
        }
        Ok(())
    }
}

#[cfg(not(target_os = "linux"))]
impl ParallelVisitor for BatchVisitor<'_> {
    fn visit(&mut self, entry: Result<DirEntry, ignore::Error>) -> WalkState {
        if let Err(error) = self.add(entry) {
            eprintln!("{error}");
            self.failed.store(true, Ordering::Relaxed);
            return WalkState::Quit;
        }
        WalkState::Continue
    }
}

#[cfg(not(target_os = "linux"))]
impl Drop for BatchVisitor<'_> {
    fn drop(&mut self) {
        if !self.failed.load(Ordering::Relaxed)
            && let Err(error) = self.batch.flush()
        {
            eprintln!("{error}");
            self.failed.store(true, Ordering::Relaxed);
        }
    }
}

#[cfg(not(target_os = "linux"))]
struct BatchBuilder<'a, F> {
    create: F,
    found: &'a AtomicBool,
    failed: &'a AtomicBool,
    output: &'a Mutex<io::BufWriter<io::Stdout>>,
}

#[cfg(not(target_os = "linux"))]
impl<'a, F: Fn() -> Search<'a>> ParallelVisitorBuilder<'a> for BatchBuilder<'a, F> {
    fn build(&mut self) -> Box<dyn ParallelVisitor + 'a> {
        Box::new(BatchVisitor {
            batch: SearchBatch {
                search: (self.create)(),
                jobs: Vec::with_capacity(FIRST_BATCH),
                paths: Vec::new(),
                found: self.found,
                output: self.output,
            },
            failed: self.failed,
        })
    }
}

fn run() -> io::Result<bool> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let usage = || {
        io::Error::other(
            "usage: squid-literal-search rust|rust-direct|rust-window|squid-copy|squid-direct|squid-borrowed THREADS count|files MODULE NEEDLE ROOT...",
        )
    };
    let [mode, threads, output, module, needle, root, additional @ ..] = args.as_slice() else {
        return Err(usage());
    };
    let mode = match mode.as_bytes() {
        b"rust" => Mode::Rust,
        b"rust-direct" => Mode::RustDirect,
        b"rust-window" => Mode::RustWindow,
        b"squid-copy" => Mode::SquidCopy,
        b"squid-direct" => Mode::SquidDirect,
        b"squid-borrowed" => Mode::SquidBorrowed,
        _ => return Err(usage()),
    };
    let threads: usize = threads
        .to_str()
        .ok_or_else(usage)?
        .parse()
        .map_err(io::Error::other)?;
    let first_only = match output.as_bytes() {
        b"count" => false,
        b"files" => true,
        _ => return Err(usage()),
    };
    let needle = needle.as_bytes();
    if needle.is_empty() || needle.len() > 255 || needle.contains(&b'\n') || threads == 0 {
        return Err(usage());
    }
    #[cfg(target_os = "linux")]
    let mapped_block = if let Some(window) = std::env::var_os("SQUID_MAPPED_WINDOW_KIB") {
        let page_size = host_page_size()
            .ok_or_else(|| io::Error::other("cannot determine native page size"))?;
        window
            .to_str()
            .and_then(|value| value.parse::<usize>().ok())
            .and_then(|value| value.checked_mul(1024))
            .filter(|value| *value != 0 && value.is_multiple_of(page_size))
            .ok_or_else(|| {
                io::Error::other(
                    "SQUID_MAPPED_WINDOW_KIB must specify a positive whole number of pages",
                )
            })?
    } else {
        MAPPED_BLOCK
    };
    #[cfg(not(target_os = "linux"))]
    let mapped_block = MAPPED_BLOCK;
    // Keep small, short-lived guest stacks on base pages. Apply the same
    // process-local policy before starting workers in either engine.
    #[cfg(target_os = "linux")]
    unsafe {
        libc::prctl(libc::PR_SET_THP_DISABLE, 1usize, 0usize, 0usize, 0usize);
    }
    if matches!(
        mode,
        Mode::SquidCopy | Mode::SquidDirect | Mode::SquidBorrowed
    ) {
        MODULE
            .set(Module::load(
                Path::new(module),
                matches!(mode, Mode::SquidBorrowed),
            )?)
            .map_err(|_| io::Error::other("guest module already loaded"))?;
    }
    let finder = match mode {
        Mode::Rust | Mode::RustDirect | Mode::RustWindow => Some(Finder::new(needle)),
        _ => None,
    };
    let create = || Search {
        mode,
        finder: finder.as_ref(),
        needle,
        first_only,
        mapped_block,
        prefer_mapping: true,
        buffer: Vec::new(),
    };
    let found = AtomicBool::new(false);
    let output = Mutex::new(io::BufWriter::new(io::stdout()));
    #[cfg(target_os = "linux")]
    {
        let roots = std::iter::once(root)
            .chain(additional)
            .map(PathBuf::from)
            .collect();
        let use_batch = first_only
            && threads != 1
            && matches!(
                mode,
                Mode::SquidDirect | Mode::RustDirect | Mode::RustWindow
            );
        directory::walk(roots, threads, || DirectoryVisitor {
            batch: SearchBatch {
                search: create(),
                jobs: Vec::with_capacity(if use_batch { FIRST_BATCH } else { 0 }),
                paths: Vec::new(),
                found: &found,
                output: &output,
            },
            use_batch,
        })?;
    }

    #[cfg(not(target_os = "linux"))]
    {
        let mut walk = WalkBuilder::new(PathBuf::from(root));
        for path in additional {
            walk.add(path);
        }
        walk.standard_filters(false).threads(threads);
        if threads == 1 {
            let mut search = create();
            for entry in walk.build() {
                search.visit(entry, &found, &output)?;
            }
        } else {
            let failed = AtomicBool::new(false);
            let batched = first_only
                && matches!(
                    mode,
                    Mode::SquidDirect | Mode::RustDirect | Mode::RustWindow
                );
            if batched {
                walk.build_parallel().visit(&mut BatchBuilder {
                    create,
                    found: &found,
                    failed: &failed,
                    output: &output,
                });
            } else {
                walk.build_parallel().run(|| {
                    let mut search = create();
                    let (found, failed, output) = (&found, &failed, &output);
                    Box::new(move |entry| {
                        if let Err(error) = search.visit(entry, found, output) {
                            eprintln!("{error}");
                            failed.store(true, Ordering::Relaxed);
                            return WalkState::Quit;
                        }
                        WalkState::Continue
                    })
                });
            }
            if failed.load(Ordering::Relaxed) {
                return Err(io::Error::other("a search worker failed"));
            }
        }
    }
    output
        .into_inner()
        .map_err(|_| io::Error::other("output lock poisoned"))?
        .flush()?;
    Ok(found.load(Ordering::Relaxed))
}

fn main() {
    std::process::exit(match run() {
        Ok(true) => 0,
        Ok(false) => 1,
        Err(error) => {
            eprintln!("{error}");
            2
        }
    });
}
