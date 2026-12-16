// Compile with the generated Wtime module to use its exact C ABI.
#include "rt_exports.c"
#include <stdio.h>
#include <time.h>

static uint64_t now_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t);
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

int main(void) {
    uint8_t trap = 0;
    WtimeHandle *guest = wtime_aot_new(NULL, NULL, 0, &trap);
    if (!guest) return 1;
    const uint32_t expected[] = {
#ifdef NESTED_BUILDERS
        0, 1, 12, 123, 1234, 12345, 123456, 1234567, 12345678, 123456789, 123456789
#else
        1182283389, 182283389, 12283389, 19, 11, 182283389,
        82283389, 2283389, 9, 1, 182283389
#endif
    };
    unsigned repetitions;
    while (scanf("%u", &repetitions) == 1) {
        uint64_t start = now_ns();
        for (unsigned i = 0; i < repetitions; ++i) {
            for (unsigned mode = 0; mode < 11; ++mode) {
                uint64_t result;
                if (wtime_aot_call_export(guest, (const uint8_t *)"trace", 5,
                                          mode, &result, &trap) ||
                    result != expected[mode]) {
                    fprintf(stderr, "failed mode %u, trap %u\n", mode, trap);
                    return 1;
                }
            }
        }
        printf("%llu\n", (unsigned long long)(now_ns() - start));
        fflush(stdout);
    }
    wtime_aot_drop(guest);
}
