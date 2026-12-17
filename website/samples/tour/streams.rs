fn hits(damage: &[u32]) -> impl Iterator<Item = u32> + '_ {
    damage.iter().copied().filter(|&points| points > 0)
}

fn first_hit(damage: &[u32]) -> u32 {
    hits(damage).next().unwrap_or(0)
}
