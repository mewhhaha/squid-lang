namespace squid_bytes;
import support.error;

type Error = squid_error::Error;

struct Reader { data: const u8[:], position: i64 = 0 }
struct Writer { data: u8[>..<]& }

fn remaining(reader: Reader) -> i64 { reader.data.len - reader.position }
fn range(reader: Reader, count: i64) -> bool {
    count >= 0 && reader.position >= 0 && reader.position <= reader.data.len &&
        count <= reader.data.len - reader.position
}
fn read(reader: Reader&, count: i64) -> const u8[:], Error {
    if !range(reader, count) { return reader.data[..0], squid_error::Error.end_of_stream; }
    let start = reader.position;
    reader.position += count;
    return reader.data[start..reader.position], squid_error::Error.none;
}
fn skip(reader: Reader&, count: i64) -> Error {
    if !range(reader, count) { return squid_error::Error.end_of_stream; }
    reader.position += count;
    return squid_error::Error.none;
}
fn read_u8(reader: Reader&) -> u8, Error {
    if !range(reader, 1) { return 0, squid_error::Error.end_of_stream; }
    let value = reader.data[reader.position]; reader.position++;
    return value, squid_error::Error.none;
}
fn read_u16(reader: Reader&) -> u16, Error {
    let bytes, error = read(reader, 2);
    if error != squid_error::Error.none { return 0, error; }
    return bytes[0] as u16 | (bytes[1] as u16 << 8), squid_error::Error.none;
}
fn read_u32(reader: Reader&) -> u32, Error {
    let bytes, error = read(reader, 4);
    if error != squid_error::Error.none { return 0, error; }
    return bytes[0] as u32 | (bytes[1] as u32 << 8) |
        (bytes[2] as u32 << 16) | (bytes[3] as u32 << 24), squid_error::Error.none;
}
fn read_u64(reader: Reader&) -> u64, Error {
    if !range(reader, 8) { return 0, squid_error::Error.end_of_stream; }
    let at = reader.position;
    reader.position += 8;
    return get_u64(reader.data, at), squid_error::Error.none;
}
fn read_uleb32(reader: Reader&) -> u32, Error {
    if !range(reader, 1) { return 0, squid_error::Error.end_of_stream; }
    let start = reader.position;
    let data = reader.data[start..];
    let first = data[0];
    if first < 128 { reader.position++; return first, squid_error::Error.none; }
    if data.len < 2 { return 0, squid_error::Error.end_of_stream; }
    let second = data[1];
    var value = (first & 127) as u32 | ((second & 127) as u32 << 7);
    if second < 128 { reader.position += 2; return value, squid_error::Error.none; }
    if data.len <= 2 { return 0, squid_error::Error.end_of_stream; }
    let b2 = data[2];
    value |= (b2 & 127) as u32 << 14;
    if b2 < 128 { reader.position += 3; return value, squid_error::Error.none; }
    if data.len <= 3 { return 0, squid_error::Error.end_of_stream; }
    let b3 = data[3];
    value |= (b3 & 127) as u32 << 21;
    if b3 < 128 { reader.position += 4; return value, squid_error::Error.none; }
    if data.len <= 4 { return 0, squid_error::Error.end_of_stream; }
    let b4 = data[4];
    if b4 > 15 { return 0, squid_error::Error.overflow; }
    reader.position += 5;
    return value | (b4 as u32 << 28), squid_error::Error.none;
}
fn read_uleb64(reader: Reader&) -> u64, Error {
    if !range(reader, 1) { return 0, squid_error::Error.end_of_stream; }
    let start = reader.position;
    let data = reader.data[start..];
    let first = data[0];
    if first < 128 { reader.position++; return first, squid_error::Error.none; }
    if data.len < 2 { return 0, squid_error::Error.end_of_stream; }
    let second = data[1];
    var value = (first & 127) as u64 | ((second & 127) as u64 << 7);
    if second < 128 { reader.position += 2; return value, squid_error::Error.none; }
    if data.len <= 2 { return 0, squid_error::Error.end_of_stream; }
    let b2 = data[2];
    value |= (b2 & 127) as u64 << 14;
    if b2 < 128 { reader.position += 3; return value, squid_error::Error.none; }
    if data.len <= 3 { return 0, squid_error::Error.end_of_stream; }
    let b3 = data[3];
    value |= (b3 & 127) as u64 << 21;
    if b3 < 128 { reader.position += 4; return value, squid_error::Error.none; }
    if data.len <= 4 { return 0, squid_error::Error.end_of_stream; }
    let b4 = data[4];
    value |= (b4 & 127) as u64 << 28;
    if b4 < 128 { reader.position += 5; return value, squid_error::Error.none; }
    if data.len <= 5 { return 0, squid_error::Error.end_of_stream; }
    let b5 = data[5];
    value |= (b5 & 127) as u64 << 35;
    if b5 < 128 { reader.position += 6; return value, squid_error::Error.none; }
    if data.len <= 6 { return 0, squid_error::Error.end_of_stream; }
    let b6 = data[6];
    value |= (b6 & 127) as u64 << 42;
    if b6 < 128 { reader.position += 7; return value, squid_error::Error.none; }
    if data.len <= 7 { return 0, squid_error::Error.end_of_stream; }
    let b7 = data[7];
    value |= (b7 & 127) as u64 << 49;
    if b7 < 128 { reader.position += 8; return value, squid_error::Error.none; }
    if data.len <= 8 { return 0, squid_error::Error.end_of_stream; }
    let b8 = data[8];
    value |= (b8 & 127) as u64 << 56;
    if b8 < 128 { reader.position += 9; return value, squid_error::Error.none; }
    if data.len <= 9 { return 0, squid_error::Error.end_of_stream; }
    let b9 = data[9];
    if b9 > 1 { return 0, squid_error::Error.overflow; }
    reader.position += 10;
    return value | (b9 as u64 << 63), squid_error::Error.none;
}
fn write_u8(writer: Writer, value: u8) { writer.data.push(value); }
fn write_u16(writer: Writer, value: u16) {
    writer.data.push(value as! u8); writer.data.push((value >> 8) as! u8);
}
fn write_u32(writer: Writer, value: u32) {
    let packed = [value as! u8, (value >> 8) as! u8, (value >> 16) as! u8, (value >> 24) as! u8];
    writer.data.append(packed[..]);
}
fn write_u64(writer: Writer, value: u64) {
    let packed = [value as! u8, (value >> 8) as! u8, (value >> 16) as! u8, (value >> 24) as! u8, (value >> 32) as! u8, (value >> 40) as! u8, (value >> 48) as! u8, (value >> 56) as! u8];
    writer.data.append(packed[..]);
}
inline fn write_uleb32(writer: Writer, var value: u32) {
    if value < 128 { writer.data.push(value as! u8); return; }
    // A fixed literal claims contiguous output space in one append. Write
    // directly into it so the caller needs no temporary packing buffer.
    if value < 16384 {
        let start = writer.data.len;
        writer.data.append("\0\0");
        let digits = writer.data[start..start+2];
        digits[0] = (value as! u8) | 128;
        digits[1] = (value >> 7) as! u8;
        return;
    }
    if value >= (1 as u32 << 28) {
        let start = writer.data.len;
        writer.data.append("\0\0\0\0\0");
        let digits = writer.data[start..start+5];
        digits[0] = (value as! u8) | 128;
        digits[1] = ((value >> 7) as! u8) | 128;
        digits[2] = ((value >> 14) as! u8) | 128;
        digits[3] = ((value >> 21) as! u8) | 128;
        digits[4] = (value >> 28) as! u8;
        return;
    }
    loop {
        let rest = value >> 7;
        let digit = (value & 127) as u8 | (if rest != 0 { 128 as u8 } else { 0 as u8 });
        writer.data.push(digit);
        if rest == 0 { return; }
        value = rest;
    }
}
inline fn write_uleb64(writer: Writer, var value: u64) {
    while value >= 128 {
        writer.data.push((value as! u8) | 128);
        value >>= 7;
    }
    writer.data.push(value as! u8);
}
inline fn write_sleb32(writer: Writer, var value: i32) {
    while (value < -64 || value >= 64) {
        writer.data.push((value as! u8) | 128);
        value >>= 7;
    }
    writer.data.push((value as! u8) & 127);
}
fn write(writer: Writer, bytes: const u8[:]) { writer.data.append(bytes); }
fn write_slice(writer: Writer, bytes: const u8[:]) {
    write_u32(writer, bytes.len as u32); writer.data.append(bytes);
}
fn read_slice(reader: Reader&, maximum: u32) -> const u8[:], Error {
    let count, error = read_u32(reader);
    if error != squid_error::Error.none { return reader.data[..0], error; }
    if count > maximum { return reader.data[..0], squid_error::Error.overflow; }
    return read(reader, count as i64);
}

