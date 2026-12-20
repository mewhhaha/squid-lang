#include <stdbool.h>
#include <stdint.h>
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
