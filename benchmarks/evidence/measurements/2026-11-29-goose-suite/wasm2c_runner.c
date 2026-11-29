#include "control.h"
#include <inttypes.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    w2c_control instance;
    wasm_rt_init();
    wasm2c_control_instantiate(&instance);
    uint32_t address = w2c_control_bench(&instance, 0);
    wasm_rt_memory_t *memory = w2c_control_squid0x3Amemory(&instance);
    uint32_t words;
    if ((uint64_t)address + sizeof(words) > memory->size) return 1;
    memcpy(&words, memory->data + address, sizeof(words));
    if (words % 3 || (uint64_t)address + 4 + (uint64_t)words * 4 > memory->size) return 1;
    for (uint32_t i = 0; i < words; i += 3) {
        uint32_t fields[3];
        memcpy(fields, memory->data + address + 4 + 4 * i, sizeof(fields));
        uint64_t value = ((uint64_t)fields[2] << 32) | fields[1];
        switch (fields[0]) {
            case 0: printf("%" PRIu64 "\n", value); break;
            case 1: printf("%" PRId64 "\n", (int64_t)value); break;
            case 2: printf("%" PRIu32 "\n", fields[1]); break;
            default: return 1;
        }
    }
    w2c_control_squid0x3Afinish_invocation(&instance);
    wasm2c_control_free(&instance);
    wasm_rt_free();
    return 0;
}
