// Average the light reaching the camera in stops. A small bright
// reflection or a passing headlamp should not close the whole lens.
in vec2 uv;
uniform sampler2D from;
uniform highp sampler2D metered;
uniform float retention;
layout(location = 0) out float stops;

// Close faster on a sudden jump into the light. The excess exposure
// d decays as d' = -k*d*(1 + 1.5*max(d,0)). Its exact solution has
// the same timing at every frame rate. retention = exp(-k*dt).
float adjust(float wanted, float previous, float keep) {
  float d = previous - wanted;
  return wanted + d*keep/(1.0+1.5*max(d,0.0)*(1.0-keep));
}

void main() {
  float sum = 0.0, weights = 0.0;
  for (int y = 0; y < 8; y++) for (int x = 0; x < 12; x++) {
    vec2 u = (vec2(x, y) + 0.5) / vec2(12.0, 8.0);
    vec3 c = textureLod(from, u, 0.0).rgb;
    // The road matters more than the sky.
    float w = (1.2 - length(u - vec2(0.5, 0.40))) * (u.y > 0.50 ? 0.22 : 1.0);
    sum += w * log2(clamp(dot(c, vec3(0.2126, 0.7152, 0.0722)), 0.002, 2.0));
    weights += w;
  }
  float wanted = clamp((-0.55-sum/weights)*0.68, -1.0, 2.52);
  float last = texelFetch(metered,ivec2(0),0).r;
  stops = adjust(wanted,last,retention);
}
