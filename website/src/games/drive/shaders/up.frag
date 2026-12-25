in vec2 uv;
uniform sampler2D from;
uniform vec2 texel;
layout(location = 0) out vec4 light;
void main() {
  vec3 c = textureLod(from, uv, 0.0).rgb * 4.0;
  for (int i = 0; i < 4; i++) {
    vec2 o = vec2(i % 2 == 0 ? -1.0 : 1.0, i < 2 ? -1.0 : 1.0);
    c += textureLod(from, uv + o * texel, 0.0).rgb;
    c += textureLod(from, uv + (i < 2 ? vec2(o.x, 0.0) : vec2(0.0, o.x)) * texel, 0.0).rgb * 2.0;
  }
  light = vec4(c / 16.0, 1.0);
}
