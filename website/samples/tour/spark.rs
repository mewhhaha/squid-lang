fn saxpy(a: f32, xs: &[f32], ys: &[f32]) -> Vec<f32> {
    if ys.len() < xs.len() {
        return Vec::new();
    }
    xs.iter().zip(ys).map(|(x, y)| a * x + y).collect()
}
