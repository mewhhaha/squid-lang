use std::num::NonZeroU32;

// N has to be known when this compiles.
fn dot<const N: usize>(a: &[f32; N], b: &[f32; N]) -> f32 {
    let mut sum = 0.0;
    for i in 0..N {
        sum += a[i] * b[i];
    }
    sum
}

// A slice may be empty, so the answer may be missing.
fn loudest(xs: &[f32]) -> Option<f32> {
    xs.iter().copied().reduce(f32::max)
}

fn average(total: u32, count: NonZeroU32) -> u32 {
    total / count
}
