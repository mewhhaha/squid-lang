// The shutter stays open for part of a frame, so what moves is drawn out.
in vec2 uv;
uniform sampler2D sharp;
uniform sampler2D drift;
uniform highp sampler2D depths;
layout(location = 0) out vec4 light;
vec2 moved(vec2 u) {
  vec2 m = textureLod(drift, u, 0.0).xy;
  if (textureLod(depths, u, 0.0).r >= 1.0) {
    vec4 q = unlens * vec4(u * 2.0 - 1.0, 1.0, 1.0);
    vec4 old = lens_before * vec4(q.xyz / q.w, 1.0);
    m = u - (old.xy / old.w * 0.5 + 0.5);
  }
  return m * mood.z;
}
void main() {
  vec3 c = textureLod(sharp, uv, 0.0).rgb;
  vec2 m = moved(uv);
  float far = length(m * size.xy);
  if (far > 1.0) {
    m *= min(1.0, 42.0 / far);
    float own = textureLod(depths, uv, 0.0).r;
    float w = 1.0;
    float jump = scatter(gl_FragCoord.xy, sun.w) - 0.5;
    #ifdef LOW_COST
  const int TAPS = 5;
  #else
  const int TAPS = 11;
  #endif
    for (int i = 0; i < TAPS; i++) {
      float t = (float(i) + 0.5 + jump) / float(TAPS) - 0.5;
      vec2 u = uv + m * t;
      // Leave out what stands in front and keeps still: that is the car.
      float still = length(moved(u) * size.xy) / max(far, 1.0);
      float front = textureLod(depths, u, 0.0).r < own - 0.00002 ? smoothstep(0.15, 0.6, still) : 1.0;
      c += textureLod(sharp, u, 0.0).rgb * front;
      w += front;
    }
    c /= w;
  }
  light = vec4(c, 1.0);
}
