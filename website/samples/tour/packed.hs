import Data.Word (Word32)

data Event = Hit Word32 | Miss

damage :: [Word32] -> Word32
damage raw = sum [d | Hit d <- events]
  where
    events = [if x > 0 then Hit x else Miss | x <- raw]
