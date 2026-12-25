// How bright the whole picture is, so that the lens can open or close.
in vec2 uv;
uniform sampler2D from;
layout(location = 0) out vec4 light;

void main() {
  float sum = 0.0, weights = 0.0;
  for (int y = 0; y < 8; y++) for (int x = 0; x < 12; x++) {
    vec2 u = (vec2(x, y) + 0.5) / vec2(12.0, 8.0);
    vec3 c = textureLod(from, u, 0.0).rgb;
    // The road matters more than the sky.
    float w = (1.2 - length(u - vec2(0.5, 0.40))) * (u.y > 0.50 ? 0.22 : 1.0);
    sum += w * log2(max(dot(c, vec3(0.2126, 0.7152, 0.0722)), 0.002));
    weights += w;
  }
  light = vec4(sum / weights, 0.0, 0.0, 1.0);
}
