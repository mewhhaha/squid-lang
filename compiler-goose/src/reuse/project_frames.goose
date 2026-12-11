// Original module identity retained for the protocol mapping; implementation is Goose.
namespace squid_reuse_project_frames;
namespace err = squid_error;
import support.bytes;
import support.error;
import support.io;

type Error = err::Error;
let max_frame_bytes: i64 = 67108864;
let max_metadata_bytes: i64 = 16777216;
let max_revision: u64 = 9007199254740991;

struct RequestFrame { bytes: const u8[:], metadata_length: i64 }
fn metadata(frame: RequestFrame) -> const u8[:] { frame.bytes[..frame.metadata_length] }
fn payload(frame: RequestFrame) -> const u8[:] { frame.bytes[frame.metadata_length..] }
fn checkLengths(metadata: i64, payload: i64) -> Error {
    if metadata <= 0 || metadata > max_metadata_bytes || payload < 0 ||
        payload > max_frame_bytes - 8 - metadata { return Error.frame_too_large; }
    return Error.none;
}
fn readRequestFrame(reader: squid_io::Reader, bytes: u8[>..]&) -> RequestFrame, bool, Error {
    var header: u8[8] = default<u8[8]>();
    let count, error = squid_io::read_short(reader, header);
    if error != Error.none { return RequestFrame { bytes[..0], 0 , ..}, false, error; }
    if count == 0 { return RequestFrame { bytes[..0], 0 , ..}, false, Error.none; }
    if count != 8 { return RequestFrame { bytes[..0], 0 , ..}, false, Error.truncated_frame; }
    let metadata = squid_bytes::get_u32(header, 0) as i64;
    let payload = squid_bytes::get_u32(header, 4) as i64;
    let checked = checkLengths(metadata, payload);
    if checked != Error.none { return RequestFrame { bytes[..0], 0 , ..}, false, checked; }
    // Retain the high-water allocation; only this frame prefix is live.
    let length=metadata+payload;if bytes.len<length {let zeros:u8[4096]=[0;4096];while bytes.len<length {let count=min(length-bytes.len,zeros.len);bytes.append(zeros[..count]);}}
    let read = squid_io::read_all(reader, bytes[..length]);
    if read != Error.none {
        if read == Error.end_of_stream { return RequestFrame { bytes[..0], 0 , ..}, false, Error.truncated_frame; }
        return RequestFrame { bytes[..0], 0 , ..}, false, read;
    }
    return RequestFrame { bytes[..length], metadata , ..}, true, Error.none;
}
fn writeParts(writer: squid_io::Writer, metadata: const u8[:], parts: const u8[:][:]) -> Error {
    var size: i64 = 0;
    for part in parts {
        if part.len > 9223372036854775807 - size { return Error.frame_too_large; }
        size += part.len;
    }
    let checked = checkLengths(metadata.len, size);
    if checked != Error.none { return checked; }
    var header: u8[8] = default<u8[8]>();
    squid_bytes::put_u32(header, 0, metadata.len as u32);
    squid_bytes::put_u32(header, 4, size as u32);
    let first = squid_io::write_all(writer, header); if first != Error.none { return first; }
    let second = squid_io::write_all(writer, metadata); if second != Error.none { return second; }
    for part in parts {
        let error = squid_io::write_all(writer, part); if error != Error.none { return error; }
    }
    return squid_io::flush(writer);
}
fn write(writer: squid_io::Writer, metadata: const u8[:], payload: const u8[:]) -> Error {
    let parts = [payload];
    return writeParts(writer, metadata, parts);
}
