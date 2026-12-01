use crate::aot::with_byte_stream;
use anyhow::{Context, Result, ensure};
use std::collections::{BTreeMap, HashMap};
use std::fs::{self, File};
use std::io::Read;
use std::path::Path;

type Groups = BTreeMap<(Vec<u8>, Vec<u8>), u64>;

fn rust(input: impl Read) -> Result<Groups> {
    let mut reader = csv::Reader::from_reader(input);
    ensure!(
        reader
            .byte_headers()?
            .iter()
            .eq([b"agency".as_slice(), b"borough", b"complaint_type"]),
        "expected the agency, borough, complaint_type projection"
    );
    let mut row = csv::ByteRecord::new();
    let mut counts = HashMap::<Vec<u8>, HashMap<Vec<u8>, u64>>::new();
    while reader.read_byte_record(&mut row)? {
        let (agency, borough, complaint) = (&row[0], &row[1], &row[2]);
        if agency != b"NYPD" || borough.is_empty() || complaint.is_empty() {
            continue;
        }
        // Borrow existing keys. Allocate owned strings only on insertion.
        if !counts.contains_key(borough) {
            counts.insert(borough.to_vec(), HashMap::new());
        }
        let by_complaint = counts.get_mut(borough).unwrap();
        if let Some(count) = by_complaint.get_mut(complaint) {
            *count += 1;
        } else {
            by_complaint.insert(complaint.to_vec(), 1);
        }
    }
    Ok(counts
        .into_iter()
        .flat_map(|(borough, groups)| {
            groups
                .into_iter()
                .map(move |(kind, count)| ((borough.clone(), kind), count))
        })
        .collect())
}

fn decode_groups(mut records: &[u8]) -> Result<Groups> {
    let mut groups = Groups::new();
    while !records.is_empty() {
        let read = |at| -> Result<u32> {
            Ok(u32::from_le_bytes(
                records
                    .get(at..at + 4)
                    .context("short group header")?
                    .try_into()?,
            ))
        };
        let borough = read(0)? as usize;
        let kind = read(4)? as usize;
        let count = u64::from(read(8)?);
        let end = 12 + borough + kind;
        let keys = records.get(12..end).context("short group keys")?;
        ensure!(
            groups
                .insert((keys[..borough].to_vec(), keys[borough..].to_vec()), count)
                .is_none(),
            "duplicate group"
        );
        records = &records[end..];
    }
    Ok(groups)
}

pub fn run(module: Option<&Path>, output: &Path, inputs: &[&Path], stream: bool) -> Result<()> {
    let [input] = inputs else {
        anyhow::bail!("CSV study expects one input file")
    };
    let groups = match module {
        Some(module) => {
            with_byte_stream(module, "stream_counts", File::open(input)?, decode_groups)?
        }
        None if stream => rust(File::open(input)?)?,
        None => rust(fs::read(input)?.as_slice())?,
    };
    let mut writer = csv::Writer::from_path(output)?;
    writer.write_record(["borough", "complaint_type", "requests"])?;
    for ((borough, kind), count) in groups {
        writer.write_record([
            borough.as_slice(),
            kind.as_slice(),
            count.to_string().as_bytes(),
        ])?;
    }
    writer.flush()?;
    Ok(())
}
