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
#endif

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
#ifdef __APPLE__
extern __typeof__(squid_goose_main_with_prelude) squid_goose_main_with_prelude
    __asm__("squid_goose_main_with_prelude");
#endif
int32_t squid_run_with_prelude(void) {
#include "prelude_call.inc"
}
#else
#ifdef __APPLE__
extern int32_t squid_goose_main(void) __asm__("squid_goose_main");
#else
extern int32_t squid_goose_main(void);
#endif
int32_t squid_run_with_prelude(void) { return squid_goose_main(); }
#endif
