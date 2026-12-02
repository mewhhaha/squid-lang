// Native reference for par_macro_bench.sq. Run through run_par_macro.py.
use std::fs;
use std::panic::{self, AssertUnwindSafe};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Condvar, Mutex};
use std::thread;
use std::time::Instant;

const CHUNKS: usize = 32;

struct Job<'a> {
    next: AtomicUsize,
    chunks: usize,
    run: &'a (dyn Fn(usize) + Sync),
}

impl Job<'_> {
    fn drain(&self) {
        loop {
            let chunk = self.next.fetch_add(1, Ordering::Relaxed);
            if chunk >= self.chunks {
                break;
            }
            (self.run)(chunk);
        }
    }
}

#[derive(Default)]
struct State {
    // run_chunks clears this before returning, while the actual job is still alive.
    job: Option<&'static Job<'static>>,
    epoch: usize,
    done: usize,
    stop: bool,
}

struct Pool {
    workers: usize,
    state: Mutex<State>,
    work: Condvar,
    done: Condvar,
}

struct Shutdown<'a>(&'a Pool);

impl Drop for Shutdown<'_> {
    fn drop(&mut self) {
        self.0.state.lock().unwrap().stop = true;
        self.0.work.notify_all();
    }
}

impl Pool {
    fn with_threads(threads: usize, run: impl FnOnce(&Self)) {
        let pool = Self {
            workers: threads - 1,
            state: Mutex::default(),
            work: Condvar::new(),
            done: Condvar::new(),
        };
        thread::scope(|scope| {
            let _shutdown = Shutdown(&pool);
            for _ in 0..pool.workers {
                scope.spawn(|| pool.worker());
            }
            run(&pool);
        });
    }

    fn worker(&self) {
        let mut seen = 0;
        let mut state = self.state.lock().unwrap();
        loop {
            state = self
                .work
                .wait_while(state, |state| !state.stop && state.epoch == seen)
                .unwrap();
            if state.stop {
                break;
            }

            seen = state.epoch;
            let job = state.job.unwrap();
            drop(state);
            // A panicking worker cannot complete a benchmark phase.
            if panic::catch_unwind(AssertUnwindSafe(|| job.drain())).is_err() {
                std::process::abort();
            }
            state = self.state.lock().unwrap();
            state.done += 1;
            if state.done == self.workers {
                self.done.notify_one();
            }
        }
    }

