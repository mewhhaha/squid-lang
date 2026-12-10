#include <stdbool.h>
#include <stdint.h>
#include <string.h>

/* The bootstrap link has no prelude. The final link includes bytes produced by
 * that very compiler, so the native packet layout always matches the reader. */
#ifdef SQUID_PRELUDE_DATA
#include "prelude_data.h"
#else
static const unsigned char source[] = "";
static const unsigned char image[] = "";
#endif

bool squid_standard_prelude(const unsigned char *data, uint64_t size) {
    return size == sizeof(source) - 1 && memcmp(data, source, size) == 0;
}
int64_t squid_prelude_image_size(void) { return sizeof(image) - 1; }
void squid_prelude_image_copy(unsigned char *out) { memcpy(out, image, sizeof(image) - 1); }
