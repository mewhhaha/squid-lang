use super::reader::{Decoder, Header, PackReader};
use super::{
    Base, IndexRow, Oid, delta_header, object_hash, object_hash_pair, replay_delta, rust_delta,
    supports_pair_hashing,
};
use crate::aot::Guest;
use anyhow::{Context, Result, ensure};
use std::collections::HashMap;
use std::fs::File;
use std::num::{NonZeroU32, NonZeroU64};
use std::ops::Range;
use std::os::unix::fs::FileExt;

const CACHE_BYTES: usize = 1024 * 1024;
const HASH_BATCH_SIZE: usize = 32;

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

struct Object {
    start: u32,
    crc: u32,
    kind: u8,
    parent: Option<NonZeroU32>,
    compressed_start: u32,
    compressed_size: u32,
    payload_size: u32,
    decoded_size: u32,
    cached_at: Option<NonZeroU64>,
    hash: Option<Oid>,
}

// Offset deltas can use the bytes of a cached object before computing its ID.
// Finish waiting hashes before a reservation retires any of those bytes.
struct DeferredHash {
    index: usize,
    kind: u8,
    cursor: u64,
    bytes: Range<usize>,
}

struct Cache {
    arena: Vec<u8>,
    cursor: u64,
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

    fn protect_hash(&mut self, cursor: u64, length: usize) {
        // A wrap can retire an object even when the new range would leave
        // its physical bytes untouched.
        let next = cursor + length.max(1) as u64;
        if let Some(oldest) = self.waiting_hashes.first()
            && next - oldest.cursor > CACHE_BYTES as u64
        {
            self.flush_hashes();
        }
    }

    fn hash_placed(
        &mut self,
        index: usize,
        kind: u8,
        cursor: u64,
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
        if self.cursor - start > CACHE_BYTES as u64 {
            return None;
        }
        let offset = start as usize % CACHE_BYTES;
        Some(offset..offset + object.decoded_size as usize)
    }

    fn get(&self, object: &Object) -> Option<&[u8]> {
        self.range(object).map(|range| &self.arena[range])
    }

    fn place(&self, len: usize) -> Option<(u64, usize)> {
        let reservation = len.max(1);
        if reservation > CACHE_BYTES {
            return None;
        }
        let offset = self.cursor as usize % CACHE_BYTES;
        if offset + reservation > CACHE_BYTES {
            Some((self.cursor + (CACHE_BYTES - offset) as u64, 0))
        } else {
            Some((self.cursor, offset))
        }
    }

    fn publish(&mut self, cursor: u64, length: usize) -> Option<NonZeroU64> {
        self.cursor = cursor + length.max(1) as u64;
        NonZeroU64::new(cursor + 1)
    }

    fn insert(&mut self, object: &[u8]) -> Option<NonZeroU64> {
        let (cursor, offset) = self.place(object.len())?;
        let target = offset..offset + object.len();
        self.protect_hash(cursor, object.len());
        self.arena[target].copy_from_slice(object);
        self.publish(cursor, object.len())
    }

    fn compose(
        &mut self,
        index: usize,
        parent: &Object,
        restored: Option<&[u8]>,
        kind: u8,
        length: usize,
        write: impl FnOnce(&[u8], &mut [u8]) -> Result<()>,
    ) -> Result<(Option<Oid>, Option<NonZeroU64>)> {
        let placement = self.place(length);
        let base_range = if restored.is_none() {
            Some(self.range(parent).context("missing delta base")?)
        } else {
            None
        };
        // Use the byte ring directly when its next reservation does not
        // overlap the source. Otherwise compose before overwriting the base.
        if let Some((cursor, start)) = placement {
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
            if let Some((base, output)) = target {
                write(base, output)?;
                let hash = self.hash_placed(index, kind, cursor, start..end);
                return Ok((hash, self.publish(cursor, length)));
            }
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

fn decode_delta(guest: Option<&mut Guest>, base: &[u8], delta: &[u8]) -> Result<Vec<u8>> {
    if let Some(guest) = guest {
        let (_, expected) = delta_header(delta, base.len())?;
        let planned = with_copy_plan(guest, base.len(), expected, delta, &mut (), |_, spans| {
            let mut output = vec![0; expected];
            gather(spans, base, delta, &mut output)?;
            Ok(output)
        })?;
        if let Some(output) = planned {
            return Ok(output);
        }
        let length = u32::try_from(base.len())?.to_le_bytes();
        guest.with_array("delta", 1, &[&length, base, delta], |bytes| {
            ensure!(bytes.len() == expected, "invalid delta output length");
            Ok(bytes.to_vec())
        })
    } else {
        rust_delta(base, delta)
    }
}

fn remember_delta(
    cache: &mut Cache,
    index: usize,
    parent: &Object,
    uncached: Option<&[u8]>,
    guest: Option<&mut Guest>,
    delta: &[u8],
) -> Result<(Option<Oid>, usize, Option<NonZeroU64>)> {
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
            let mut written = 0;
            replay_delta(base, delta, at, expected, |bytes| {
                let end = written + bytes.len();
                output[written..end].copy_from_slice(bytes);
                written = end;
            })
        })?
    };
    Ok((hash, expected, cached_at))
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

