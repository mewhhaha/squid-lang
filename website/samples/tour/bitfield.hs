import Data.Bits (complement, shiftL, shiftR, (.&.), (.|.))
import Data.Word (Word16)

newtype Tile = Tile Word16

kindMask, heightMask, ownerMask, litMask, water :: Word16
kindMask = 0b11
heightMask = 0b1111 `shiftL` 2
ownerMask = 0b11 `shiftL` 6
litMask = 1 `shiftL` 8
water = 1

owner :: Tile -> Word16
owner (Tile bits) = (bits .&. ownerMask) `shiftR` 6

flood :: Tile -> Tile
flood (Tile bits) = Tile (kept .|. water)
  where
    kept = bits .&. complement (kindMask .|. heightMask .|. litMask)
