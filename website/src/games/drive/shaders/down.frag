in vec2 uv;
uniform sampler2D from;
uniform vec2 texel;
uniform float first;
layout(location = 0) out vec4 light;
vec3 tap(float x, float y) {
  vec3 c = textureLod(from, uv + vec2(x, y) * texel, 0.0).rgb;
  // One very bright pixel must not make the whole glow flicker.
  return first > 0.5 ? c / (1.0 + max(c.r, max(c.g, c.b)) * 0.06) : c;
}
void main() {
  vec3 c = tap(0.0, 0.0) * 0.125;
  c += (tap(-1.0, -1.0) + tap(1.0, -1.0) + tap(-1.0, 1.0) + tap(1.0, 1.0)) * 0.125;
  c += (tap(-2.0, 0.0) + tap(2.0, 0.0) + tap(0.0, -2.0) + tap(0.0, 2.0)) * 0.0625;
  c += (tap(-2.0, -2.0) + tap(2.0, -2.0) + tap(-2.0, 2.0) + tap(2.0, 2.0)) * 0.03125;
  light = vec4(c, 1.0);
}
