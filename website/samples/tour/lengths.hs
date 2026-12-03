import Data.List.NonEmpty (NonEmpty)
import Data.Word (Word32)

-- zipWith stops at the shorter list and says nothing.
dot :: [Float] -> [Float] -> Float
dot a b = sum (zipWith (*) a b)

loudest :: NonEmpty Float -> Float
loudest = maximum

-- A count of zero is an exception when this runs.
average :: Word32 -> Word32 -> Word32
average total count = total `div` count
