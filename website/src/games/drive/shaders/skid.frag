in vec2 spot;
in float dark;
uniform sampler2D clouds;
layout(location = 0) out vec4 out_tint;
void main() {
  float across = 1.0 - smoothstep(0.75, 1.0, abs(spot.x));
  float lines = 0.7 + 0.3 * sin(spot.x * 14.0);
  float grit = 0.6 + 0.6 * texture(clouds, vec2(spot.x * 0.1, spot.y * 0.6)).g;
  out_tint = vec4(vec3(0.06), clamp(dark * across * lines * grit, 0.0, 0.82));
}
