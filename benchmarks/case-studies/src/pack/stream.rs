use super::reader::{Decoder, Header, PackReader};
use super::{
    Base, IndexRow, Oid, delta_header, object_hash, object_hash_pair, replay_delta,
    supports_pair_hashing,
};
use crate::aot::Guest;
use anyhow::{Context, Result, ensure};
use std::fs::File;
use std::num::NonZeroU32;
use std::ops::Range;
use std::os::unix::fs::FileExt;

const CACHE_BYTES: usize = 1024 * 1024;
const HASH_BATCH_SIZE: usize = 32;
const CACHE_REBASE_AT: u32 = 1 << 31;
const CACHE_REBASE_BY: u32 = 1 << 30;
const _: () = assert!((CACHE_REBASE_BY as usize).is_multiple_of(CACHE_BYTES));
const _: () = assert!(CACHE_REBASE_AT >= CACHE_REBASE_BY + CACHE_BYTES as u32);
const _: () = assert!(CACHE_REBASE_AT <= u32::MAX - 4 * CACHE_BYTES as u32);

pub(super) enum Scan {
    Complete(Vec<IndexRow>, Oid, Stats),
    RefDelta,
    RereadBudget,
}

enum BaseBytes {
    Cached,
    Restored(Vec<u8>),
    RereadBudget,
}

#[repr(align(8))]
struct Object {
    start: u32,
    crc: u32,
    kind: u8,
    parent: Option<NonZeroU32>,
    header_bytes: u8,
    payload_size: u32,
    decoded_size: u32,
    cached_at: Option<NonZeroU32>,
    hash: Option<Oid>,
}

// Offset deltas can use the bytes of a cached object before computing its ID.
// Finish waiting hashes before a reservation retires any of those bytes.
struct DeferredHash {
    index: usize,
    kind: u8,
    cursor: u32,
    bytes: Range<usize>,
}

struct DeltaOutput<'a> {
    cursor: u32,
    start: usize,
    base: &'a [u8],
    bytes: &'a mut [u8],
}

struct Cache {
    arena: Vec<u8>,
    cursor: u32,
    pair_hashing: bool,
    waiting_hashes: Vec<DeferredHash>,
    completed_hashes: Vec<(usize, Oid)>,
}

impl Cache {
    fn new() -> Self {
        let pair_hashing = supports_pair_hashing();
        let capacity = if pair_hashing { HASH_BATCH_SIZE } else { 0 };
        Self {
            arena: vec![0; CACHE_BYTES],
            cursor: 0,
            pair_hashing,
            waiting_hashes: Vec::with_capacity(capacity),
            completed_hashes: Vec::with_capacity(capacity),
        }
    }

    fn rebase(&mut self, objects: &mut [Object]) {
        if self.cursor < CACHE_REBASE_AT {
            return;
        }
        // Every live start is within one arena of the current cursor.
        // Subtracting a multiple of the arena size leaves its byte offset intact.
        let oldest = self.cursor - CACHE_BYTES as u32;
        for object in objects {
            if let Some(position) = object.cached_at {
                object.cached_at = if position.get() - 1 >= oldest {
                    NonZeroU32::new(position.get() - CACHE_REBASE_BY)
                } else {
                    None
                };
            }
        }
        for pending in &mut self.waiting_hashes {
            debug_assert!(pending.cursor >= oldest);
            pending.cursor -= CACHE_REBASE_BY;
        }
        self.cursor -= CACHE_REBASE_BY;
    }

