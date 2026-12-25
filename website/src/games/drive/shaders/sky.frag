// The sky, worked out once: air scattering sunlight, then clouds walked
// through step by step. One face of a cube at a time.
in vec2 uv;
uniform mat3 face_turn;
uniform sampler2D specks;
layout(location = 0) out vec4 light;

const float GROUND = 6360.0e3;
const float TOP = 6420.0e3;
const vec3 BLUE = vec3(5.8e-6, 13.5e-6, 33.1e-6);
const float DUST = 7.0e-6;

vec2 sphere(vec3 o, vec3 d, float r) {
  float b = dot(o, d);
  float c = dot(o, o) - r * r;
  float h = b * b - c;
  if (h < 0.0) return vec2(1.0e9, -1.0e9);
  h = sqrt(h);
  return vec2(-b - h, -b + h);
}
vec2 thick(float h) { return exp(-max(h, 0.0) / vec2(8000.0, 1200.0)); }
vec3 dimmed(vec3 o, vec3 d, float far) {
  float dt = far / 8.0;
  vec2 sum = vec2(0.0);
  for (int i = 0; i < 8; i++) sum += thick(length(o + d * (float(i) + 0.5) * dt) - GROUND) * dt;
  float ozone = sum.x * 0.10;
  return exp(-(BLUE * sum.x + DUST * 1.1 * sum.y + vec3(2.0e-6, 5.5e-6, 0.25e-6) * ozone));
}
vec3 air(vec3 d, float far) {
  vec3 o = vec3(0.0, GROUND + 60.0, 0.0);
  float top = min(sphere(o, d, TOP).y, far);
  const int STEPS = 28;
  float mu = dot(d, sun.xyz);
  float even = 0.0597 * (1.0 + mu * mu);
  float g = 0.78;
  float ahead = 0.1194 * (1.0 - g * g) * (1.0 + mu * mu) / ((2.0 + g * g) * pow(1.0 + g * g - 2.0 * g * mu, 1.5));
  vec2 passed = vec2(0.0);
  vec3 a = vec3(0.0), b = vec3(0.0), all = vec3(0.0);
  float before = 0.0;
  for (int i = 0; i < STEPS; i++) {
    float t = pow(float(i + 1) / float(STEPS), 2.0) * top;
    float dt = t - before;
    vec3 p = o + d * (before + dt * 0.5);
    before = t;
    vec2 here = thick(length(p) - GROUND) * dt;
    passed += here;
    vec3 through = exp(-(BLUE * passed.x + DUST * 1.1 * passed.y)) * dimmed(p, sun.xyz, sphere(p, sun.xyz, TOP).y);
    a += here.x * through;
    b += here.y * through;
    all += (here.x * BLUE + here.y * DUST) * through;
  }
  // The last part stands in for light that bounces more than once.
  return 62.0 * (a * BLUE * even + b * DUST * ahead + all * 0.055);
}

float noise3(vec3 p) {
  vec3 i = floor(p), f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  vec2 at = (i.xy + vec2(37.0, 239.0) * i.z + f.xy + 0.5) / 256.0;
  vec2 rg = textureLod(specks, at, 0.0).rg;
  return mix(rg.r, rg.g, f.z);
}
float fluff(vec3 p, int layers) {
  float sum = 0.0, w = 0.5;
  for (int i = 0; i < layers; i++) {
    sum += w * noise3(p);
    p = p * 2.03 + vec3(3.1, 1.7, 9.2);
    w *= 0.5;
  }
  return sum;
}
const float LOW = 1500.0;
const float HIGH = 3300.0;
float cloud(vec3 p, int layers) {
  float h = (p.y - LOW) / (HIGH - LOW);
  if (h < 0.0 || h > 1.0) return 0.0;
  float cover = noise3(vec3(p.xz * 0.00016 + 5.3, 2.5)) * 0.65 + noise3(vec3(p.xz * 0.00042 + 1.3, 7.5)) * 0.35;
  float body = smoothstep(0.0, 0.10, h) * (1.0 - smoothstep(0.25, 1.0, h));
  float shape = fluff(p * vec3(0.00085, 0.0011, 0.00085), layers);
  float d = shape * body - 0.62 + 0.62 * smoothstep(0.40, 0.72, cover);
  return clamp(d * 3.2, 0.0, 1.0) * 0.030;
}
float lean(float mu, float g) { return (1.0 - g * g) / (12.566 * pow(1.0 + g * g - 2.0 * g * mu, 1.5)); }

