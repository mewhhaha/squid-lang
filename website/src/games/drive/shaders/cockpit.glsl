// Final camera pass. Coordinates are in the same design pixels as dash.sq,
// measured from the bottom centre of the glass, with +y pointing up.
uniform vec4 driver; // in seat, steering angle, revs, metres/second
uniform vec4 feedback; // impact, slip, throttle and brake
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

vec3 leather(vec2 p, float shade) {
  float grain = hash12(floor(p * 1.5)) + hash12(floor(p * 0.65)) * 0.6;
  return vec3(0.070, 0.076, 0.094) * (0.7 + 0.40 * grain) * shade;
}

const vec3 mint = vec3(0.26, 1.0, 0.84);
const vec3 amber = vec3(1.0, 0.40, 0.09);

// Turned aluminium bezels, radial scale and a backlit needle.
vec3 instrument(vec2 p, bool tach) {
  float r = length(p);
  float angle = atan(p.x, p.y);
  float gloss = 0.5 + 0.5 * cos(angle * 2.0 - 1.6);
  vec3 c = vec3(0.045, 0.055, 0.08) + max(0.0, p.y) * 0.0007;
  c += vec3(0.31, 0.33, 0.35) * (0.1 + gloss) * edge(abs(r - 69.0) - 2.2);
  c += mint * 0.65 * edge(abs(r - 64.0) - 0.75);
  if (abs(angle) < 2.28 && r < 62.0) {
    if (tach) {
      float major = abs(fract((angle + 2.25) * 2.0 + 0.5) - 0.5);
      float tick = abs(fract((angle + 2.25) * 10.0 + 0.5) - 0.5);
      c += mix(vec3(0.94), amber, step(1.65, angle)) * edge(tick * 6.0 - 0.8) * edge(58.0 - r - 5.0 * step(major, 0.06));
    } else {
      float power = mix(feedback.z, feedback.w, step(angle, 0.0));
      vec3 bar = mix(mint, amber, step(angle, 0.0));
      c += bar * (0.15 + 0.85 * step(2.25 - power * 2.25, abs(angle))) * edge(abs(r - 55.0) - 4.0) * step(0.16, fract(angle * 7.0));
    }
  }
  if (tach) {
    vec2 needle = rotateBy(driver.z * 0.0005 - 2.25) * p;
    c += amber * edge(inset(needle - vec2(0.0, 21.0), vec2(1.5, 35.0), 1.0));
    c = mix(c, vec3(0.15 + 0.25 * gloss), edge(r - 8.0));
    c = mix(c, vec3(0.04), edge(r - 6.0));
  }
  return c;
}

vec3 dashBoard(vec2 p, vec3 c) {
  float x = abs(p.x);
  float crown = 150.0 + 35.0 * (1.0 - smoothstep(120.0, 325.0, x)) - 0.000043 * x * x;
  float down = crown - p.y;
  if (down > 0.0) {
    c = leather(p, 0.74 + 1.6 * exp(-down * 0.042));
    c += vec3(0.43,0.27,0.12) * exp(-down * 0.09) * smoothstep(40.0, 600.0, -p.x);
    c *= 1.0 - 0.75 * edge(abs(down - 24.0) - 2.0);
    c += mint * 0.42 * edge(abs(down - 29.0) - 0.8) * step(0.32, fract(p.x / 7.0));
    vec2 centre = vec2(p.x, p.y - 93.0);
    float cluster = inset(centre, vec2(198.0, 82.0), 62.0);
    if (cluster < 5.0) {
      c = vec3(0.024,0.031,0.046) + 0.035 * exp(-abs(cluster + 6.0) * 0.3);
      c += vec3(0.18) * edge(abs(cluster - 2.0) - 1.0);
      vec2 dial = vec2(p.x - sign(p.x) * 106.0, centre.y);
      if (length(dial) < 73.0) c = instrument(dial, p.x < 0.0);
      if (x < 43.0 && abs(p.y - 142.0) < 7.0) {
        float index = floor((p.x + 43.0) * 0.105);
        float led = length(vec2(mod(p.x + 43.0, 9.52) - 4.76, p.y - 142.0));
        c += mix(mint, amber, step(6.0, index)) * (0.12 + step(index, driver.z * 0.001)) * edge(led - 3.2);
      }
    }
    float nav = inset(p - vec2(-422.0, 82.0), vec2(82.0, 71.0), 9.0);
    if (nav < 6.0) c = vec3(0.04,0.079,0.10) + 0.21 * edge(abs(nav - 3.0) - 1.5);
    // Air vents and knurled switch panel.
    if (p.x > 320.0 && p.y < 117.0) {
      vec2 vent = vec2(mod(p.x - 320.0, 105.0) - 52.5, p.y - 74.0);
      float d = inset(vent, vec2(48.0, 37.0), 8.0);
      if (d < 3.0) {
        c = vec3(0.023 + 0.14 * pow(fract(p.y / 9.0), 3.0));
        c += 0.28 * edge(abs(d) - 1.4);
        c += 0.25 * edge(inset(vent, vec2(14.0, 3.0), 2.0));
      }
      vec2 button = vec2(mod(p.x, 61.0) - 30.5, p.y - 9.0);
      if (abs(button.y) < 18.0) {
        c += 0.10 * edge(inset(button, vec2(26.0, 17.0), 3.0));
        c += amber * edge(inset(button - vec2(0.0, 6.0), vec2(8.0, 1.4), 1.0));
      }
    }
  }
  // The suede steering rim sits in front of the binnacle.
  vec2 wheel = rotateBy(-driver.y * 5.2) * (p + vec2(0.0, 89.0));
  float rim = length(wheel) - 292.0;
  if (abs(rim) < 26.0) {
    float a = atan(wheel.x, wheel.y);
    float arc = sqrt(max(0.0, 1.0 - rim * rim / 676.0));
    c = leather(wheel, 0.36 + arc * 1.38);
    c += vec3(0.48,0.34,0.21) * exp(-abs(rim - 22.0) * 0.25) * (0.55 + 0.45 * cos(a + 0.8));
    c += mint * 0.55 * edge(abs(rim + 16.0) - 1.2) * step(0.3, fract(a * 43.0));
    c = mix(c, amber * (0.45 + arc * 0.55), edge(abs(a) * 292.0 - 10.0));
  }
  return c;
}