    fn flush_hashes(&mut self) {
        // Pair nearby lengths to keep both SHA lanes busy. Popping from the
        // longest end leaves the smallest object on its own in an odd batch.
        self.waiting_hashes
            .sort_unstable_by_key(|object| object.bytes.len());
        while let Some(first) = self.waiting_hashes.pop() {
            if let Some(second) = self.waiting_hashes.pop() {
                let (first_hash, second_hash) = object_hash_pair(
                    first.kind,
                    &self.arena[first.bytes],
                    second.kind,
                    &self.arena[second.bytes],
                );
                self.completed_hashes.push((first.index, first_hash));
                self.completed_hashes.push((second.index, second_hash));
            } else {
                let hash = object_hash(first.kind, &self.arena[first.bytes]);
                self.completed_hashes.push((first.index, hash));
            }
        }
    }

    fn protect_hash(&mut self, cursor: u32, length: usize) {
        // A wrap can retire an object even when the new range would leave
        // its physical bytes untouched.
        let next = cursor + length.max(1) as u32;
        if let Some(oldest) = self.waiting_hashes.first()
            && next - oldest.cursor > CACHE_BYTES as u32
        {
            self.flush_hashes();
        }
    }

    fn hash_placed(
        &mut self,
        index: usize,
        kind: u8,
        cursor: u32,
        bytes: Range<usize>,
    ) -> Option<Oid> {
        if !self.pair_hashing || bytes.len() < 64 {
            return Some(object_hash(kind, &self.arena[bytes]));
        }
        if self.waiting_hashes.len() == HASH_BATCH_SIZE {
            // These objects already have index entries. The caller publishes
            // the new entry after collecting their completed hashes.
            self.flush_hashes();
        }
        self.waiting_hashes.push(DeferredHash {
            index,
            kind,
            cursor,
            bytes,
        });
        None
    }

    fn range(&self, object: &Object) -> Option<Range<usize>> {
        let start = object.cached_at?.get() - 1;
        // The cursor includes the gap at each wrap. A reservation is live
        // until the cursor has advanced far enough to overwrite its start.
        if self.cursor - start > CACHE_BYTES as u32 {
            return None;
        }
        let offset = start as usize % CACHE_BYTES;
        Some(offset..offset + object.decoded_size as usize)
    }

    fn get(&self, object: &Object) -> Option<&[u8]> {
        self.range(object).map(|range| &self.arena[range])
    }

    fn place(&self, len: usize) -> Option<(u32, usize)> {
        let reservation = len.max(1);
        if reservation > CACHE_BYTES {
            return None;
        }
        let offset = self.cursor as usize % CACHE_BYTES;
        if offset + reservation > CACHE_BYTES {
            Some((self.cursor + (CACHE_BYTES - offset) as u32, 0))
        } else {
            Some((self.cursor, offset))
        }
    }

    fn publish(&mut self, cursor: u32, length: usize) -> Option<NonZeroU32> {
        self.cursor = cursor + length.max(1) as u32;
        NonZeroU32::new(cursor + 1)
    }

    fn insert(&mut self, object: &[u8]) -> Option<NonZeroU32> {
        let (cursor, offset) = self.place(object.len())?;
        let target = offset..offset + object.len();
        self.protect_hash(cursor, object.len());
        self.arena[target].copy_from_slice(object);
        self.publish(cursor, object.len())
    }

