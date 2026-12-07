namespace squid_io;
import support.native;
import support.error;

type Error = squid_error::Error;
struct Reader { fd: i32 }
struct Writer { fd: i32 }

fn read_short(reader: Reader, out: u8[:]) -> i64, Error {
    var used: i64 = 0;
    while used < out.len {
        let count = squid_native::read(reader.fd, out[used], (out.len - used) as u64);
        if count < 0 { return used, squid_error::Error.io; }
        if count == 0 { return used, squid_error::Error.none; }
        used += count;
    }
    return used, squid_error::Error.none;
}
fn read_all(reader: Reader, out: u8[:]) -> Error {
    let count, error = read_short(reader, out);
    if error != squid_error::Error.none { return error; }
    if count != out.len { return squid_error::Error.end_of_stream; }
    return squid_error::Error.none;
}
fn write_all(writer: Writer, bytes: const u8[:]) -> Error {
    var used: i64 = 0;
    while used < bytes.len {
        let count = squid_native::write(writer.fd, bytes[used], (bytes.len - used) as u64);
        if count <= 0 { return squid_error::Error.io; }
        used += count;
    }
    return squid_error::Error.none;
}
fn flush(writer: Writer) -> Error { return squid_error::Error.none; }
fn writeAll(writer:Writer&,bytes:const u8[:])->Error {return write_all(writer,bytes);}

fn write_file(path: const u8[:], bytes: const u8[:]) -> Error {
    var terminated: u8[>..] = []; terminated.append(path); terminated.push(0);
    let fd = squid_native::open_write(terminated[0], false);
    if fd < 0 { return squid_error::Error.io; }
    let error = write_all(Writer { fd , ..}, bytes);
    let closed = squid_native::close(fd);
    if error != squid_error::Error.none { return error; }
    if closed < 0 { return squid_error::Error.io; }
    return squid_error::Error.none;
}
