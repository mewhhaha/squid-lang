// Final camera pass. Coordinates are in the same design pixels as dash.sq,
// measured from the bottom centre of the glass, with +y pointing up.
uniform vec4 driver; // in seat, steering angle, revs, metres/second
uniform vec3 rear;
uniform vec3 across;
uniform samplerCube mirror;
uniform vec2 out_size;

float inset(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
float edge(float d) { return 1.0 - smoothstep(-0.9, 0.9, d); }
mat2 rotateBy(float a) { return mat2(cos(a), sin(a), -sin(a), cos(a)); }

// Phase since the blade last passed this angle, on either half of its sweep.
float wiped(vec2 p, float phase) {
  float angle = atan(p.x, p.y);
  float pass = acos(clamp(angle / 1.55, -1.0, 1.0)) / (2.0 * PI);
  float age = min(fract(phase - pass), fract(phase + pass));
  float radius = length(p);
  if (radius > 552.0 || radius < 88.0 || abs(angle) > 1.55) return 1.0;
  return smoothstep(0.0, 0.72, age);
}

// One drop per cell, gathering, running and leaving a fine trail.
vec3 drops(vec2 p, float t, float wet) {
  vec2 id = floor(p);
  float seed = hash12(id);
  float life = fract(t * (0.46 + seed) + hash12(id + 19.0));
  vec2 q = fract(p) - vec2(0.2 + hash12(id + 1.7) * 0.6, 0.72 - life * life * 0.52);
  q.x += 0.018 * sin(q.y * 22.0 + seed * 31.0);
  q.y *= 0.93 - 0.38 * life;
  float r = (0.045 + 0.094 * seed) * smoothstep(0.0, 0.075, life) * (1.0 - smoothstep(0.78, 1.0, life));
  r *= smoothstep(life * 0.8, life * 0.8 + 0.18, wet);
  float bead = 1.0 - smoothstep(r * 0.6, r + 0.001, length(q));
  float trail = step(0.0, q.y) * (1.0 - smoothstep(0.0, 0.022, abs(q.x))) * r;
  return vec3(q * bead, bead + trail);
}
