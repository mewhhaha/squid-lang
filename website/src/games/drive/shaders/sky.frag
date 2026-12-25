// Overcast blue hour. The two cloud decks converge at the horizon,
// leaving a narrow gap above the pass for the last warm daylight.
in vec2 uv;
uniform mat3 face_turn;
uniform sampler2D specks;
layout(location = 0) out vec4 light;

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
void main() {
  vec3 d = normalize(face_turn * vec3(uv * 2.0 - 1.0, 1.0));
  vec3 dir = normalize(vec3(d.x, max(d.y, 0.001), d.z));
  float mu = max(0.0, dot(dir, sun.xyz));
  float h = dir.y;
  vec2 q = dir.xz / (h + 0.11);
  float veil = fluff(vec3(q * 1.7, 9.0), 6);
  float cloud = fluff(vec3(q * vec2(3.1, 1.8), 0.7 + veil * 1.7), 7);
  float cover = smoothstep(0.23, 0.76, cloud * 0.82 + veil * 0.27);
  vec3 air = mix(vec3(1.34, 1.65, 1.86), vec3(0.32, 0.51, 0.78), pow(h,0.42));
  vec3 low = mix(vec3(0.34, 0.41, 0.54), vec3(0.093, 0.16, 0.24), cover);
  vec3 c = mix(air, low, cover * smoothstep(0.003, 0.30, h) * 0.85);
  c += vec3(1.0,0.64,0.32) * (pow(mu, 9.0) * 0.52 + pow(mu,120.0) * 2.45) * (1.0 - cover * 0.72);
  c = mix(vec3(0.024,0.031,0.029), c, smoothstep(-0.15, 0.003, d.y));
  light = vec4(c, 1.0);
}
