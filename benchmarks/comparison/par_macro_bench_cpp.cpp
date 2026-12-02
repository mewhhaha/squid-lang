// Native reference for par_macro_bench.sq. Run through run_par_macro.py.
#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <memory>
#include <mutex>
#include <numeric>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

// The Squid baseline uses separate Wasm floating-point instructions.
#pragma clang fp contract(off)

namespace {
constexpr size_t chunks_per_job = 32;

struct Job {
    void *context;
    void (*run)(void *, size_t);
    size_t chunks;
    std::atomic<size_t> next{0};

    void drain() noexcept {
        for (;;) {
            size_t chunk = next.fetch_add(1, std::memory_order_relaxed);
            if (chunk >= chunks) {
                return;
            }
            run(context, chunk);
        }
    }
};

class Pool {
public:
    explicit Pool(size_t threads) {
        workers.reserve(threads - 1);
        try {
            for (size_t i = 1; i < threads; ++i) {
                workers.emplace_back([this] { worker(); });
            }
        } catch (...) {
            shutdown();
            throw;
        }
    }

    ~Pool() { shutdown(); }

    template<class Fn>
    void run_chunks(size_t len, Fn fn) {
        size_t chunks = std::min(len, chunks_per_job);
        auto run = [&](size_t k) { fn(k, k * len / chunks, (k + 1) * len / chunks); };
        Job job{
            &run,
            [](void *context, size_t k) { (*static_cast<decltype(run) *>(context))(k); },
            chunks,
        };
        if (workers.empty() || chunks <= 1) {
            job.drain();
            return;
        }

        {
            std::lock_guard lock(mutex);
            active = &job;
            completed = 0;
            ++epoch;
            work.notify_all();
        }
        job.drain();
        std::unique_lock lock(mutex);
        done.wait(lock, [&] { return completed == workers.size(); });
        active = nullptr;
    }

    template<class Fn>
    uint64_t sum(size_t len, Fn fn) {
        std::array<uint64_t, chunks_per_job> partials{};
        run_chunks(len, [&](size_t k, size_t start, size_t end) {
            uint64_t sum = 0;
            for (size_t i = start; i < end; ++i) {
                sum += fn(i);
            }
            partials[k] = sum;
        });
        return std::accumulate(partials.begin(), partials.end(), uint64_t{0});
    }

private:
    void worker() {
        size_t seen = 0;
        std::unique_lock lock(mutex);
        for (;;) {
            work.wait(lock, [&] { return stop || epoch != seen; });
            if (stop) {
                return;
            }
            seen = epoch;
            Job *job = active;
            lock.unlock();
            job->drain();
            lock.lock();
            if (++completed == workers.size()) {
                done.notify_one();
            }
        }
    }

    void shutdown() {
        {
            std::lock_guard lock(mutex);
            stop = true;
            work.notify_all();
        }
        for (auto &worker : workers) {
            worker.join();
        }
    }