fn put_u32(bytes: u8[:], at: i64, value: u32) {
    let dest = bytes[at..at+4];
    dest[0] = value as! u8;
    dest[1] = (value >> 8) as! u8;
    dest[2] = (value >> 16) as! u8;
    dest[3] = (value >> 24) as! u8;
}
fn put_u64(bytes: u8[:], at: i64, value: u64) {
    let dest = bytes[at..at+8];
    dest[0] = value as! u8;
    dest[1] = (value >> 8) as! u8;
    dest[2] = (value >> 16) as! u8;
    dest[3] = (value >> 24) as! u8;
    dest[4] = (value >> 32) as! u8;
    dest[5] = (value >> 40) as! u8;
    dest[6] = (value >> 48) as! u8;
    dest[7] = (value >> 56) as! u8;
}
fn get_u32(bytes: const u8[:], at: i64) -> u32 {
    bytes[at] as u32 | (bytes[at + 1] as u32 << 8) |
        (bytes[at + 2] as u32 << 16) | (bytes[at + 3] as u32 << 24)
}
fn get_u64(bytes: const u8[:], at: i64) -> u64 {
    let word = bytes[at..at+8];
    return (word[0] as u64 << 0) |
        (word[1] as u64 << 8) |
        (word[2] as u64 << 16) |
        (word[3] as u64 << 24) |
        (word[4] as u64 << 32) |
        (word[5] as u64 << 40) |
        (word[6] as u64 << 48) |
        (word[7] as u64 << 56);
}