    fn delta_output<'a>(
        &'a mut self,
        parent: &Object,
        restored: Option<&'a [u8]>,
        length: usize,
    ) -> Result<Option<DeltaOutput<'a>>> {
        let base_range = if restored.is_none() {
            Some(self.range(parent).context("missing delta base")?)
        } else {
            None
        };
        let Some((cursor, start)) = self.place(length) else {
            return Ok(None);
        };
        let end = start + length;
        self.protect_hash(cursor, length);
        let target = match (restored, base_range) {
            (Some(base), _) => Some((base, &mut self.arena[start..end])),
            (_, Some(base)) if base.end <= start => {
                let (left, right) = self.arena.split_at_mut(start);
                Some((&left[base], &mut right[..length]))
            }
            (_, Some(base)) if end <= base.start => {
                let (left, right) = self.arena.split_at_mut(base.start);
                Some((&right[..base.len()], &mut left[start..end]))
            }
            _ => None,
        };
        Ok(target.map(|(base, bytes)| DeltaOutput {
            cursor,
            start,
            base,
            bytes,
        }))
    }

    fn compose(
        &mut self,
        index: usize,
        parent: &Object,
        restored: Option<&[u8]>,
        kind: u8,
        length: usize,
        write: impl FnOnce(&[u8], &mut [u8]) -> Result<()>,
    ) -> Result<(Option<Oid>, Option<NonZeroU32>)> {
        // Use the byte ring directly when its next reservation does not
        // overlap the source. Otherwise compose before overwriting the base.
        if let Some(DeltaOutput {
            cursor,
            start,
            base,
            bytes,
        }) = self.delta_output(parent, restored, length)?
        {
            write(base, bytes)?;
            let hash = self.hash_placed(index, kind, cursor, start..start + length);
            return Ok((hash, self.publish(cursor, length)));
        }
        // A wrap or a long output can overlap the only live copy of its base.
        let base = restored
            .or_else(|| self.get(parent))
            .context("missing delta base")?;
        let mut output = vec![0; length];
        write(base, &mut output)?;
        let hash = object_hash(kind, &output);
        Ok((Some(hash), self.insert(&output)))
    }

    fn restore_full(
        &mut self,
        object: &Object,
        decoder: &mut Decoder,
        compressed: &[u8],
    ) -> Result<(BaseBytes, Option<NonZeroU32>)> {
        let length = object.decoded_size as usize;
        if let Some((cursor, start)) = self.place(length) {
            self.protect_hash(cursor, length);
            let output = &mut self.arena[start..start + length];
            decoder.base(compressed, output, length)?;
            verify_restored(object, output)?;
            return Ok((BaseBytes::Cached, self.publish(cursor, length)));
        }
        let mut output = vec![0; length + 1];
        decoder.base(compressed, &mut output, length)?;
        output.truncate(length);
        verify_restored(object, &output)?;
        Ok((BaseBytes::Restored(output), None))
    }

    fn restore_from(
        &mut self,
        object: &Object,
        parent: &Object,
        restored: Option<&[u8]>,
        length: usize,
        write: impl FnOnce(&[u8], &mut [u8]) -> Result<()>,
    ) -> Result<(BaseBytes, Option<NonZeroU32>)> {
        if let Some(DeltaOutput {
            cursor,
            base,
            bytes,
            ..
        }) = self.delta_output(parent, restored, length)?
        {
            write(base, bytes)?;
            verify_restored(object, bytes)?;
            return Ok((BaseBytes::Cached, self.publish(cursor, length)));
        }
        let base = restored
            .or_else(|| self.get(parent))
            .context("missing delta base")?;
        let mut output = vec![0; length];
        write(base, &mut output)?;
        verify_restored(object, &output)?;
        let cached = self.insert(&output);
        Ok((BaseBytes::Restored(output), cached))
    }
}

// The guest has checked the deltas. Validate each returned range when
// converting it to a native slice and fill the output in order.
fn gather(plan: &[u8], base: &[u8], commands: &[u8], mut target: &mut [u8]) -> Result<()> {
    let inputs = [base, commands];
    for lane in plan.chunks_exact(8) {
        let offset = u32::from_le_bytes(lane[..4].try_into().unwrap());
        let length = u32::from_le_bytes(lane[4..].try_into().unwrap()) as usize;
        let source = inputs[(offset >> 31) as usize];
        let offset = (offset & 0x7fff_ffff) as usize;
        ensure!(length > 0, "empty delta copy range");
        let bytes = source
            .get(offset..)
            .context("delta plan reads outside input")?;
        // Later segments overwrite the extra bytes before the complete output
        // is published. Both fixed-width accesses stay within their slices.
        if length <= 64 && bytes.len().min(target.len()) >= 64 {
            target[..64].copy_from_slice(&bytes[..64]);
            target = &mut target[length..];
        } else {
            let bytes = bytes
                .get(..length)
                .context("delta plan reads outside input")?;
            let (slot, tail) = target
                .split_at_mut_checked(length)
                .context("delta plan writes outside output")?;
            slot.copy_from_slice(bytes);
            target = tail;
        }
    }
    ensure!(target.is_empty(), "delta plan output size differs");
    Ok(())
}

