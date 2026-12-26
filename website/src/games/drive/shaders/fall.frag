uniform highp sampler2D depths;
in vec2 across;
flat in vec2 shift;
flat in vec4 glow_of_drop;
layout(location = 0) out vec4 light;
void main() {
  vec2 uv = gl_FragCoord.xy * size.zw + shift;
  if (textureLod(depths,uv,0.0).r < gl_FragCoord.z) discard;
  float axis = 1.0 - smoothstep(0.67,1.0,abs(across.y));
  float core = 1.0 - smoothstep(0.0,1.0,abs(across.x));
  light = vec4(glow_of_drop.rgb,core*axis*glow_of_drop.a*(0.91+0.09*across.y));
}
