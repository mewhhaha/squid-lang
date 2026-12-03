type Tile = number;

const KIND = 0b11;
const HEIGHT = 0b1111 << 2;
const OWNER = 0b11 << 6;
const LIT = 1 << 8;
const WATER = 1;

function owner(tile: Tile): number {
  return (tile & OWNER) >> 6;
}

function flood(tile: Tile): Tile {
  const kept = tile & ~(KIND | HEIGHT | LIT);
  return kept | WATER;
}
