use crate::aot::Guest;
use anyhow::{Context, Result, bail, ensure};
use sha1::{Digest, Sha1};
use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::time::Instant;
use zlib_rs::{Inflate, InflateFlush, Status};

type Oid = [u8; 20];
const MAX_OBJECT: usize = 32 * 1024 * 1024;

#[derive(Clone, Copy)]
enum Base {
    Full,
    Offset(u32),
    Ref(Oid),
}

struct Entry {
    start: u32,
    crc: u32,
    kind: u8,
    base: Base,
    payload: Vec<u8>,
}

struct Object {
    kind: u8,
    base_bytes: Option<Vec<u8>>,
    hash: Oid,
}

fn make_object(
    kind: u8,
    bytes: Cow<'_, [u8]>,
    needed_by_offset: bool,
    ref_bases: &HashSet<Oid>,
) -> Object {
    let name = match kind {
        1 => "commit",
        2 => "tree",
        3 => "blob",
        4 => "tag",
        _ => unreachable!(),
    };
    let mut hash = Sha1::new();
    hash.update(format!("{name} {}\0", bytes.len()).as_bytes());
    hash.update(&bytes);
    let hash: Oid = hash.finalize().into();
    let base_bytes = (needed_by_offset || ref_bases.contains(&hash)).then(|| bytes.into_owned());
    Object {
        kind,
        base_bytes,
        hash,
    }
}

fn next(input: &[u8], at: &mut usize) -> Result<u8> {
    let value = *input.get(*at).context("truncated pack entry")?;
    *at += 1;
    Ok(value)
}

fn rust_header(input: &[u8]) -> Result<(u8, usize, usize, u32)> {
    let mut at = 0;
    let first = next(input, &mut at)?;
    let kind = (first >> 4) & 7;
    let mut size = usize::from(first & 15);
    let mut byte = first;
    let mut shift = 4;
    while byte >= 128 {
        byte = next(input, &mut at)?;
        ensure!(
            shift < 32 && usize::from(byte & 127) <= u32::MAX as usize >> shift,
            "object size overflows"
        );
        size |= usize::from(byte & 127) << shift;
        shift += 7;
    }
    let mut distance = 0_u32;
    if kind == 6 {
        byte = next(input, &mut at)?;
        distance = u32::from(byte & 127);
        while byte >= 128 {
            byte = next(input, &mut at)?;
            ensure!(distance < 0x1ffffff, "pack offset overflows");
            distance = ((distance + 1) << 7) | u32::from(byte & 127);
        }
    }
    Ok((kind, size, at, distance))
}

fn read_entries(pack: &[u8], mut guest: Option<&mut Guest>) -> Result<Vec<Entry>> {
    ensure!(
        pack.len() >= 32 && &pack[..4] == b"PACK",
        "invalid pack signature"
    );
    ensure!(
        matches!(u32::from_be_bytes(pack[4..8].try_into()?), 2 | 3),
        "unsupported pack version"
    );
    let count = u32::from_be_bytes(pack[8..12].try_into()?) as usize;
    let end = pack.len() - 20;
    ensure!(
        count <= end && end <= u32::MAX as usize,
        "pack size exceeds supported range"
    );
    let expected: Oid = pack[end..].try_into()?;
    ensure!(
        Oid::from(Sha1::digest(&pack[..end])) == expected,
        "pack checksum mismatch"
    );
    let mut entries = Vec::with_capacity(count);
    let mut at = 12;
    let mut decoder = Inflate::new(true, 15);
    for _ in 0..count {
        let start = at;
        let input = pack.get(start..end).context("pack entries exceed file")?;
        let (kind, size, consumed, distance) = if let Some(guest) = guest.as_deref_mut() {
            let header = guest.array("header", 1, &[&input[..input.len().min(12)]])?;
            ensure!(header.len() == 10, "bad header reply");
            (
                header[0],
                u32::from_le_bytes(header[2..6].try_into()?) as usize,
                header[1] as usize,
                u32::from_le_bytes(header[6..10].try_into()?),
            )
        } else {
            rust_header(input)?
        };
        ensure!(
            size <= MAX_OBJECT,
            "pack entry exceeds 32 MiB case-study limit"
        );
        at += consumed;
        let base = match kind {
            1..=4 => Base::Full,
            6 => {
                let base = (start as u32)
                    .checked_sub(distance)
                    .context("invalid base distance")?;
                ensure!(distance != 0 && base >= 12, "invalid base offset");
                Base::Offset(base)
            }
            7 => {
                let base = pack
                    .get(at..at + 20)
                    .context("short base hash")?
                    .try_into()?;
                at += 20;
                Base::Ref(base)
            }
            _ => bail!("unsupported object kind {kind}"),
        };
        decoder.reset(true);
        // A spare byte lets the inflater consume its trailer even when the
        // declared object fills the intended output exactly.
        let mut payload = vec![0; size + 1];
        let input = pack.get(at..end).context("missing zlib stream")?;
        let status = decoder
            .decompress(input, &mut payload, InflateFlush::Finish)
            .map_err(|error| anyhow::anyhow!("invalid compressed object: {error:?}"))?;
        ensure!(
            status == Status::StreamEnd && decoder.total_out() == size as u64,
            "invalid compressed object"
        );
        payload.truncate(size);
        at += decoder.total_in() as usize;
        entries.push(Entry {
            start: start as u32,
            kind,
            base,
            payload,
            crc: crc32fast::hash(&pack[start..at]),
        });
    }
    ensure!(at == end, "unexpected trailing pack bytes");
    Ok(entries)
}

