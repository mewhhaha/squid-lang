data Vec2 = Vec2 Float Float

infixl 6 ^+^
infixl 7 *^, <.>

(^+^) :: Vec2 -> Vec2 -> Vec2
Vec2 ax ay ^+^ Vec2 bx by = Vec2 (ax + bx) (ay + by)

(*^) :: Float -> Vec2 -> Vec2
k *^ Vec2 x y = Vec2 (k * x) (k * y)

(<.>) :: Vec2 -> Vec2 -> Float
Vec2 ax ay <.> Vec2 bx by = ax * bx + ay * by

step :: Vec2 -> Vec2 -> Float -> Vec2
step pos vel dt = pos ^+^ dt *^ vel

speed :: Vec2 -> Float
speed vel = sqrt (vel <.> vel)
