#ifdef __APPLE__
#include <math.h>
/* goosew v2026.4-8 emits __asm__("name") without Mach-O's leading '_' prefix
 * for Goose `extern fn` declarations. Provide thin tail-call shims under the
 * unprefixed symbol names so Apple ld64 resolves every stdlib libm call. */
#define SQUID_DARWIN_LIBM_D1(name) \
    double squid_darwin_libm_##name(double x) __asm__(#name); \
    double squid_darwin_libm_##name(double x) { return name(x); }
#define SQUID_DARWIN_LIBM_F1(name) \
    float squid_darwin_libm_##name(float x) __asm__(#name); \
    float squid_darwin_libm_##name(float x) { return name(x); }
#define SQUID_DARWIN_LIBM_D2(name) \
    double squid_darwin_libm_##name(double x, double y) __asm__(#name); \
    double squid_darwin_libm_##name(double x, double y) { return name(x, y); }
#define SQUID_DARWIN_LIBM_F2(name) \
    float squid_darwin_libm_##name(float x, float y) __asm__(#name); \
    float squid_darwin_libm_##name(float x, float y) { return name(x, y); }

SQUID_DARWIN_LIBM_D1(acosh)
SQUID_DARWIN_LIBM_D1(asinh)
SQUID_DARWIN_LIBM_D1(atanh)
SQUID_DARWIN_LIBM_D1(ceil)
SQUID_DARWIN_LIBM_F1(ceilf)
SQUID_DARWIN_LIBM_D1(exp2)
SQUID_DARWIN_LIBM_D1(floor)
SQUID_DARWIN_LIBM_F1(floorf)
SQUID_DARWIN_LIBM_D1(round)
SQUID_DARWIN_LIBM_F1(roundf)
SQUID_DARWIN_LIBM_D1(sinh)
SQUID_DARWIN_LIBM_D1(tanh)
SQUID_DARWIN_LIBM_D1(trunc)
SQUID_DARWIN_LIBM_F1(truncf)
SQUID_DARWIN_LIBM_D2(copysign)
SQUID_DARWIN_LIBM_F2(copysignf)
#else
typedef int squid_darwin_extern_shims_unused;
#endif
