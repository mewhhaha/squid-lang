in vec2 spot;
flat in vec3 power;
flat in float headlamp;
layout(location = 0) out vec4 glow_out;

void main() {
  float r = dot(spot,spot);
  float core = 1.0 / (1.0 + 65.0*r);
  float aura = 0.13 * exp(-4.5*r) + 0.68 * core;
  float streak = exp(-abs(spot.y + 0.032*spot.x) * 78.0) * exp(-abs(spot.x) * 3.2);
  glow_out = vec4(power * (aura + (0.25 + 0.26 * headlamp) * streak)
    * (1.0 - smoothstep(0.72,1.0,r)),0.0);
}