    fn base(&mut self, index: usize, mut guest: Option<&mut Guest>) -> Result<BaseBytes> {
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
        let mut bytes: Option<Vec<u8>> = None;
        while let Some(node) = self.pending.pop() {
            let object = &self.index[node];
            let length = object.compressed_size as usize;
            self.compressed.resize(length, 0);
            self.file
                .read_exact_at(&mut self.compressed, u64::from(object.compressed_start))?;
            let payload_size = object.payload_size as usize;
            let mut payload = vec![0; payload_size + 1];
            self.decoder
                .base(&self.compressed, &mut payload, payload_size)?;
            payload.truncate(payload_size);
            let decoded = match object.parent {
                Some(parent) => decode_delta(
                    guest.as_deref_mut(),
                    bytes
                        .as_deref()
                        .or_else(|| self.cache.get(&self.index[parent.get() as usize - 1]))
                        .context("missing delta base")?,
                    &payload,
                )?,
                None => payload,
            };
            ensure!(
                Some(object_hash(object.kind, &decoded)) == object.hash,
                "object changed during indexing"
            );
            self.index[node].cached_at = self.cache.insert(&decoded);
            self.collect_hash();
            self.stats.reread += 1;
            bytes = Some(decoded);
        }
        self.stats.reread_bytes = projected;
        Ok(BaseBytes::Restored(bytes.context("missing delta base")?))
    }
}

pub(super) fn read(file: &File, mut guest: Option<&mut Guest>) -> Result<Scan> {
    // The scan advances the file cursor. Positional rereads leave it alone.
    let mut source = file;
    let mut reader = PackReader::new(&mut source);
    let count = reader.start()?;
    let mut offsets: HashMap<u32, NonZeroU32> = HashMap::with_capacity(count.min(4096));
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
        let compressed_start = reader.position;
        let (kind, parent, hash, decoded_size, cached_at) = if let Base::Offset(offset) = base {
            resolver
                .decoder
                .object(&mut reader, &mut command, size, &mut crc)?;
            let &parent = offsets.get(&offset).context("missing base offset")?;
            let parent_index = parent.get() as usize - 1;
            let rebuilt = match resolver.base(parent_index, guest.as_deref_mut())? {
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
            compressed_start,
            compressed_size: reader.position - compressed_start,
            // The input reader and the delta decoders cap object sizes at 32 MiB.
            payload_size: size as u32,
            decoded_size: decoded_size as u32,
            cached_at,
            hash,
        });
        resolver.decoded_bytes += decoded_size;
        let object_id = NonZeroU32::new(index as u32 + 1).expect("one-based pack object index");
        offsets.insert(start, object_id);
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
    assert_eq!((cursor, start), (CACHE_BYTES as u64, 0));
    let reused = start..start + size;
    cache.protect_hash(cursor, size);
    cache.arena[reused].fill(113);
    assert_eq!(cache.completed_hashes.as_slice(), &[(0, expected)]);
    assert!(cache.waiting_hashes.is_empty());
}

#[cfg(test)]
#[test]
fn pending_hash_is_finalized_when_a_wrap_gap_retires_its_range() {
    let mut cache = Cache::new();
    if !cache.pair_hashing {
        return;
    }
    cache.cursor = (CACHE_BYTES - 128) as u64;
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
