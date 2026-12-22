import Data.List (foldl')
import Data.Word (Word32)

report :: [Word32] -> (Maybe Word32, Word32)
report = foldl' step (Nothing, 0) . filter (> 0)
  where
    step (Nothing, _) n = (Just n, n)
    step (first, total) n = (first, total + n)
