import Data.Word (Word32)

data Mode = Fast | Safe

limit :: Mode -> Maybe Word32 -> Word32
limit _ Nothing = 0
limit Fast (Just n) = min n 100
limit Safe (Just n) = n `div` 2

-- A list only comes apart from the front.
ends :: [Word32] -> Word32
ends [] = 0
ends [only] = only
ends (first : rest) = first + last rest + fromIntegral (length rest - 1)
