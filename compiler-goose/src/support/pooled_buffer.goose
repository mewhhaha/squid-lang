// The run owns capacity; items names only its initialized prefix.
namespace squid_support_pooled_buffer;
import std;
import support.error;
type Error = squid_error::Error;
struct Buffer<T> { storage: T[:] = default<T[:]>(), items: T[:] = default<T[:]>() }
fn ensure<T,B>(buffer: B&,minimum: i64,pool: T[>..]&) -> Error {
    if minimum <= buffer.storage.len { return squid_error::Error.none; } if minimum > 0x5555555555555540 { return squid_error::Error.out_of_memory; }
    let capacity = max(8,minimum + minimum / 2); let length = buffer.items.len;
    let replacement = pool.realloc_slice(buffer.storage,capacity);
    buffer.storage = replacement; buffer.items = replacement[..length]; return squid_error::Error.none;
}
fn ensureExact<T,B>(buffer: B&,minimum: i64,pool: T[>..]&) -> Error {
    if minimum <= buffer.storage.len { return squid_error::Error.none; } if minimum > 0x5555555555555540 { return squid_error::Error.out_of_memory; }
    let length = buffer.items.len;
    let replacement = pool.realloc_slice(buffer.storage,minimum);
    buffer.storage = replacement; buffer.items = replacement[..length]; return squid_error::Error.none;
}
inline fn push<T,B>(buffer: B&,value: T,pool: T[>..]&) -> Error {
    let length = buffer.items.len;
    if length >= buffer.storage.len {
        let error = ensure(buffer,length + 1,pool);
        if error != squid_error::Error.none { return error; }
    }
    buffer.storage[length] = value;
    buffer.items = buffer.storage[..length + 1];
    return squid_error::Error.none;
}
fn append<T,B>(buffer: B&,values: const T[:],pool: T[>..]&) -> Error { let length = buffer.items.len; if values.len > 0x7fffffffffffffff - length { return squid_error::Error.out_of_memory; } let error = ensure(buffer,length + values.len,pool); if error != squid_error::Error.none { return error; } if values.len != 0 { buffer.storage[length..length + values.len].move_from(values); } buffer.items = buffer.storage[..length + values.len]; return squid_error::Error.none; }
inline fn resize<B>(buffer: B&,length: i64) { assert(length >= 0 && length <= buffer.items.len); buffer.items = buffer.storage[..length]; }
inline fn clear<B>(buffer: B&) { buffer.items = buffer.storage[..0]; }
fn deinit<T,B>(buffer: B&,pool: T[>..]&) { if buffer.storage.len != 0 { pool.free_slice(buffer.storage); } buffer.storage = default<T[:]>(); buffer.items = default<T[:]>(); }

// Parser and checker buffers retain their first error and expose the initialized length.
fn ensureChecked<T,B>(buffer: B&, minimum: i64, pool: T[>..]&) -> Error {
    if buffer.failure == squid_error::Error.none { buffer.failure = ensure(buffer, minimum, pool); }
    return buffer.failure;
}

fn ensureExactChecked<T,B>(buffer: B&, minimum: i64, pool: T[>..]&) -> Error {
    if buffer.failure == squid_error::Error.none { buffer.failure = ensureExact(buffer, minimum, pool); }
    return buffer.failure;
}

fn pushChecked<T,B>(buffer: B&, value: T, pool: T[>..]&) {
    if buffer.failure != squid_error::Error.none { return; }
    buffer.failure = push(buffer, value, pool);
    buffer.len = buffer.items.len;
}

fn appendChecked<T,B>(buffer: B&, values: const T[:], pool: T[>..]&) {
    if buffer.failure != squid_error::Error.none { return; }
    buffer.failure = append(buffer, values, pool);
    buffer.len = buffer.items.len;
}

fn resizeFill<T,B>(buffer: B&, length: i64, value: T) {
    if length <= buffer.len { buffer.resize(length); return; }
    if buffer.ensure(length) != squid_error::Error.none { return; }
    for index in buffer.len..length { buffer.storage[index] = value; }
    buffer.items = buffer.storage[..length];
    buffer.len = length;
}
