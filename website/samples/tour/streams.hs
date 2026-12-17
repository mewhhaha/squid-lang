import Data.Word (Word32)

hits :: [Word32] -> [Word32]
hits = filter (> 0)

firstHit :: [Word32] -> Word32
firstHit damage = case hits damage of
  points : _ -> points
  [] -> 0
