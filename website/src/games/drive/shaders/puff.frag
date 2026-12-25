in vec2 spot;
in vec4 puff;
in vec3 at;
uniform sampler2D clouds;
uniform highp sampler2D depths;
layout(location = 0) out vec4 light;
void main() {
  float r = length(spot);
  if (r > 1.0) discard;
  float body = texture(clouds, spot * 0.21 + puff.z * 0.37).r * 0.7 + texture(clouds, spot * 0.55 + puff.z).g * 0.5;
  float a = (1.0 - smoothstep(0.15, 1.0, r + (0.62 - body) * 0.9)) * puff.y;
  vec4 q = unlens * vec4(gl_FragCoord.xy * size.zw * 2.0 - 1.0, textureLod(depths, gl_FragCoord.xy * size.zw, 0.0).r * 2.0 - 1.0, 1.0);
  a *= clamp((length(q.xyz / q.w) - length(at)) * 1.6, 0.0, 1.0) * smoothstep(0.4, 1.8, length(at));
  float mu = dot(normalize(at), sun.xyz);
  vec3 tint = puff.x < 0.5 ? vec3(0.62) : puff.x < 1.5 ? vec3(0.75, 0.78, 0.80) : vec3(0.36, 0.28, 0.19);
  float rim_light = 0.10 + 0.55 * pow(max(mu, 0.0), 6.0);
  vec3 c = tint * (from_above(vec3(0.0, 1.0, 0.0)) * 0.55 + SUN * rim_light * 0.55);
  light = vec4(c, a);
}
