#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

extern int32_t squid_open_regular_sized(const uint8_t *, uint64_t, int64_t *);
extern int64_t squid_read(int32_t, uint8_t *, uint64_t);
extern int32_t squid_close(int32_t);

/* The bootstrap link has no prelude. The final link includes bytes produced by
 * that very compiler, so the native packet layout always matches the reader. */
#ifdef SQUID_PRELUDE_DATA
#include "prelude_data.h"
#else
static const unsigned char source[] = "";
static const unsigned char image[] = "";
static const unsigned char standard[] = "";
static const uint64_t worker_names = 0;
static const unsigned char worker_symbols[] = "";
static const unsigned char worker_interface[] = "";
static const unsigned char worker_core[] = "";
#endif

uint64_t squid_standard_image(uint64_t *size) {
    *size = sizeof(standard) - 1;
    return (uintptr_t)standard;
}

/* Each module of the standard library is one LZ4 block. Only the bootstrap
 * packs, so the shipped compiler carries the reader alone. The reader trusts
 * its input: these bytes come from the build, never from a file. */
#ifndef SQUID_PRELUDE_DATA
static uint32_t read32(const uint8_t *at) {
    uint32_t value;
    memcpy(&value, at, 4);
    return value;
}
static uint8_t *write_length(uint8_t *to, size_t rest) {
    for (; rest >= 255; rest -= 255) *to++ = 255;
    *to++ = (uint8_t)rest;
    return to;
}
static uint8_t *write_literals(uint8_t *to, const uint8_t *from, size_t count, size_t match) {
    *to++ = (uint8_t)((count < 15 ? count : 15) << 4 | (match < 15 ? match : 15));
    if (count >= 15) to = write_length(to, count - 15);
    memcpy(to, from, count);
    return to + count;
}
uint64_t squid_standard_pack(const uint8_t *from, uint64_t size, uint8_t *out) {
    enum { hash_bits = 16, window = 65535, tries = 256, good = 2048 };
    static int64_t heads[1 << hash_bits];
    int64_t *previous = malloc((size + 1) * sizeof *previous);
    if (!previous) return 0;
    memset(heads, -1, sizeof heads);
    uint8_t *to = out;
    size_t at = 0, literals = 0;
#define SLOT(at) ((read32(from + (at)) * 2654435761u) >> (32 - hash_bits))
    /* LZ4 ends with literals and starts no match in the last twelve bytes. */
    while (at + 12 < size) {
        size_t length = 0, distance = 0, limit = size - 5 - at;
        int64_t candidate = heads[SLOT(at)];
        for (int n = tries; candidate >= 0 && at - (size_t)candidate <= window && n; n--) {
            size_t same = 0;
            while (same < limit && from[at + same] == from[candidate + same]) same++;
            if (same > length) { length = same; distance = at - (size_t)candidate; }
            if (length > good) break;
            candidate = previous[candidate];
        }
        size_t next = at + (length < 4 ? 1 : length);
        if (length >= 4) {
            to = write_literals(to, from + literals, at - literals, length - 4);
            *to++ = (uint8_t)distance;
            *to++ = (uint8_t)(distance >> 8);
            if (length >= 19) to = write_length(to, length - 19);
            literals = next;
        }
        for (; at < next; at++) {
            uint32_t slot = SLOT(at);
            previous[at] = heads[slot];
            heads[slot] = (int64_t)at;
        }
    }
#undef SLOT
    to = write_literals(to, from + literals, size - literals, 0);
    free(previous);
    return (uint64_t)(to - out);
}
#else
uint64_t squid_standard_pack(const uint8_t *from, uint64_t size, uint8_t *out) {
    (void)from; (void)size; (void)out;
    return 0;
}
#endif

