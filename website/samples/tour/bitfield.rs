#[derive(Clone, Copy)]
struct Tile(u16);

impl Tile {
    const KIND: u16 = 0b11;
    const HEIGHT: u16 = 0b1111 << 2;
    const OWNER: u16 = 0b11 << 6;
    const LIT: u16 = 1 << 8;
    const WATER: u16 = 1;

    fn owner(self) -> u16 {
        (self.0 & Self::OWNER) >> 6
    }

    fn flood(self) -> Tile {
        let kept = self.0 & !(Self::KIND | Self::HEIGHT | Self::LIT);
        Tile(kept | Self::WATER)
    }
}
