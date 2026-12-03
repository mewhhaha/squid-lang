type Vec2 = { x: number; y: number };

function add(a: Vec2, b: Vec2): Vec2 {
  return { x: a.x + b.x, y: a.y + b.y };
}

function scale(k: number, v: Vec2): Vec2 {
  return { x: k * v.x, y: k * v.y };
}

function dot(a: Vec2, b: Vec2): number {
  return a.x * b.x + a.y * b.y;
}

function step(pos: Vec2, vel: Vec2, dt: number): Vec2 {
  return add(pos, scale(dt, vel));
}

function speed(vel: Vec2): number {
  return Math.sqrt(dot(vel, vel));
}
