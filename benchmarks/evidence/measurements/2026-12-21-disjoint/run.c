// Linux x64 wtime AOT. Keep library loading and instance creation outside timing.
#include <assert.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>

typedef struct {
    void *lib, *instance;
    int32_t (*call)(void *, const uint8_t *, size_t, uint64_t, uint64_t *, uint8_t *);
    void (*drop)(void *);
} Guest;

static Guest load(const char *path) {
    Guest g = {0};
    g.lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    assert(g.lib);
    void *(*create)(void *, void *, uint64_t, uint8_t *) = dlsym(g.lib, "wtime_aot_new");
    g.call = dlsym(g.lib, "wtime_aot_call_export");
    g.drop = dlsym(g.lib, "wtime_aot_drop");
    assert(create && g.call && g.drop);
    uint8_t trap = 0;
    g.instance = create(NULL, NULL, 0, &trap);
    assert(g.instance && !trap);
    return g;
}

static double batch(Guest g, unsigned n, unsigned count) {
    uint64_t expected = (5 * n * n + 3 * n) / 2;
    struct timespec start, end;
    clock_gettime(CLOCK_MONOTONIC, &start);
    for (unsigned i = 0; i < count; i++) {
        uint8_t trap = 0;
        uint64_t result = 0;
        int rc = g.call(g.instance, (const uint8_t *)"run", 3, n, &result, &trap);
        assert(!rc && !trap && result == expected);
        rc = g.call(g.instance, (const uint8_t *)"squid:finish_invocation", 23, 0, &result, &trap);
        assert(!rc && !trap && result == 0);
    }
    clock_gettime(CLOCK_MONOTONIC, &end);
    return ((end.tv_sec - start.tv_sec) * 1e6 + (end.tv_nsec - start.tv_nsec) / 1e3) / count;
}

int main(int argc, char **argv) {
    assert(argc == 4);
    Guest guests[3];
    for (int i = 0; i < 3; i++) {
        guests[i] = load(argv[i + 1]);
        batch(guests[i], 0, 1);
        batch(guests[i], 1, 1);
        batch(guests[i], 17, 1);
        batch(guests[i], 1024, 8);
    }
    int order[][3] = {{0,1,2}, {2,1,0}, {1,2,0}, {0,2,1}, {2,0,1}, {1,0,2}};
    for (int round = 0; round < 30; round++) {
        double us[3];
        for (int j = 0; j < 3; j++) {
            int k = order[round % 6][j];
            us[k] = batch(guests[k], 1024, 64);
        }
        printf("%d,%.3f,%.3f,%.3f\n", round, us[0], us[1], us[2]);
    }
    for (int i = 0; i < 3; i++) {
        guests[i].drop(guests[i].instance);
        dlclose(guests[i].lib);
    }
}
