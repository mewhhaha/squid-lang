#include <stdint.h>
#include <stdlib.h>
#include "allocation_observer.h"
#if defined(_WIN32)
#include <io.h>
#else
#include <unistd.h>
#include <sys/resource.h>
#endif

/* Build the Goose source as a C-host library (--header). The generated header
 * exports this fixed scalar entry; no compiler algorithm crosses this shim. */
extern void goose_init(int argc, char **argv);
#if defined(__APPLE__)
extern int32_t squid_goose_main(void) __asm__("squid_goose_main");
#else
extern int32_t squid_goose_main(void);
#endif
extern void squid_platform_entry_init(int argc, char **argv);

static void allocation_failed(int kind, uint64_t bytes) {
    (void)kind;
    (void)bytes;
    static const char message[] = "squidc: out_of_memory\n";
#if defined(_WIN32)
    (void)_write(2, message, (unsigned)(sizeof message - 1));
    _Exit(125);
#else
    (void)write(STDERR_FILENO, message, sizeof message - 1);
    _exit(125);
#endif
}

int main(int argc, char **argv) {
    /* Native inference uses deep ordinary C recursion. Raising the main
     * thread limit preserves demand-committed stack pages without introducing
     * a Goose thread entry that reaches non-flat compiler metadata. */
#if !defined(_WIN32)
    struct rlimit stack;
    if (getrlimit(RLIMIT_STACK, &stack) == 0) {
        rlim_t wanted = (rlim_t)1 << 30;
        if (stack.rlim_max != RLIM_INFINITY && wanted > stack.rlim_max)
            wanted = stack.rlim_max;
        if (stack.rlim_cur != RLIM_INFINITY && wanted > stack.rlim_cur) {
            stack.rlim_cur = wanted;
            (void)setrlimit(RLIMIT_STACK, &stack);
        }
    }
#endif
    squid_platform_entry_init(argc, argv);
    squid_allocation_observer_install(allocation_failed);
    goose_init(argc, argv);
    return squid_goose_main();
}