fn delta_size(input: &[u8], at: &mut usize) -> Result<usize> {
    let mut value = 0;
    for shift in (0..35).step_by(7) {
        let byte = next(input, at)?;
        ensure!(shift < 28 || byte <= 15, "delta size overflows");
        value |= usize::from(byte & 127) << shift;
        if byte < 128 {
            return Ok(value);
        }
    }
    bail!("delta size overflows")
}

fn rust_delta(base: &[u8], delta: &[u8]) -> Result<Vec<u8>> {
    let mut at = 0;
    ensure!(
        delta_size(delta, &mut at)? == base.len(),
        "delta base size differs"
    );
    let size = delta_size(delta, &mut at)?;
    ensure!(
        size <= MAX_OBJECT,
        "delta output exceeds 32 MiB case-study limit"
    );
    let mut output = Vec::with_capacity(size);
    while at < delta.len() {
        let cmd = next(delta, &mut at)?;
        if cmd >= 128 {
            let mut range = [0_usize; 2];
            for (i, dst) in range.iter_mut().enumerate() {
                let (begin, end) = if i == 0 { (0, 4) } else { (4, 7) };
                for bit in begin..end {
                    if (cmd >> bit) & 1 != 0 {
                        *dst |= usize::from(next(delta, &mut at)?) << (8 * (bit - begin));
                    }
                }
            }
            let [start, count] = range;
            let count = if count == 0 { 65536 } else { count };
            ensure!(count <= size - output.len(), "delta output exceeds size");
            output.extend_from_slice(
                base.get(start..start + count)
                    .context("delta copy exceeds base")?,
            );
        } else {
            let count = usize::from(cmd);
            ensure!(
                count != 0 && count <= size - output.len(),
                "invalid delta insert"
            );
            output.extend_from_slice(
                delta
                    .get(at..at + count)
                    .context("truncated delta insert")?,
            );
            at += count;
        }
    }
    ensure!(output.len() == size, "delta output size differs");
    Ok(output)
}

