enum Mode {
    Fast,
    Safe,
}

fn limit(mode: Mode, cap: Option<u32>) -> u32 {
    let Some(n) = cap else {
        return 0;
    };
    match (mode, n > 100) {
        (Mode::Fast, true) => 100,
        (Mode::Fast, false) => n,
        (Mode::Safe, _) => n / 2,
    }
}

fn ends(xs: &[u32]) -> u32 {
    match xs {
        [] => 0,
        [only] => *only,
        [first, rest @ .., last] => first + last + rest.len() as u32,
    }
}