#[derive(Default)]
pub(super) struct Stats {
    pub deltas: usize,
    pub hits: usize,
    pub reread: usize,
    pub reread_bytes: usize,
}

fn with_copy_plan<T, S>(
    guest: &mut Guest,
    base_len: usize,
    expected: usize,
    delta: &[u8],
    state: &mut S,
    apply: impl FnOnce(&mut S, &[u8]) -> Result<T>,
) -> Result<Option<T>> {
    if expected > CACHE_BYTES {
        return Ok(None);
    }
    let length = u32::try_from(base_len)?.to_le_bytes();
    guest.with_array_lanes_state_input(
        "delta_plan",
        (1, 8),
        4 + delta.len(),
        state,
        |_, packet| {
            let (size, commands) = packet.split_at_mut(4);
            size.copy_from_slice(&length);
            commands.copy_from_slice(delta);
            Ok(())
        },
        |state, spans| {
            if spans.is_empty() && expected != 0 {
                return Ok(None);
            }
            apply(state, spans).map(Some)
        },
    )
}

fn write_rust_delta(base: &[u8], delta: &[u8], at: usize, output: &mut [u8]) -> Result<()> {
    let mut written = 0;
    replay_delta(base, delta, at, output.len(), |bytes| {
        let end = written + bytes.len();
        output[written..end].copy_from_slice(bytes);
        written = end;
    })
}

fn verify_restored(object: &Object, bytes: &[u8]) -> Result<()> {
    ensure!(
        Some(object_hash(object.kind, bytes)) == object.hash,
        "object changed during indexing"
    );
    Ok(())
}

fn restore_delta(
    cache: &mut Cache,
    object: &Object,
    parent: &Object,
    restored: Option<&[u8]>,
    guest: Option<&mut Guest>,
    delta: &[u8],
) -> Result<(BaseBytes, Option<NonZeroU32>)> {
    let base_len = parent.decoded_size as usize;
    let (at, expected) = delta_header(delta, base_len)?;
    ensure!(
        expected == object.decoded_size as usize,
        "object changed during indexing"
    );
    if let Some(guest) = guest {
        let planned = with_copy_plan(guest, base_len, expected, delta, cache, |cache, spans| {
            cache.restore_from(object, parent, restored, expected, |base, output| {
                gather(spans, base, delta, output)
            })
        })?;
        if let Some(result) = planned {
            return Ok(result);
        }
        let base = restored
            .or_else(|| cache.get(parent))
            .context("missing delta base")?;
        let length = u32::try_from(base_len)?.to_le_bytes();
        let output = guest.with_array("delta", 1, &[&length, base, delta], |bytes| {
            ensure!(bytes.len() == expected, "invalid delta output length");
            verify_restored(object, bytes)?;
            Ok(bytes.to_vec())
        })?;
        let cached = cache.insert(&output);
        return Ok((BaseBytes::Restored(output), cached));
    }
    cache.restore_from(object, parent, restored, expected, |base, output| {
        write_rust_delta(base, delta, at, output)
    })
}