fn resolve(entries: &mut [Entry], mut guest: Option<&mut Guest>) -> Result<Vec<(Oid, u32, u32)>> {
    let offsets: HashMap<_, _> = entries
        .iter()
        .enumerate()
        .map(|(i, e)| (e.start, i))
        .collect();
    let mut needed_by_offset = vec![false; entries.len()];
    let mut ref_bases = HashSet::new();
    for entry in entries.iter() {
        match entry.base {
            Base::Offset(offset) => {
                let &index = offsets.get(&offset).context("missing base offset")?;
                needed_by_offset[index] = true;
            }
            Base::Ref(oid) => {
                ref_bases.insert(oid);
            }
            Base::Full => {}
        }
    }
    let mut hashes = HashMap::with_capacity(ref_bases.len());
    let mut resolved: Vec<Option<Object>> = (0..entries.len()).map(|_| None).collect();
    let mut remaining = entries.len();
    while remaining > 0 {
        let before = remaining;
        for (index, entry) in entries.iter_mut().enumerate() {
            if resolved[index].is_some() {
                continue;
            }
            let keep_by_offset = needed_by_offset[index];
            let next = match entry.base {
                Base::Full => make_object(
                    entry.kind,
                    Cow::Owned(std::mem::take(&mut entry.payload)),
                    keep_by_offset,
                    &ref_bases,
                ),
                base => {
                    let parent = match base {
                        Base::Offset(offset) => offsets.get(&offset),
                        Base::Ref(oid) => hashes.get(&oid),
                        Base::Full => unreachable!(),
                    };
                    let Some(object) = parent.and_then(|&i| resolved[i].as_ref()) else {
                        continue;
                    };
                    let base = object.base_bytes.as_ref().context("missing base object")?;
                    let next = if let Some(guest) = guest.as_deref_mut() {
                        let length = (base.len() as u32).to_le_bytes();
                        guest.with_array("delta", 1, &[&length, base, &entry.payload], |bytes| {
                            Ok(make_object(
                                object.kind,
                                Cow::Borrowed(bytes),
                                keep_by_offset,
                                &ref_bases,
                            ))
                        })?
                    } else {
                        make_object(
                            object.kind,
                            Cow::Owned(rust_delta(base, &entry.payload)?),
                            keep_by_offset,
                            &ref_bases,
                        )
                    };
                    entry.payload = Vec::new();
                    next
                }
            };
            if ref_bases.contains(&next.hash) {
                hashes.insert(next.hash, index);
            }
            resolved[index] = Some(next);
            remaining -= 1;
        }
        ensure!(remaining < before, "pack contains unresolved delta bases");
    }
    Ok(entries
        .iter()
        .zip(resolved)
        .map(|(e, object)| (object.unwrap().hash, e.crc, e.start))
        .collect())
}

fn write_index(mut rows: Vec<(Oid, u32, u32)>, pack_hash: &[u8]) -> Vec<u8> {
    rows.sort_unstable_by_key(|row| (row.0, row.2));
    let mut index = Vec::new();
    index.extend_from_slice(b"\xfftOc\x00\x00\x00\x02");
    let mut offsets = [0_u32; 256];
    for (hash, _, _) in &rows {
        offsets[hash[0] as usize] += 1;
    }
    let mut total = 0_u32;
    for count in offsets {
        total += count;
        index.extend_from_slice(&total.to_be_bytes());
    }
    for (hash, _, _) in &rows {
        index.extend_from_slice(hash);
    }
    for (_, crc, _) in &rows {
        index.extend_from_slice(&crc.to_be_bytes());
    }
    let mut large = Vec::new();
    for (_, _, offset) in rows {
        let offset = if offset < 0x80000000 {
            offset
        } else {
            let slot = 0x80000000 | large.len() as u32;
            large.push(u64::from(offset));
            slot
        };
        index.extend_from_slice(&offset.to_be_bytes());
    }
    for offset in large {
        index.extend_from_slice(&offset.to_be_bytes());
    }
    index.extend_from_slice(pack_hash);
    let checksum = Sha1::digest(&index);
    index.extend_from_slice(&checksum);
    index
}

pub fn run(mut guest: Option<&mut Guest>, output: &Path, inputs: &[&Path]) -> Result<()> {
    let [input] = inputs else {
        bail!("pack study expects one pack file")
    };
    let pack = fs::read(input)?;
    let start = Instant::now();
    let mut entries = read_entries(&pack, guest.as_deref_mut())?;
    let read = start.elapsed();
    let start = Instant::now();
    let resolved = resolve(&mut entries, guest)?;
    let resolve = start.elapsed();
    let index = write_index(resolved, &pack[pack.len() - 20..]);
    fs::write(output, index)?;
    eprintln!(
        "objects={} deltas={} read_ms={:.3} resolve_ms={:.3}",
        entries.len(),
        entries
            .iter()
            .filter(|e| !matches!(e.base, Base::Full))
            .count(),
        read.as_secs_f64() * 1000.0,
        resolve.as_secs_f64() * 1000.0
    );
    Ok(())
}
