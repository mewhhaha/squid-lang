saxpy :: Float -> [Float] -> [Float] -> [Float]
saxpy a xs ys
  | length ys < length xs = []
  | otherwise = zipWith (\x y -> a * x + y) xs ys
