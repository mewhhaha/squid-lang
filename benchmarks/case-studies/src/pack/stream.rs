use super::reader::{Decoder, Header, PackReader};
use super::{Base, IndexRow, Oid, delta_header, object_hash, rust_delta};
use crate::aot::Guest;
use anyhow::{Context, Result, ensure};
use std::collections::{HashMap, VecDeque};
use std::fs::File;
use std::os::unix::fs::FileExt;

const CACHE_BYTES: usize = 1024 * 1024;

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
    parent: Option<usize>,
    compressed_start: u32,
    compressed_size: u32,
    payload_size: usize,
    decoded_size: usize,
    hash: Oid,
}

struct Cache {
    values: HashMap<usize, (usize, usize)>,
    sequence: VecDeque<(usize, usize)>,
    arena: Vec<u8>,
    cursor: usize,
}

impl Cache {
    fn new() -> Self {
        Self {
            values: HashMap::new(),
            sequence: VecDeque::new(),
            arena: vec![0; CACHE_BYTES],
            cursor: 0,
        }
    }

    fn get(&self, index: usize) -> Option<&[u8]> {
        let &(start, length) = self.values.get(&index)?;
        let offset = start % CACHE_BYTES;
        Some(&self.arena[offset..offset + length])
    }

    fn insert(&mut self, index: usize, object: &[u8]) {
        let length = object.len().max(1);
        if length > CACHE_BYTES {
            return;
        }
        let mut offset = self.cursor % CACHE_BYTES;
        if offset + length > CACHE_BYTES {
            self.cursor += CACHE_BYTES - offset;
            offset = 0;
        }
        // The cursor includes unused bytes at wraparound. It keeps older
        // reservations ordered by the point at which writes can overwrite them.
        let end = self.cursor + length;
        while let Some(&(old_start, old_index)) = self.sequence.front() {
            if old_start + CACHE_BYTES >= end {
                break;
            }
            self.sequence.pop_front();
            self.values.remove(&old_index);
        }
        self.arena[offset..offset + object.len()].copy_from_slice(object);
        self.values.insert(index, (self.cursor, object.len()));
        self.sequence.push_back((self.cursor, index));
        self.cursor = end;
    }
}

#[derive(Default)]
pub(super) struct Stats {
    pub deltas: usize,
    pub hits: usize,
    pub reread: usize,
    pub reread_bytes: usize,
}

fn decode_delta(guest: Option<&mut Guest>, base: &[u8], delta: &[u8]) -> Result<Vec<u8>> {
    if let Some(guest) = guest {
        let (_, expected) = delta_header(delta, base.len())?;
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
    kind: u8,
    guest: Option<&mut Guest>,
    parent: usize,
    uncached: Option<&[u8]>,
    base_len: usize,
    delta: &[u8],
) -> Result<(Oid, usize)> {
    if let Some(guest) = guest {
        let (_, expected) = delta_header(delta, base_len)?;
        guest.with_array_state_input(
            "delta",
            1,
            4 + base_len + delta.len(),
            cache,
            |cache, packet| {
                let (length, rest) = packet.split_at_mut(4);
                let (base, command) = rest.split_at_mut(base_len);
                length.copy_from_slice(&u32::try_from(base_len)?.to_le_bytes());
                base.copy_from_slice(
                    uncached
                        .or_else(|| cache.get(parent))
                        .context("missing delta base")?,
                );
                command.copy_from_slice(delta);
                Ok(())
            },
            |cache, decoded| {
                ensure!(decoded.len() == expected, "invalid delta output length");
                let hash = object_hash(kind, decoded);
                cache.insert(index, decoded);
                Ok((hash, decoded.len()))
            },
        )
    } else {
        let base = uncached
            .or_else(|| cache.get(parent))
            .context("missing delta base")?;
        let decoded = rust_delta(base, delta)?;
        let hash = object_hash(kind, &decoded);
        cache.insert(index, &decoded);
        Ok((hash, decoded.len()))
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
    fn base(&mut self, index: usize, mut guest: Option<&mut Guest>) -> Result<BaseBytes> {
        if self.cache.values.contains_key(&index) {
            self.stats.hits += 1;
            return Ok(BaseBytes::Cached);
        }
        debug_assert!(self.pending.is_empty());
        let mut anchor = Some(index);
        let budget = 2 * CACHE_BYTES + self.decoded_bytes / 8;
        let mut projected = self.stats.reread_bytes;
        while let Some(node) = anchor {
            if self.cache.values.contains_key(&node) {
                break;
            }
            let object = &self.index[node];
            // Charge the reconstructed output and the decompressed delta
            // commands. Cap repeated work on packs with distant dependencies.
            projected += object.decoded_size;
            if object.parent.is_some() {
                projected += object.payload_size;
            }
            if projected > budget {
                return Ok(BaseBytes::RereadBudget);
            }
            self.pending.push(node);
            anchor = object.parent;
        }
        let mut bytes: Option<Vec<u8>> = None;
        while let Some(node) = self.pending.pop() {
            let object = &self.index[node];
            let length = object.compressed_size as usize;
            self.compressed.resize(length, 0);
            self.file
                .read_exact_at(&mut self.compressed, u64::from(object.compressed_start))?;
            let mut payload = vec![0; object.payload_size + 1];
            self.decoder
                .base(&self.compressed, &mut payload, object.payload_size)?;
            payload.truncate(object.payload_size);
            let decoded = match object.parent {
                Some(parent) => decode_delta(
                    guest.as_deref_mut(),
                    bytes
                        .as_deref()
                        .or_else(|| self.cache.get(parent))
                        .context("missing delta base")?,
                    &payload,
                )?,
                None => payload,
            };
            ensure!(
                object_hash(object.kind, &decoded) == object.hash,
                "object changed during indexing"
            );
            self.cache.insert(node, &decoded);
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
    let mut offsets = HashMap::with_capacity(count.min(4096));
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
        resolver
            .decoder
            .object(&mut reader, &mut command, size, &mut crc)?;
        let (kind, parent, hash, decoded_size) = if let Base::Offset(offset) = base {
            let &parent = offsets.get(&offset).context("missing base offset")?;
            let Object {
                kind,
                decoded_size: base_len,
                ..
            } = resolver.index[parent];
            let rebuilt = match resolver.base(parent, guest.as_deref_mut())? {
                BaseBytes::Cached => None,
                BaseBytes::Restored(bytes) => Some(bytes),
                BaseBytes::RereadBudget => return Ok(Scan::RereadBudget),
            };
            resolver.stats.deltas += 1;
            let (hash, decoded_size) = remember_delta(
                &mut resolver.cache,
                index,
                kind,
                guest.as_deref_mut(),
                parent,
                rebuilt.as_deref(),
                base_len,
                &command,
            )?;
            (kind, Some(parent), hash, decoded_size)
        } else {
            resolver.cache.insert(index, &command);
            (kind, None, object_hash(kind, &command), size)
        };
        resolver.index.push(Object {
            start,
            crc: crc.finalize(),
            kind,
            parent,
            compressed_start,
            compressed_size: reader.position - compressed_start,
            payload_size: size,
            decoded_size,
            hash,
        });
        resolver.decoded_bytes += decoded_size;
        offsets.insert(start, index);
    }
    let digest = reader.checksum()?;
    let rows = resolver
        .index
        .into_iter()
        .map(|object| (object.hash, object.crc, object.start))
        .collect();
    Ok(Scan::Complete(rows, digest, resolver.stats))
}