fn remember_delta(
    cache: &mut Cache,
    index: usize,
    parent: &Object,
    uncached: Option<&[u8]>,
    guest: Option<&mut Guest>,
    delta: &[u8],
) -> Result<(Option<Oid>, usize, Option<NonZeroU32>)> {
    let kind = parent.kind;
    let base_len = parent.decoded_size as usize;
    let (at, expected) = delta_header(delta, base_len)?;
    let (hash, cached_at) = if let Some(guest) = guest {
        let composed = with_copy_plan(guest, base_len, expected, delta, cache, |cache, spans| {
            cache.compose(index, parent, uncached, kind, expected, |base, output| {
                gather(spans, base, delta, output)
            })
        })?;
        if let Some((hash, cached_at)) = composed {
            return Ok((hash, expected, cached_at));
        }
        let length = u32::try_from(base_len)?.to_le_bytes();
        // Large objects and fragmented plans use the ordinary byte response.
        guest.with_array_state_input(
            "delta",
            1,
            4 + base_len + delta.len(),
            cache,
            |cache, packet| {
                let (size, rest) = packet.split_at_mut(4);
                let (base, commands) = rest.split_at_mut(base_len);
                size.copy_from_slice(&length);
                base.copy_from_slice(
                    uncached
                        .or_else(|| cache.get(parent))
                        .context("missing delta base")?,
                );
                commands.copy_from_slice(delta);
                Ok(())
            },
            |cache, decoded| {
                ensure!(decoded.len() == expected, "invalid delta output length");
                let hash = object_hash(kind, decoded);
                Ok((Some(hash), cache.insert(decoded)))
            },
        )?
    } else {
        cache.compose(index, parent, uncached, kind, expected, |base, output| {
            write_rust_delta(base, delta, at, output)
        })?
    };
    Ok((hash, expected, cached_at))
}

// Limit the dense directory even for large packs with few objects. Each
// slot identifies the first object at or beyond one aligned input range.
struct OffsetPages {
    starts: Vec<u32>,
    shift: u32,
}

impl OffsetPages {
    fn new(input_bytes: u64, count: usize) -> Self {
        let objects = count.clamp(1, 8192) as u64;
        let width = input_bytes.min(u64::from(u32::MAX)).div_ceil(objects);
        let page_bytes = width.max(4096).next_power_of_two();
        Self {
            starts: Vec::new(),
            shift: page_bytes.trailing_zeros(),
        }
    }

    fn append(&mut self, offset: u32, index: usize) {
        let page = (u64::from(offset) >> self.shift) as usize;
        if page >= self.starts.len() {
            self.starts.resize(page + 1, index as u32);
        }
    }

    fn find(&self, objects: &[Object], offset: u32) -> Option<NonZeroU32> {
        let page = (u64::from(offset) >> self.shift) as usize;
        let from = *self.starts.get(page)? as usize;
        let to = self
            .starts
            .get(page + 1)
            .map_or(objects.len(), |&next| next as usize);
        let found = objects[from..to]
            .binary_search_by_key(&offset, |object| object.start)
            .ok()?;
        NonZeroU32::new((from + found) as u32 + 1)
    }
}

struct Resolver<'a> {
    index: Vec<Object>,
    cache: Cache,
    stats: Stats,
    file: &'a File,
    decoder: Decoder,
    compressed: Vec<u8>,
    pending: Vec<usize>,
    decoded_bytes: usize,
}