    fn run_chunks(&self, len: usize, run: impl Fn(usize, std::ops::Range<usize>) + Sync) {
        let chunks = len.min(CHUNKS);
        let run = |k| run(k, k * len / chunks..(k + 1) * len / chunks);
        let job = Job {
            next: AtomicUsize::new(0),
            chunks,
            run: &run,
        };
        if self.workers == 0 || chunks <= 1 {
            job.drain();
            return;
        }

        {
            let mut state = self.state.lock().unwrap();
            assert!(state.job.is_none(), "pool already running a job");
            // SAFETY: this dispatch waits for every worker to stop using the job
            // and clears the slot before the job or its captures can be dropped.
            state.job =
                Some(unsafe { std::mem::transmute::<&Job<'_>, &'static Job<'static>>(&job) });
            state.done = 0;
            state.epoch += 1;
            self.work.notify_all();
        }

        let result = panic::catch_unwind(AssertUnwindSafe(|| job.drain()));
        let mut state = self
            .done
            .wait_while(self.state.lock().unwrap(), |state| {
                state.done != self.workers
            })
            .unwrap();
        state.job = None;
        drop(state);
        if let Err(payload) = result {
            panic::resume_unwind(payload);
        }
    }

    fn map<T: Copy + Send>(&self, len: usize, f: impl Fn(usize) -> T + Sync) -> Vec<T> {
        let mut data = Vec::with_capacity(len);
        let out = Output(data.as_mut_ptr());
        self.run_chunks(len, |_, range| {
            for i in range {
                // SAFETY: each index belongs to exactly one claimed chunk.
                unsafe { out.write(i, f(i)) };
            }
        });
        // SAFETY: a successful dispatch initialized all len elements.
        unsafe { data.set_len(len) };
        data
    }

    fn sum(&self, len: usize, f: impl Fn(usize) -> u64 + Sync) -> u64 {
        let mut partials = [0; CHUNKS];
        let out = Output(partials.as_mut_ptr());
        self.run_chunks(len, |chunk, range| {
            let sum = range.map(&f).fold(0, u64::wrapping_add);
            // SAFETY: only the worker that claims this chunk writes its partial.
            unsafe { out.write(chunk, sum) };
        });
        partials.iter().copied().fold(0, u64::wrapping_add)
    }
}

struct Output<T>(*mut T);

// SAFETY: Output exposes no safe dereference. The caller must enforce disjoint writes.
unsafe impl<T: Send> Sync for Output<T> {}

impl<T> Output<T> {
    unsafe fn write(&self, index: usize, value: T) {
        unsafe { self.0.add(index).write(value) };
    }
}

fn mandelbrot_byte(size: usize, row_bytes: usize, idx: usize) -> u8 {
    let y = idx / row_bytes;
    let x0 = (idx % row_bytes) * 8;
    let inv = 2.0_f64 / size as f64;
    let ci = y as f64 * inv - 1.0;
    let mut bits = 0;
    for x in x0..x0 + 8 {
        bits <<= 1;
        if x < size {
            let cr = x as f64 * inv - 1.5;
            let mut zr = 0.0;
            let mut zi = 0.0;
            let mut inside = 1;
            for _ in 0..50 {
                let tr = zr * zr - zi * zi + cr;
                let ti = 2.0 * zr * zi + ci;
                zr = tr;
                zi = ti;
                if zr * zr + zi * zi > 4.0 {
                    inside = 0;
                    break;
                }
            }
            bits |= inside;
        }
    }
    bits
}

fn mandelbrot(pool: &Pool, size: usize) -> u64 {
    let row_bytes = size.div_ceil(8);
    let out = pool.map(size * row_bytes, |i| mandelbrot_byte(size, row_bytes, i));
    out.into_iter().fold(0_u64, |sum, byte| {
        sum.wrapping_mul(131).wrapping_add(u64::from(byte))
    })
}

#[derive(Clone, Copy)]
struct Body {
    x: f32,
    y: f32,
    z: f32,
    vx: f32,
    vy: f32,
    vz: f32,
    mass: f32,
}

fn make_body(i: usize) -> Body {
    let f = (i % 1024) as f32 * 0.01;
    Body {
        x: f,
        y: f * 0.5 - 2.0,
        z: f * 0.25,
        vx: 0.1 - f * 0.01,
        vy: 0.2,
        vz: -0.05,
        mass: 1.0 + (i % 16) as f32 * 0.25,
    }
}

fn step_body(b: Body) -> Body {
    let dt = 0.016_f32;
    let inv_m = 1.0 / b.mass;
    let fx = -0.02 * b.x - 0.005 * b.vx;
    let fy = -9.81 * b.mass - 0.005 * b.vy;
    let fz = -0.02 * b.z - 0.005 * b.vz;
    let nvx = b.vx + fx * inv_m * dt;
    let nvy = b.vy + fy * inv_m * dt;
    let nvz = b.vz + fz * inv_m * dt;
    Body {
        x: b.x + nvx * dt,
        y: b.y + nvy * dt,
        z: b.z + nvz * dt,
        vx: nvx,
        vy: nvy,
        vz: nvz,
        mass: b.mass,
    }
}

fn ecs_tick(pool: &Pool, n: usize) -> u64 {
    let mut cur: Vec<_> = (0..n).map(make_body).collect();
    for _ in 0..8 {
        cur = pool.map(n, |i| step_body(cur[i]));
    }
    pool.sum(n, |i| {
        u64::from(cur[i].x.to_bits()) ^ (u64::from(cur[i].y.to_bits()) << 32)
    })
}

fn thumbnail(pool: &Pool, dim: usize) -> u64 {
    let src: Vec<_> = (0..dim * dim * 3).map(|i| (i * 73 + 19) as u8).collect();
    let out_w = dim / 2;
    let thumb = pool.map(out_w * out_w * 3, |i| {
        let px = i / 3;
        let ox = px % out_w;
        let oy = px / out_w;
        let row0 = (oy * 2 * dim + ox * 2) * 3 + i % 3;
        let row1 = row0 + dim * 3;
        let sum = u32::from(src[row0])
            + u32::from(src[row0 + 3])
            + u32::from(src[row1])
            + u32::from(src[row1 + 3]);
        ((sum + 2) >> 2) as u8
    });
    thumb.into_iter().map(u64::from).sum()
}

fn after_newline(hay: &[u8], mut i: usize, end: usize) -> usize {
    while i < end {
        let byte = hay[i];
        i += 1;
        if byte == b'\n' {
            break;
        }
    }
    i
}

fn scan_chunk(hay: &[u8], chunk: usize) -> u64 {
    let mut i = chunk * hay.len() / CHUNKS;
    let mut end = (chunk + 1) * hay.len() / CHUNKS;
    if chunk > 0 {
        i = after_newline(hay, i, hay.len());
    }
    if chunk + 1 < CHUNKS {
        end = after_newline(hay, end, hay.len());
    }

    let mut count = 0;
    while i < end && i + 5 < hay.len() {
        if hay[i] == b'E'
            && hay[i + 1] == b'R'
            && hay[i + 2] == b'R'
            && hay[i + 3] == b'O'
            && hay[i + 4] == b'R'
            && hay[i + 5] == b':'
        {
            count += 1;
            i = after_newline(hay, i + 6, end);
        } else {
            i += 1;
        }
    }
    count
}

fn main() {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let [workload, input, threads, warmups, rounds] = args.as_slice() else {
        panic!("usage: par_macro_bench_rust WORKLOAD INPUT THREADS WARMUPS ROUNDS");
    };
    let threads: usize = threads.parse().unwrap();
    let warmups: usize = warmups.parse().unwrap();
    let rounds: usize = rounds.parse().unwrap();
    assert!((1..=64).contains(&threads) && rounds > 0);

    let is_search = workload == "ripgrep_par";
    let size = if is_search { 0 } else { input.parse().unwrap() };
    let hay = if is_search {
        fs::read(input).expect("read shared log")
    } else {
        Vec::new()
    };

    Pool::with_threads(threads, |pool| {
        for _ in 0..warmups + rounds {
            let start = Instant::now();
            let checksum = match workload.as_str() {
                "mandelbrot_par" => mandelbrot(pool, size),
                "ecs_tick_par" => ecs_tick(pool, size),
                "thumbnail_par" => thumbnail(pool, size),
                "ripgrep_par" => pool.sum(CHUNKS, |c| scan_chunk(&hay, c)),
                _ => panic!("unknown workload {workload}"),
            };
            let ms = start.elapsed().as_secs_f64() * 1000.0;
            println!("{checksum} {ms:.9}");
        }
    });
}
