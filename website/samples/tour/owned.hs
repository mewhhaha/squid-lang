import Data.Word (Word32)

data Tree = Leaf Word32 | Branch Tree Tree

mapTree :: Word32 -> Tree -> Tree
mapTree k (Leaf n) = Leaf (n * k)
mapTree k (Branch l r) = Branch (mapTree k l) (mapTree k r)

scale :: Float -> [Float] -> [Float]
scale k items = map (* k) items ++ [k]
