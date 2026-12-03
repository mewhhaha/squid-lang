import Data.Word (Word32)

data Player = Player
  { playerId :: Word32,
    hp :: Word32,
    cachedScore :: Word32
  }

class Encode a where
  encodeFields :: a -> [Word32]

-- Written out again for every type that needs it.
instance Encode Player where
  encodeFields p = [10, playerId p, 20, hp p]

main :: IO ()
main = print (encodeFields (Player 7 100 0)) -- [10,7,20,100]