    std::vector<std::thread> workers;
    std::mutex mutex;
    std::condition_variable work, done;
    Job *active = nullptr;
    size_t epoch = 0, completed = 0;
    bool stop = false;
};

template<class T, class Fn>
std::unique_ptr<T[]> parallel_map(Pool &pool, size_t len, Fn fn) {
    auto out = std::make_unique_for_overwrite<T[]>(len);
    pool.run_chunks(len, [&](size_t, size_t start, size_t end) {
        for (size_t i = start; i < end; ++i) {
            out[i] = fn(i);
        }
    });
    return out;
}

uint8_t mandelbrot_byte(size_t size, size_t row_bytes, size_t idx) {
    size_t y = idx / row_bytes;
    size_t x0 = (idx % row_bytes) * 8;
    double inv = 2.0 / static_cast<double>(size);
    double ci = static_cast<double>(y) * inv - 1.0;
    uint32_t bits = 0;
    for (size_t x = x0; x < x0 + 8; ++x) {
        bits <<= 1;
        if (x < size) {
            double cr = static_cast<double>(x) * inv - 1.5;
            double zr = 0.0, zi = 0.0;
            uint32_t inside = 1;
            for (int step = 0; step < 50; ++step) {
                double tr = zr * zr - zi * zi + cr;
                double ti = 2.0 * zr * zi + ci;
                zr = tr;
                zi = ti;
                if (zr * zr + zi * zi > 4.0) {
                    inside = 0;
                    break;
                }
            }
            bits |= inside;
        }
    }
    return static_cast<uint8_t>(bits);
}

uint64_t mandelbrot(Pool &pool, size_t size) {
    size_t row_bytes = (size + 7) / 8;
    size_t total = size * row_bytes;
    auto out = parallel_map<uint8_t>(pool, total, [&](size_t i) {
        return mandelbrot_byte(size, row_bytes, i);
    });
    uint64_t checksum = 0;
    for (size_t i = 0; i < total; ++i) {
        checksum = checksum * 131 + out[i];
    }
    return checksum;
}

struct Body {
    float x, y, z, vx, vy, vz, mass;
};

Body make_body(size_t i) {
    float f = static_cast<float>(i % 1024) * 0.01f;
    return {
        f, f * 0.5f - 2.0f, f * 0.25f,
        0.1f - f * 0.01f, 0.2f, -0.05f,
        1.0f + static_cast<float>(i % 16) * 0.25f,
    };
}

Body step_body(Body b) {
    constexpr float dt = 0.016f;
    float inv_m = 1.0f / b.mass;
    float fx = -0.02f * b.x - 0.005f * b.vx;
    float fy = -9.81f * b.mass - 0.005f * b.vy;
    float fz = -0.02f * b.z - 0.005f * b.vz;
    float nvx = b.vx + fx * inv_m * dt;
    float nvy = b.vy + fy * inv_m * dt;
    float nvz = b.vz + fz * inv_m * dt;
    return {b.x + nvx * dt, b.y + nvy * dt, b.z + nvz * dt, nvx, nvy, nvz, b.mass};
}

uint64_t ecs_tick(Pool &pool, size_t n) {
    auto cur = std::make_unique_for_overwrite<Body[]>(n);
    for (size_t i = 0; i < n; ++i) {
        cur[i] = make_body(i);
    }
    for (int tick = 0; tick < 8; ++tick) {
        cur = parallel_map<Body>(pool, n, [&](size_t i) { return step_body(cur[i]); });
    }
    return pool.sum(n, [&](size_t i) {
        uint64_t x = std::bit_cast<uint32_t>(cur[i].x);
        uint64_t y = std::bit_cast<uint32_t>(cur[i].y);
        return x ^ (y << 32);
    });
}

uint64_t thumbnail(Pool &pool, size_t dim) {
    size_t src_len = dim * dim * 3;
    auto src = std::make_unique_for_overwrite<uint8_t[]>(src_len);
    for (size_t i = 0; i < src_len; ++i) {
        src[i] = static_cast<uint8_t>(i * 73 + 19);
    }

    size_t out_w = dim / 2;
    size_t total = out_w * out_w * 3;
    auto thumb = parallel_map<uint8_t>(pool, total, [&](size_t i) {
        size_t px = i / 3;
        size_t ox = px % out_w;
        size_t oy = px / out_w;
        size_t row0 = (oy * 2 * dim + ox * 2) * 3 + i % 3;
        size_t row1 = row0 + dim * 3;
        uint32_t sum = src[row0] + src[row0 + 3] + src[row1] + src[row1 + 3];
        return static_cast<uint8_t>((sum + 2) >> 2);
    });
    return std::accumulate(thumb.get(), thumb.get() + total, uint64_t{0});
}

size_t after_newline(const uint8_t *hay, size_t i, size_t end) {
    while (i < end) {
        if (hay[i++] == '\n') {
            break;
        }
    }
    return i;
}

uint64_t scan_chunk(const uint8_t *hay, size_t len, size_t chunk) {
    size_t i = chunk * len / chunks_per_job;
    size_t end = (chunk + 1) * len / chunks_per_job;
    if (chunk > 0) {
        i = after_newline(hay, i, len);
    }
    if (chunk + 1 < chunks_per_job) {
        end = after_newline(hay, end, len);
    }

    uint64_t count = 0;
    while (i < end && i + 5 < len) {
        if (hay[i] == 'E' && hay[i + 1] == 'R' && hay[i + 2] == 'R'
            && hay[i + 3] == 'O' && hay[i + 4] == 'R' && hay[i + 5] == ':') {
            ++count;
            i = after_newline(hay, i + 6, end);
        } else {
            ++i;
        }
    }
    return count;
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 6) {
        std::cerr << "usage: par_macro_bench_cpp WORKLOAD INPUT THREADS WARMUPS ROUNDS\n";
        return 2;
    }

    try {
        std::string_view workload = argv[1];
        size_t threads = std::stoul(argv[3]);
        size_t warmups = std::stoul(argv[4]);
        size_t rounds = std::stoul(argv[5]);
        if (threads < 1 || threads > 64 || rounds == 0) {
            throw std::runtime_error("expected 1..64 threads and at least one timed round");
        }

        size_t size = 0, len = 0;
        std::unique_ptr<const uint8_t[]> hay;
        if (workload == "ripgrep_par") {
            std::ifstream input(argv[2], std::ios::binary | std::ios::ate);
            auto end = input.tellg();
            if (end < 0) {
                throw std::runtime_error("open shared log");
            }
            len = static_cast<size_t>(end);
            auto buffer = std::make_unique_for_overwrite<uint8_t[]>(len);
            input.seekg(0);
            if (!input.read(reinterpret_cast<char *>(buffer.get()), len)) {
                throw std::runtime_error("read shared log");
            }
            hay = std::move(buffer);
        } else {
            size = std::stoul(argv[2]);
        }

        Pool pool(threads);
        for (size_t i = 0; i < warmups + rounds; ++i) {
            auto start = std::chrono::steady_clock::now();
            uint64_t checksum;
            if (workload == "mandelbrot_par") {
                checksum = mandelbrot(pool, size);
            } else if (workload == "ecs_tick_par") {
                checksum = ecs_tick(pool, size);
            } else if (workload == "thumbnail_par") {
                checksum = thumbnail(pool, size);
            } else if (workload == "ripgrep_par") {
                checksum = pool.sum(chunks_per_job, [&](size_t chunk) {
                    return scan_chunk(hay.get(), len, chunk);
                });
            } else {
                throw std::runtime_error("unknown workload " + std::string(workload));
            }
            double ms = std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - start).count();
            std::cout << checksum << ' ' << std::fixed << std::setprecision(9) << ms << '\n';
        }
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
