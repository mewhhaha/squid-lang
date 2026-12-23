// Compile with the generated Wtime module to use its exact C ABI.
#include "rt_exports.c"
#include <stdio.h>
#include <time.h>

static uint64_t invoke_guest(void *guest, const char *name, uint64_t arg) {
    uint64_t result;
    uint8_t trap = 0;
    if (wtime_aot_call_export(guest, name, strlen(name),
                              arg, &result, &trap)) {
        fprintf(stderr, "%s trapped (%u)\n", name, trap);
        exit(1);
    }
    return result;
}

static uint64_t now_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t);
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

int main(int argc, char **argv) {
    const int size_only = argc == 2 && !strcmp(argv[1], "--size-only");
    const int words = argc == 2 && !strcmp(argv[1], "--words");
    const int pipelines = !size_only && !words;
    uint32_t values[65536];
    uint8_t *data = (uint8_t *)values, trap = 0;
    unsigned len;
    if (scanf("%u", &len) != 1 || len > sizeof(values) / sizeof(values[0])) return 1;
    unsigned bytes = len;
    if (words) {
        bytes *= sizeof(values[0]);
        for (unsigned i = 0; i < len; ++i) values[i] = i * 7919u + 0xfffffff0u;
    } else if (pipelines) {
        for (unsigned i = 0; i < len; ++i) data[i] = (uint8_t)(i * 73 + 19);
    }
    void *guest = wtime_aot_new(NULL, NULL, 0, &trap);
    if (!guest) return 1;
    if (!size_only && wtime_aot_bind_ro_memory(guest, 1, data, bytes)) return 1;

    char name[64];
    unsigned count;
    while (scanf("%63s%u", name, &count) == 2) {
        const int owned = pipelines && strncmp(name, "array_", 6) == 0;
        uint64_t result = 0;
        const uint64_t start = now_ns();
        for (unsigned i = 0; i < count; ++i) {
            uint64_t arg = len;
            if (pipelines) invoke_guest(guest, "squid:reset", 0);
            if (owned) {
                arg = invoke_guest(guest, "squid:allocate", (len + 7) & ~3u);
                uint8_t *mem;
                size_t size;
                wtime_aot_mem_data(guest, &mem, &size);
                if (arg > size || size - arg < len + 4) return 1;
                memcpy(mem + arg, &len, 4);
                memcpy(mem + arg + 4, data, len);
            }
            result = invoke_guest(guest, name, arg);
            invoke_guest(guest, "squid:finish_invocation", 0);
        }
        printf("%u %llu\n", (unsigned)result, (unsigned long long)(now_ns() - start));
        fflush(stdout);
    }
    wtime_aot_drop(guest);
}
