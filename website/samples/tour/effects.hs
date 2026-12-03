import Control.Monad (replicateM_)
import Control.Monad.State (State, execState, modify, state)
import Data.Bits (shiftR)
import Data.Word (Word32)

class (Monad m) => Rng m where
  next :: m Word32

class (Monad m) => Log m where
  write :: Word32 -> m ()

rollLoot :: (Rng m, Log m) => Int -> m ()
rollLoot n = replicateM_ n $ do
  r <- next
  write (r `mod` 100)

-- One monad carries both the seed and the total.
newtype Game a = Game (State (Word32, Word32) a)
  deriving (Functor, Applicative, Monad)

instance Rng Game where
  next = Game . state $ \(seed, total) ->
    let seed' = seed * 1664525 + 1013904223
     in (seed' `shiftR` 16, (seed', total))

instance Log Game where
  write loot = Game (modify (fmap (+ loot)))

main :: IO ()
main = print (snd (execState game (42, 0)))
  where
    Game game = rollLoot 5
