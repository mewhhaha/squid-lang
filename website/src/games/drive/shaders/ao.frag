// How much of the sky each place can see, from the depth of what is around it.
in vec2 uv;
uniform highp sampler2D depths;
uniform sampler2D faces;
layout(location = 0) out vec4 open;

vec3 place(vec2 u) {
  vec4 p = unlens * vec4(u * 2.0 - 1.0, textureLod(depths, u, 0.0).r * 2.0 - 1.0, 1.0);
  return p.xyz / p.w;
}
void main() {
  float d = textureLod(depths, uv, 0.0).r;
  if (d >= 1.0) { open = vec4(1.0); return; }
  vec3 p = place(uv);
  vec3 n = unfold(textureLod(faces, uv, 0.0).xy);
  float far = length(p);
  float wide = clamp(0.9 / far * size.y * 0.5, 3.0, size.y * 0.14);
  float turn = scatter(gl_FragCoord.xy, sun.w) * 6.2831853;
  float hidden = 0.0;
  #ifdef LOW_COST
  const int TAPS = 5;
  #else
  const int TAPS = 10;
  #endif
  float jump = scatter(gl_FragCoord.yx + 17.0, sun.w);
  for (int i = 0; i < TAPS; i++) {
    float r = (float(i) + jump) / float(TAPS);
    float a = turn + float(i) * 2.3999632;
    vec2 q = uv + vec2(cos(a), sin(a)) * r * wide * size.zw;
    vec3 v = place(q) - p;
    float vv = dot(v, v);
    float vn = dot(v, n) - 0.012 * (1.0 + far * 0.08);
    float f = max(1.4 - vv, 0.0);
    hidden += f * f * max(vn, 0.0) / (sqrt(vv) + 0.02);
  }
  float o = clamp(1.0 - hidden * 1.35 / float(TAPS), 0.0, 1.0);
  open = vec4(o, min(far, 60000.0) / 60000.0, 0.0, 1.0);
}
