use std::ops::{Add, Mul};

#[derive(Clone, Copy)]
struct Vec2 {
    x: f32,
    y: f32,
}

impl Add for Vec2 {
    type Output = Vec2;

    fn add(self, b: Vec2) -> Vec2 {
        Vec2 { x: self.x + b.x, y: self.y + b.y }
    }
}

impl Mul<Vec2> for f32 {
    type Output = Vec2;

    fn mul(self, v: Vec2) -> Vec2 {
        Vec2 { x: self * v.x, y: self * v.y }
    }
}

impl Vec2 {
    fn dot(self, b: Vec2) -> f32 {
        self.x * b.x + self.y * b.y
    }
}

fn step(pos: Vec2, vel: Vec2, dt: f32) -> Vec2 {
    pos + dt * vel
}

fn speed(vel: Vec2) -> f32 {
    vel.dot(vel).sqrt()
}