impl Resolver<'_> {
    fn collect_hash(&mut self) {
        for (index, hash) in self.cache.completed_hashes.drain(..) {
            self.index[index].hash = Some(hash);
        }
    }

    fn base(
        &mut self,
        index: usize,
        next_entry: u32,
        mut guest: Option<&mut Guest>,
    ) -> Result<BaseBytes> {
        if self.cache.range(&self.index[index]).is_some() {
            self.stats.hits += 1;
            return Ok(BaseBytes::Cached);
        }
        debug_assert!(self.pending.is_empty());
        let mut anchor = Some(index);
        let budget = 2 * CACHE_BYTES + self.decoded_bytes / 8;
        let mut projected = self.stats.reread_bytes;
        while let Some(node) = anchor {
            let object = &self.index[node];
            if self.cache.range(object).is_some() {
                break;
            }
            // Charge the reconstructed output and the decompressed delta
            // commands. Cap repeated work on packs with distant dependencies.
            projected += object.decoded_size as usize;
            if object.parent.is_some() {
                projected += object.payload_size as usize;
            }
            if projected > budget {
                return Ok(BaseBytes::RereadBudget);
            }
            self.pending.push(node);
            anchor = object.parent.map(|parent| parent.get() as usize - 1);
        }
        let mut base_bytes = BaseBytes::Cached;
        let mut commands = Vec::new();
        while let Some(node) = self.pending.pop() {
            self.cache.rebase(&mut self.index);
            let object = &self.index[node];
            let start = object.start + u32::from(object.header_bytes);
            // Every reconstructed object precedes the entry being decoded.
            // The following entry begins immediately after its zlib stream.
            let end = self
                .index
                .get(node + 1)
                .map_or(next_entry, |next| next.start);
            self.compressed.resize((end - start) as usize, 0);
            self.file
                .read_exact_at(&mut self.compressed, u64::from(start))?;
            let (decoded, cached_at) = if let Some(parent) = object.parent {
                let payload_size = object.payload_size as usize;
                commands.resize(payload_size + 1, 0);
                self.decoder
                    .base(&self.compressed, &mut commands, payload_size)?;
                let restored = match &base_bytes {
                    BaseBytes::Restored(bytes) => Some(bytes.as_slice()),
                    BaseBytes::Cached => None,
                    BaseBytes::RereadBudget => unreachable!(),
                };
                restore_delta(
                    &mut self.cache,
                    object,
                    &self.index[parent.get() as usize - 1],
                    restored,
                    guest.as_deref_mut(),
                    &commands[..payload_size],
                )?
            } else {
                self.cache
                    .restore_full(object, &mut self.decoder, &self.compressed)?
            };
            self.index[node].cached_at = cached_at;
            self.collect_hash();
            self.stats.reread += 1;
            base_bytes = decoded;
        }
        self.cache.rebase(&mut self.index);
        self.stats.reread_bytes = projected;
        Ok(base_bytes)
    }
}

pub(super) fn read(file: &File, input_bytes: u64, mut guest: Option<&mut Guest>) -> Result<Scan> {
    // The scan advances the file cursor. Positional rereads leave it alone.
    let mut source = file;
    let mut reader = PackReader::new(&mut source);
    let count = reader.start()?;
    let mut offsets = OffsetPages::new(input_bytes, count);
    let mut resolver = Resolver {
        index: Vec::with_capacity(count.min(4096)),
        cache: Cache::new(),
        stats: Stats::default(),
        file,
        decoder: Decoder::new(),
        compressed: Vec::new(),
        pending: Vec::new(),
        decoded_bytes: 0,
    };
    let mut command = Vec::new();
    for index in 0..count {
        resolver.cache.rebase(&mut resolver.index);
        let mut guest_header = guest
            .as_deref_mut()
            .map(|guest| guest.fixed_byte_packets(12));
        let Some(Header {
            start,
            kind,
            size,
            base,
            mut crc,
        }) = reader.entry(guest_header.as_mut(), false)?
        else {
            return Ok(Scan::RefDelta);
        };
        let header_bytes = u8::try_from(reader.position - start)?;
        let (kind, parent, hash, decoded_size, cached_at) = if let Base::Offset(offset) = base {
            resolver
                .decoder
                .object(&mut reader, &mut command, size, &mut crc)?;
            let parent = offsets
                .find(&resolver.index, offset)
                .context("missing base offset")?;
            let parent_index = parent.get() as usize - 1;
            let rebuilt = match resolver.base(parent_index, start, guest.as_deref_mut())? {
                BaseBytes::Cached => None,
                BaseBytes::Restored(bytes) => Some(bytes),
                BaseBytes::RereadBudget => return Ok(Scan::RereadBudget),
            };
            resolver.stats.deltas += 1;
            let base = &resolver.index[parent_index];
            let (hash, decoded_size, cached_at) = remember_delta(
                &mut resolver.cache,
                index,
                base,
                rebuilt.as_deref(),
                guest.as_deref_mut(),
                &command,
            )?;
            (base.kind, Some(parent), hash, decoded_size, cached_at)
        } else if let Some((cursor, start)) = resolver.cache.place(size) {
            let bytes = start..start + size;
            resolver.cache.protect_hash(cursor, size);
            let target = &mut resolver.cache.arena[bytes.clone()];
            resolver
                .decoder
                .object_into(&mut reader, target, &mut crc)?;
            let hash = resolver.cache.hash_placed(index, kind, cursor, bytes);
            (kind, None, hash, size, resolver.cache.publish(cursor, size))
        } else {
            let hash = resolver.decoder.hash_large_object(
                &mut reader,
                &mut command,
                kind,
                size,
                &mut crc,
            )?;
            (kind, None, Some(hash), size, None)
        };
        resolver.collect_hash();
        resolver.index.push(Object {
            start,
            crc: crc.finalize(),
            kind,
            parent,
            header_bytes,
            // The input reader and the delta decoders cap object sizes at 32 MiB.
            payload_size: size as u32,
            decoded_size: decoded_size as u32,
            cached_at,
            hash,
        });
        resolver.decoded_bytes += decoded_size;
        offsets.append(start, index);
    }
    let digest = reader.checksum()?;
    resolver.cache.flush_hashes();
    resolver.collect_hash();
    let rows = resolver
        .index
        .into_iter()
        .map(|object| {
            IndexRow(
                object.hash.expect("scan finalized object hash"),
                object.crc,
                object.start,
            )
        })
        .collect();
    Ok(Scan::Complete(rows, digest, resolver.stats))
}