static size_t read_length(const uint8_t **from, size_t length) {
    if (length < 15) return length;
    uint8_t more;
    do { more = *(*from)++; length += more; } while (more == 255);
    return length;
}
/* Returns the unpacked bytes as a handle for copy_library. */
uint64_t squid_standard_unpack(uint64_t offset, uint8_t *to, uint64_t size) {
    const uint8_t *from = standard + offset, *end = to + size;
    const uint64_t handle = (uintptr_t)to;
    for (;;) {
        uint8_t token = *from++;
        size_t count = read_length(&from, token >> 4);
        /* Short copies of a fixed size are cheaper than a call. */
        if (count <= 16 && end - to >= 16) memcpy(to, from, 16);
        else memcpy(to, from, count);
        to += count;
        from += count;
        if (to == end) return handle;
        size_t distance = from[0] | (size_t)from[1] << 8;
        from += 2;
        count = read_length(&from, token & 15) + 4;
        const uint8_t *match = to - distance;
        if (distance >= 16 && (size_t)(end - to) >= count + 16) {
            for (size_t done = 0; done < count; done += 16) memcpy(to + done, match + done, 16);
        } else {
            for (size_t done = 0; done < count; done++) to[done] = match[done];
        }
        to += count;
    }
}

bool squid_standard_prelude_source(const uint8_t *bytes, uint64_t len) {
    return len && len == sizeof(source) - 1 && !memcmp(bytes, source, len);
}

uint64_t squid_worker_prelude_names(void) { return worker_names; }

bool squid_worker_prelude_matches(const uint8_t *bytes, uint64_t len) {
    return len && len == sizeof(worker_symbols) - 1 && !memcmp(bytes, worker_symbols, len);
}

extern bool squid_persist_publish(uint64_t, uint32_t, uint32_t, const uint8_t *, uint64_t);
bool squid_publish_worker_prelude(uint64_t handle) {
    return worker_names &&
           squid_persist_publish(handle, 1, 1, worker_interface, sizeof(worker_interface) - 1) &&
           squid_persist_publish(handle, 1, 2, worker_core, sizeof(worker_core) - 1);
}

int64_t squid_worker_prelude_interface_size(void) {
    return worker_names ? (int64_t)(sizeof(worker_interface) - 1) : 0;
}
bool squid_worker_prelude_interface_copy(uint8_t *dst, uint64_t len) {
    if (!worker_names || len != sizeof(worker_interface) - 1) return false;
    memcpy(dst, worker_interface, (size_t)len);
    return true;
}
int64_t squid_worker_prelude_core_size(void) {
    return worker_names ? (int64_t)(sizeof(worker_core) - 1) : 0;
}
bool squid_worker_prelude_core_copy(uint8_t *dst, uint64_t len) {
    if (!worker_names || len != sizeof(worker_core) - 1) return false;
    memcpy(dst, worker_core, (size_t)len);
    return true;
}

bool squid_standard_prelude_file(const uint8_t *path, uint64_t path_len,
                                 uint64_t maximum, uint32_t *size_out) {
    const size_t expected = sizeof(source) - 1;
    char name[4096];
    if (!expected || expected > maximum || expected > UINT32_MAX ||
        !path_len || path_len >= sizeof(name) || memchr(path, 0, path_len))
        return false;
    memcpy(name, path, path_len);
    name[path_len] = 0;
    int64_t size = 0;
    int fd = squid_open_regular_sized((const uint8_t *)name, maximum, &size);
    if (fd < 0) return false;
    uint8_t chunk[8192];
    bool match = size == (int64_t)expected;
    for (size_t offset = 0; match && offset < expected;) {
        size_t remain = expected - offset;
        int64_t n = squid_read(fd, chunk, remain < sizeof(chunk) ? remain : sizeof(chunk));
        match = n > 0 && !memcmp(chunk, source + offset, (size_t)n);
        if (match) offset += (size_t)n;
    }
    match = match && squid_read(fd, chunk, 1) == 0;
    squid_close(fd);
    if (match) {
        uint32_t size32 = (uint32_t)expected;
        memcpy(size_out, &size32, sizeof(size32));
    }
    return match;
}

int64_t squid_prelude_image_size(void) { return sizeof(image) - 1; }

#ifdef SQUID_PRELUDE_DATA
#include "squid_goose.h"
int32_t squid_run_with_prelude(void) {
#include "prelude_call.inc"
}
#else
extern int32_t squid_goose_main(void);
int32_t squid_run_with_prelude(void) { return squid_goose_main(); }
#endif
