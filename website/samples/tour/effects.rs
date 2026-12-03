trait Rng {
    fn next(&mut self) -> u32;
}

trait Log {
    fn write(&mut self, loot: u32);
}

fn roll_loot(n: u32, rng: &mut impl Rng, log: &mut impl Log) {
    for _ in 0..n {
        let r = rng.next();
        log.write(r % 100);
    }
}

struct Seed(u32);

impl Rng for Seed {
    fn next(&mut self) -> u32 {
        self.0 = self.0.wrapping_mul(1664525).wrapping_add(1013904223);
        self.0 >> 16
    }
}

struct Total(u32);

impl Log for Total {
    fn write(&mut self, loot: u32) {
        self.0 += loot;
    }
}

fn main() {
    let mut rng = Seed(42);
    let mut log = Total(0);
    roll_loot(5, &mut rng, &mut log);
    println!("{}", log.0);
}