#[cfg(test)]
#[test]
fn pending_hash_is_finalized_before_cache_wrap_overwrites_its_bytes() {
    let mut cache = Cache::new();
    if !cache.pair_hashing {
        return;
    }
    let size = CACHE_BYTES * 3 / 4;
    let (cursor, start) = cache.place(size).unwrap();
    let old_range = start..start + size;
    cache.arena[old_range.clone()].fill(42);
    let expected = object_hash(3, &cache.arena[old_range.clone()]);
    assert!(cache.hash_placed(0, 3, cursor, old_range).is_none());
    cache.publish(cursor, size);

    let (cursor, start) = cache.place(size).unwrap();
    assert_eq!((cursor, start), (CACHE_BYTES as u32, 0));
    let reused = start..start + size;
    cache.protect_hash(cursor, size);
    cache.arena[reused].fill(113);
    assert_eq!(cache.completed_hashes.as_slice(), &[(0, expected)]);
    assert!(cache.waiting_hashes.is_empty());
}

#[cfg(test)]
#[test]
fn restored_delta_publishes_only_after_its_hash_matches() {
    let bytes = [23; 128];
    let object = Object {
        start: 0,
        crc: 0,
        kind: 3,
        parent: None,
        header_bytes: 0,
        payload_size: 0,
        decoded_size: bytes.len() as u32,
        cached_at: None,
        hash: Some(object_hash(3, &bytes)),
    };
    let mut cache = Cache::new();
    let result = cache.restore_from(&object, &object, Some(&bytes), bytes.len(), |_, output| {
        output.fill(42);
        Ok(())
    });
    assert!(result.is_err());
    assert_eq!(cache.cursor, 0);

    let (state, cached_at) = cache
        .restore_from(
            &object,
            &object,
            Some(&bytes),
            bytes.len(),
            |base, output| {
                output.copy_from_slice(base);
                Ok(())
            },
        )
        .unwrap();
    assert!(matches!(state, BaseBytes::Cached));
    assert_eq!(
        cache.get(&Object {
            cached_at,
            ..object
        }),
        Some(bytes.as_slice())
    );
}

