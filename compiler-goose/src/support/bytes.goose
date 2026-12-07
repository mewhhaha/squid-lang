namespace squid_bytes;

struct Writer { data: u8[>..<]& }

inline fn write_u8(writer: Writer, value: u8) { writer.data.push(value); }
inline fn write_u16(writer: Writer, value: u16) {
    writer.data.push(value as! u8); writer.data.push((value >> 8) as! u8);
}
inline fn write_u32(writer: Writer, value: u32) {
    let packed = [value as! u8, (value >> 8) as! u8, (value >> 16) as! u8, (value >> 24) as! u8];
    writer.data.append(packed[..]);
}
inline fn write_u64(writer: Writer, value: u64) {
    let packed = [value as! u8, (value >> 8) as! u8, (value >> 16) as! u8, (value >> 24) as! u8, (value >> 32) as! u8, (value >> 40) as! u8, (value >> 48) as! u8, (value >> 56) as! u8];
    writer.data.append(packed[..]);
}
inline fn write_uleb64(writer: Writer, var value: u64) {
    while value >= 128 {
        writer.data.push((value as! u8) | 128);
        value >>= 7;
    }
    writer.data.push(value as! u8);
}
inline fn write(writer: Writer, bytes: const u8[:]) { writer.data.append(bytes); }

inline fn put_u32(bytes: u8[:], at: i64, value: u32) {
    let dest = bytes[at..at+4];
    dest[0] = value as! u8;
    dest[1] = (value >> 8) as! u8;
    dest[2] = (value >> 16) as! u8;
    dest[3] = (value >> 24) as! u8;
}
inline fn put_u64(bytes: u8[:], at: i64, value: u64) {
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
inline fn get_u16(bytes: const u8[:], at: i64) -> u16 {
    let word = bytes[at..at+2];
    return (word[0] as u16) | ((word[1] as u16) << 8);
}
inline fn get_u32(bytes: const u8[:], at: i64) -> u32 {
    let word = bytes[at..at+4];
    return (word[0] as u32) |
        (word[1] as u32 << 8) |
        (word[2] as u32 << 16) |
        (word[3] as u32 << 24);
}
inline fn get_u64(bytes: const u8[:], at: i64) -> u64 {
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
