// Linux x64, linked against one checked wtime AOT library per executable.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

typedef int32_t (*callback)(void *, void *, uint32_t, uint64_t, uint64_t, uint64_t *);
extern void *wtime_aot_new(void *, callback, uint64_t, uint8_t *);
extern int32_t wtime_aot_call_finish_invocation(void *, uint32_t *, uint8_t *);
extern void wtime_aot_drop(void *);
extern int32_t wtime_aot_call_export(void *, const char *, size_t, uint64_t, uint64_t *, uint8_t *);
extern void wtime_aot_mem_data(void *, uint8_t **, size_t *);

static uint64_t now(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)) abort();
    return ts.tv_sec * 1000000000ull + ts.tv_nsec;
}

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    unsigned rows = strtoul(argv[1], NULL, 10);
    uint8_t trap = 0, *memory;
    uint64_t result = 0;
    size_t size;
    void *guest = wtime_aot_new(NULL, NULL, 0, &trap);
    if (!guest) return 1;
    uint64_t start = now();
    int status = wtime_aot_call_export(guest, "run", 3, rows, &result, &trap);
    uint64_t elapsed = now() - start;
    wtime_aot_mem_data(guest, &memory, &size);
    // VmHWM starts at exec, excluding the parent Python process.
    FILE *f = fopen("/proc/self/status", "r");
    if (!f) return 1;
    char line[256];
    unsigned peak = 0;
    while (fgets(line, sizeof line, f))
        if (sscanf(line, "VmHWM: %u", &peak) == 1) break;
    fclose(f);
    if (!peak || (!!status != !!trap)) return 1;
    uint64_t warm = 0;
    if (!status) {
        uint32_t released;
        uint64_t next;
        const int repeats = 8;
        start = now();
        for (int i = 0; i < repeats; i++) {
            if (wtime_aot_call_finish_invocation(guest, &released, &trap) ||
                wtime_aot_call_export(guest, "run", 3, rows, &next, &trap) ||
                next != result) return 1;
        }
        warm = (now() - start) / repeats;
    }
    printf("%u %u %zu %u %llu %llu\n", status ? trap : 0, (unsigned)result,
           size / 65536, peak, (unsigned long long)elapsed, (unsigned long long)warm);
    wtime_aot_drop(guest);
    return 0;
}