#[cfg(test)]
#[test]
fn pending_hash_is_finalized_when_a_wrap_gap_retires_its_range() {
    let mut cache = Cache::new();
    if !cache.pair_hashing {
        return;
    }
    cache.cursor = (CACHE_BYTES - 128) as u32;
    let (cursor, start) = cache.place(64).unwrap();
    let old_range = start..start + 64;
    cache.arena[old_range.clone()].fill(29);
    let expected = object_hash(3, &cache.arena[old_range.clone()]);
    assert!(cache.hash_placed(0, 3, cursor, old_range.clone()).is_none());
    cache.publish(cursor, 64);

    cache.insert(&vec![7; CACHE_BYTES - 256]);
    assert_eq!(cache.waiting_hashes.len(), 1);
    cache.insert(&[13; 512]);
    assert_eq!(cache.arena[old_range], [29; 64]);
    assert_eq!(cache.completed_hashes.as_slice(), &[(0, expected)]);
    assert!(cache.waiting_hashes.is_empty());
}

#[cfg(test)]
#[test]
fn batched_hashes_stay_with_their_objects_when_lengths_are_reordered() {
    let mut cache = Cache::new();
    if !cache.pair_hashing {
        return;
    }

    let mut expected = Vec::new();
    for index in 0..=HASH_BATCH_SIZE {
        let length = 64 + (index * 97) % 529;
        let (cursor, start) = cache.place(length).unwrap();
        let bytes = start..start + length;
        cache.arena[bytes.clone()].fill(index as u8);
        expected.push((index, object_hash(3, &cache.arena[bytes.clone()])));
        assert!(cache.hash_placed(index, 3, cursor, bytes).is_none());
        cache.publish(cursor, length);
    }

    assert_eq!(cache.completed_hashes.len(), HASH_BATCH_SIZE);
    assert_eq!(cache.waiting_hashes.len(), 1);
    cache.flush_hashes();
    cache
        .completed_hashes
        .sort_unstable_by_key(|(index, _)| *index);
    assert_eq!(cache.completed_hashes, expected);
}

#[cfg(test)]
#[test]
fn rebasing_keeps_live_cache_bytes_and_pending_hashes() {
    let mut cache = Cache::new();
    let cursor = CACHE_REBASE_AT + CACHE_BYTES as u32 / 2;
    let oldest = cursor - CACHE_BYTES as u32;
    cache.cursor = cursor;
    let object = |start| Object {
        start: 0,
        crc: 0,
        kind: 3,
        parent: None,
        header_bytes: 0,
        payload_size: 64,
        decoded_size: 64,
        cached_at: NonZeroU32::new(start + 1),
        hash: None,
    };
    let mut objects = [object(oldest - 1), object(oldest), object(cursor - 64)];
    let live_range = cache.range(&objects[1]).unwrap();
    let hash_range = cache.range(&objects[2]).unwrap();
    cache.arena[hash_range.clone()].fill(29);
    let digest = object_hash(3, &cache.arena[hash_range.clone()]);
    // A single queued object uses the scalar hash even on hosts without SHA SIMD.
    cache.waiting_hashes.push(DeferredHash {
        index: 2,
        kind: 3,
        cursor: cursor - 64,
        bytes: hash_range.clone(),
    });

    cache.rebase(&mut objects);
    assert_eq!(cache.cursor, cursor - CACHE_REBASE_BY);
    assert!(objects[0].cached_at.is_none());
    assert_eq!(cache.range(&objects[1]), Some(live_range));
    assert_eq!(cache.range(&objects[2]), Some(hash_range));
    assert_eq!(cache.waiting_hashes[0].cursor, cache.cursor - 64);

    cache.insert(&[13; 128]);
    assert!(cache.range(&objects[1]).is_none());
    assert_eq!(cache.waiting_hashes.len(), 1);
    cache.flush_hashes();
    assert_eq!(cache.completed_hashes, [(2, digest)]);
}