void main() {
  vec3 d = normalize(face_turn * vec3(uv * 2.0 - 1.0, 1.0));
  vec3 up = normalize(vec3(d.x, max(d.y, 0.004), d.z));
  vec3 c = air(up, 1.0e9);
  float mu = dot(up, sun.xyz);
  vec3 warm = dimmed(vec3(0.0, GROUND + 2400.0, 0.0), sun.xyz, sphere(vec3(0.0, GROUND + 2400.0, 0.0), sun.xyz, TOP).y);
  vec3 sunlight = SUN * 2.4 * warm / max(warm.r, 0.01) ;
  vec3 skylight = vec3(0.42, 0.55, 0.78) * 1.5;

  // High ice, thin and drawn out by the wind.
  if (up.y > 0.01) {
    vec2 q = up.xz / (up.y + 0.09) * 1.5;
    q = mat2(0.8, 0.6, -0.6, 0.8) * q;
    float veil = fluff(vec3(q.x * 0.9, q.y * 4.2, 0.5) + fluff(vec3(q * 1.7, 4.0), 4) * 1.6, 6);
    float wisps = smoothstep(0.46, 0.86, veil) * smoothstep(0.02, 0.20, up.y) * 0.55;
    c = mix(c, sunlight * (0.055 + 0.16 * lean(mu, 0.75)) + skylight * 0.35, wisps);
  }

  if (up.y > 0.012) {
    float a = LOW / up.y, b = min(HIGH / up.y, a + 9000.0);
    const int STEPS = 72;
    float dt = (b - a) / float(STEPS);
    float t = a + dt * hash12(gl_FragCoord.xy + face_turn[2].xy * 91.0);
    float through = 1.0;
    vec3 sum = vec3(0.0);
    float phase = mix(lean(mu, 0.78), lean(mu, -0.2), 0.35) + 0.6 * lean(mu, 0.94) * 0.25;
    float seen_at = 0.0, seen_w = 0.0;
    for (int i = 0; i < STEPS && through > 0.01; i++) {
      vec3 p = up * t;
      float thickly = cloud(p, 6);
      if (thickly > 0.0003) {
        float deep = 0.0;
        float s = 60.0;
        for (int j = 0; j < 6; j++) {
          deep += cloud(p + sun.xyz * s, 4) * s * 0.9;
          s *= 1.75;
        }
        float h = (p.y - LOW) / (HIGH - LOW);
        // Light that wanders inside the cloud comes out softer than Beer's law says.
        float beer = max(exp(-deep), 0.42 * exp(-deep * 0.24)) ;
        float powder = 1.0 - 0.55 * exp(-thickly * 190.0);
        vec3 lit = sunlight * (beer * powder * (phase + 0.045)) + skylight * mix(0.16, 0.46, h);
        float pass = exp(-thickly * dt);
        sum += through * (1.0 - pass) * lit;
        seen_at += t * through * (1.0 - pass);
        seen_w += through * (1.0 - pass);
        through *= pass;
      }
      t += dt;
    }
    float off = seen_w > 0.0 ? seen_at / seen_w : 1.0;
    float veiled = exp(-off / 17000.0);
    sum = mix(c * seen_w, sum, veiled);
    c = c * through + sum;
  }
  // The ground, for whatever reflects from below.
  if (d.y < 0.0) c = mix(c, vec3(0.16, 0.14, 0.08) * 1.6, (1.0 - smoothstep(-0.06, 0.0, d.y)));
  light = vec4(min(c, vec3(90.0)), 1.0);
}
