use anyhow::{Result, ensure};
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
        if let Some(by_complaint) = counts.get_mut(borough) {
            if let Some(count) = by_complaint.get_mut(complaint) {
                *count += 1;
            } else {
                by_complaint.insert(complaint.to_vec(), 1);
            }
        } else {
            counts.insert(borough.to_vec(), HashMap::from([(complaint.to_vec(), 1)]));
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

pub fn run(output: &Path, input: &Path, stream: bool) -> Result<()> {
    let groups = if stream {
        rust(File::open(input)?)?
    } else {
        rust(fs::read(input)?.as_slice())?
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
