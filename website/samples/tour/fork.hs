import Data.Sequence (Seq, adjust')
import Data.Word (Word32)

score :: Seq Word32 -> Word32
score board = sum (fmap (\cell -> cell * cell) board)

-- Scores a move without keeping it.
preview :: Int -> Seq Word32 -> Word32
preview at board = score (adjust' (+ 1) at board)
